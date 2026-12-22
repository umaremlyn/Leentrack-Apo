<?php
declare(strict_types=1);

namespace LeenTrack\Migration;

use PDO;

/**
 * The only thing allowed to say a migration worked. It re-reads the SOURCE files itself (not the mapper's output) and compares
 * them with what the run left in MySQL: counts, money totals, stock, open credit, auth counts. "No errors" is never a pass.
 */
final class Reconciler
{
    public function __construct(private readonly PDO $pdo)
    {
    }

    /** @return array<string,mixed> */
    public function reconcile(Manifest $m, string $runId): array
    {
        $st = $this->pdo->prepare('SELECT kind, status FROM migration_runs WHERE id = ?');
        $st->execute([$runId]);
        $run = $st->fetch();
        if (!$run) {
            throw new \RuntimeException('No such run.');
        }
        $checks = [];
        $imported = $this->importedKeys($runId);
        $rej = $this->rejects($runId);

        // 1. row counts: source = imported + rejected + skipped-by-design
        $summary = json_decode((string) $this->pdo->query('SELECT summary FROM migration_runs WHERE id = ' . $this->pdo->quote($runId))->fetchColumn(), true) ?: [];
        $skipped = [];
        foreach (($summary['skipped_by_design'] ?? []) as $k => $n) {
            $skipped[explode(':', (string) $k)[0]] = ($skipped[explode(':', (string) $k)[0]] ?? 0) + (int) $n;
        }
        $targetOf = ['auth_users' => 'users', 'profiles' => 'user_profiles', 'businesses' => 'businesses', 'staff' => 'business_members', 'locations' => 'locations',
            'categories' => 'categories', 'customer_groups' => 'customer_groups', 'customers' => 'customers', 'suppliers' => 'suppliers',
            'expense_categories' => 'expense_categories', 'products' => 'products', 'sales' => 'sales', 'sale_items' => 'sale_items',
            'debt_repayments' => 'debt_repayments', 'expenses' => 'expenses', 'loyalty_settings' => 'loyalty_settings', 'business_branding' => 'business_branding',
            'loyalty_ledger' => 'loyalty_ledger', 'sale_edits' => 'sale_edits', 'purchase_orders' => 'purchase_orders', 'purchase_order_items' => 'purchase_order_items',
            'location_transfers' => 'transfers', 'transfer_items' => 'transfer_items', 'billing_history' => 'payments'];
        $srcRows = [];
        $tables = [];
        foreach (Manifest::SUPPORTED as $t) {
            if (!$m->has($t)) {
                continue;
            }
            $n = 0;
            foreach (Reader::rows($m->path($t)) as $_) {
                $n++;
            }
            $srcRows[$t] = $n;
            $tt = $targetOf[$t];
            $count = count($imported[$tt] ?? []);
            if ($t === 'staff') {   // owner memberships are created from businesses, not from staff rows
                $count = max(0, count($imported['business_members'] ?? []) - $this->countOwnerMembers($imported['business_members'] ?? []));
            }
            if ($t === 'locations') {   // "Main" outlets the importer had to create are not source rows
                $count -= $this->countCreatedMain($imported['locations'] ?? [], $imported['businesses'] ?? []);
            }
            $rejected = (int) ($rej['count'][$t] ?? 0);
            $waived = (int) ($rej['waived'][$t] ?? 0);
            $skip = $skipped[$t] ?? 0;
            $tables[$t] = ['source' => $n, 'manifest_says' => $m->tables[$t]['rows'], 'imported' => $count, 'rejected' => $rejected, 'rejected_waived' => $waived,
                'skipped_by_design' => $skip, 'ok' => $n === $count + $rejected + $skip];
        }
        $checks['row_counts'] = ['ok' => !in_array(false, array_column($tables, 'ok'), true), 'tables' => $tables];

        // 2. money, stock and counters: source total (minus rejected rows) vs what is in MySQL for the imported ids
        $fin = [];
        $this->moneyCheck($fin, $m, 'sales', 'sales', $imported, ['total_amount', 'subtotal', 'tax_amount', 'discount_amount', 'amount_paid', 'change_amount']);
        $this->moneyCheck($fin, $m, 'sale_items', 'sale_items', $imported, ['total_price', 'unit_price']);
        $this->moneyCheck($fin, $m, 'debt_repayments', 'debt_repayments', $imported, ['amount']);
        $this->moneyCheck($fin, $m, 'expenses', 'expenses', $imported, ['amount']);
        $this->moneyCheck($fin, $m, 'customers', 'customers', $imported, ['total_spent']);
        $this->moneyCheck($fin, $m, 'products', 'products', $imported, ['selling_price', 'cost_price']);
        $this->moneyCheck($fin, $m, 'sale_edits', 'sale_edits', $imported, ['old_total', 'new_total', 'paid_so_far', 'balance_due']);
        $this->moneyCheck($fin, $m, 'purchase_orders', 'purchase_orders', $imported, ['total_cost']);
        $this->moneyCheck($fin, $m, 'purchase_order_items', 'purchase_order_items', $imported, ['unit_cost']);
        $this->moneyCheck($fin, $m, 'loyalty_ledger', 'loyalty_ledger', $imported, ['money'], 'seq');
        $this->moneyCheck($fin, $m, 'billing_history', 'payments', $imported, ['amount'], 'id', 'amount_minor', false);
        $checks['financial_totals'] = ['ok' => !in_array(false, array_column($fin, 'ok'), true), 'sums_in_minor_units' => $fin];

        // 3. stock: products.stock_quantity must equal Σ stock_levels for every imported product; services hold none
        $bad = (int) $this->pdo->query('SELECT COUNT(*) FROM products p JOIN migration_imported mi ON mi.run_id = ' . $this->pdo->quote($runId) . ' AND mi.target_table = "products" AND mi.target_key = p.id
            LEFT JOIN (SELECT product_id, SUM(quantity) q FROM stock_levels GROUP BY product_id) s ON s.product_id = p.id
            WHERE p.stock_quantity <> COALESCE(s.q, 0)')->fetchColumn();
        $srcStock = 0;
        if ($m->has('products')) {
            foreach (Reader::rows($m->path('products')) as $r) {
                if (isset($r['id']) && isset(($imported['products'] ?? [])[strtolower((string) $r['id'])]) && strtolower((string) ($r['item_type'] ?? 'product')) !== 'service') {
                    $srcStock += (int) ($r['stock_quantity'] ?? 0);
                }
            }
        }
        $dstStock = (int) $this->pdo->query('SELECT COALESCE(SUM(p.stock_quantity),0) FROM products p JOIN migration_imported mi ON mi.run_id = ' . $this->pdo->quote($runId) . ' AND mi.target_table = "products" AND mi.target_key = p.id')->fetchColumn();
        $checks['stock'] = ['ok' => $bad === 0 && $srcStock === $dstStock, 'products_where_levels_differ' => $bad, 'source_units' => $srcStock, 'imported_units' => $dstStock];

        // 4. open credit (what customers still owe): from the source rows of imported sales vs MySQL
        $checks['open_credit'] = $this->openCredit($m, $runId, $imported);

        // 5. referential integrity inside the imported data
        $sid = $this->pdo->quote($runId);
        $ref = [
            'sale_items_with_other_business_than_their_sale' => "SELECT COUNT(*) FROM sale_items i JOIN sales s ON s.id = i.sale_id JOIN migration_imported mi ON mi.run_id = $sid AND mi.target_table = 'sale_items' AND mi.target_key = i.id WHERE s.business_id <> i.business_id",
            'sales_with_customer_of_another_business' => "SELECT COUNT(*) FROM sales s JOIN customers c ON c.id = s.customer_id JOIN migration_imported mi ON mi.run_id = $sid AND mi.target_table = 'sales' AND mi.target_key = s.id WHERE c.business_id <> s.business_id",
            'products_with_category_of_another_business' => "SELECT COUNT(*) FROM products p JOIN categories c ON c.id = p.category_id JOIN migration_imported mi ON mi.run_id = $sid AND mi.target_table = 'products' AND mi.target_key = p.id WHERE c.business_id <> p.business_id",
            'members_without_user_but_active' => "SELECT COUNT(*) FROM business_members b JOIN migration_imported mi ON mi.run_id = $sid AND mi.target_table = 'business_members' AND mi.target_key = b.id WHERE b.user_id IS NULL AND b.status = 'active'",
            'businesses_without_default_outlet' => "SELECT COUNT(*) FROM businesses b JOIN migration_imported mi ON mi.run_id = $sid AND mi.target_table = 'businesses' AND mi.target_key = b.id WHERE NOT EXISTS (SELECT 1 FROM locations l WHERE l.business_id = b.id AND l.is_default = 1)",
        ];
        $r = [];
        foreach ($ref as $k => $q) {
            $r[$k] = (int) $this->pdo->query($q)->fetchColumn();
        }
        $checks['referential'] = ['ok' => array_sum($r) === 0, 'violations' => $r];

        // 6. informational anomalies carried over from the source (reported, not "fixed")
        $anom = (int) $this->pdo->query("SELECT COUNT(*) FROM sales s JOIN migration_imported mi ON mi.run_id = $sid AND mi.target_table = 'sales' AND mi.target_key = s.id
            WHERE ABS(s.subtotal - COALESCE((SELECT SUM(total_price) FROM sale_items WHERE sale_id = s.id), 0)) > 0.01")->fetchColumn();
        $checks['sale_subtotal_vs_items'] = ['ok' => true, 'informational' => true, 'sales_where_items_do_not_add_up_to_subtotal' => $anom];

        // 7. accounts
        $checks['accounts'] = $this->accounts($m, $runId, $imported);

        $unsupported = $m->unsupported();
        $unwaived = (int) $this->pdo->query('SELECT COUNT(*) FROM migration_rejects WHERE run_id = ' . $this->pdo->quote($runId) . ' AND waived = 0')->fetchColumn();
        $allOk = !in_array(false, array_column($checks, 'ok'), true);
        $blockers = [];
        if (!$allOk) {
            $blockers[] = 'one or more checks above failed';
        }
        if ($unwaived > 0) {
            $blockers[] = "$unwaived source row(s) were rejected and not waived by the owner";
        }
        if ($unsupported !== []) {
            $blockers[] = 'tables in the export that this tool does not import yet: ' . implode(', ', $unsupported);
        }
        $missing = array_values(array_diff(Manifest::SUPPORTED, array_keys($m->tables)));
        if ($missing !== []) {
            $blockers[] = 'tables not in the export at all: ' . implode(', ', $missing);
        }
        $verdict = $blockers === [] ? 'PASS' : 'FAIL';
        return ['run_id' => $runId, 'run_kind' => $run['kind'], 'fixture_data' => $m->fixture, 'verdict' => $verdict, 'blockers' => $blockers,
            'meaning' => $m->fixture
                ? 'FIXTURE DATA: this proves the tooling behaves, NOT that any real data or account has been migrated.'
                : ($verdict === 'PASS' ? 'Every check passed for the rows in this export. The owner must still review the warnings and sign.' : 'Not safe to cut over.'),
            'checks' => $checks, 'not_covered' => ['work orders / measurements (tailoring)', 'supplier payments', 'stock alert settings', 'staff invitation tokens', 'audit logs', 'avatars', 'expense receipt files']];
    }

    /** @return array<string,array<string,true>> */
    private function importedKeys(string $runId): array
    {
        $out = [];
        $st = $this->pdo->prepare('SELECT target_table, target_key FROM migration_imported WHERE run_id = ?');
        $st->execute([$runId]);
        while ($r = $st->fetch()) {
            $out[$r['target_table']][strtolower($r['target_key'])] = true;
        }
        return $out;
    }

    /** @return array{count:array<string,int>,waived:array<string,int>} */
    private function rejects(string $runId): array
    {
        $st = $this->pdo->prepare('SELECT source_table, SUM(1) n, SUM(waived) w FROM migration_rejects WHERE run_id = ? GROUP BY source_table');
        $st->execute([$runId]);
        $o = ['count' => [], 'waived' => []];
        while ($r = $st->fetch()) {
            $o['count'][$r['source_table']] = (int) $r['n'];
            $o['waived'][$r['source_table']] = (int) $r['w'];
        }
        return $o;
    }

    /** @param array<string,true> $memberIds */
    private function countOwnerMembers(array $memberIds): int
    {
        if ($memberIds === []) {
            return 0;
        }
        $ids = array_keys($memberIds);
        $n = 0;
        foreach (array_chunk($ids, 500) as $c) {
            $q = $this->pdo->prepare('SELECT COUNT(*) FROM business_members WHERE role = "owner" AND id IN (' . implode(',', array_fill(0, count($c), '?')) . ')');
            $q->execute($c);
            $n += (int) $q->fetchColumn();
        }
        return $n;
    }

    /** @param array<string,true> $locs @param array<string,true> $biz */
    private function countCreatedMain(array $locs, array $biz): int
    {
        $n = 0;
        foreach (array_keys($biz) as $b) {
            if (isset($locs[Mapper::derive("main:$b")])) {
                $n++;
            }
        }
        return $n;
    }

    /**
     * @param array<string,mixed> $out @param array<string,array<string,true>> $imported @param list<string> $cols
     */
    private function moneyCheck(array &$out, Manifest $m, string $src, string $dst, array $imported, array $cols, string $idCol = 'id', ?string $dstCol = null, bool $scale = true): void
    {
        if (!$m->has($src)) {
            return;
        }
        // a column may be read from a legacy alias in the source (products carried both price/selling_price and cost/cost_price)
        $alias = ['selling_price' => ['selling_price', 'price'], 'cost_price' => ['cost_price', 'cost']];
        $srcSum = array_fill_keys($cols, 0);
        foreach (Reader::rows($m->path($src)) as $r) {
            $id = strtolower((string) ($r[$idCol] ?? ''));
            if (!isset($imported[$dst][$id])) {
                continue;   // rejected/skipped rows are accounted for by the row-count check and the rejects list
            }
            foreach ($cols as $c) {
                $v = '0';
                foreach ($alias[$c] ?? [$c] as $a) {
                    if (isset($r[$a])) {
                        $v = $r[$a];
                        break;
                    }
                }
                $srcSum[$c] += self::cents($v);
            }
        }
        $ids = array_keys($imported[$dst] ?? []);
        foreach ($cols as $c) {
            $dstSum = 0;
            $dc = $dstCol ?? $c;
                   foreach (array_chunk($ids, 500) as $chunk) {
                $q = $this->pdo->prepare("SELECT COALESCE(SUM(" . ($scale ? "ROUND(`$dc` * 100)" : "`$dc`") . "),0) FROM `$dst` WHERE id IN (" . implode(',', array_fill(0, count($chunk), '?')) . ')');
                $q->execute($chunk);
                $dstSum += (int) $q->fetchColumn();
            }
            $out["$dst.$c"] = ['source' => $srcSum[$c], 'imported' => $dstSum, 'ok' => $srcSum[$c] === $dstSum];
        }
    }

    /** @param array<string,array<string,true>> $imported @return array<string,mixed> */
    private function openCredit(Manifest $m, string $runId, array $imported): array
    {
        if (!$m->has('sales')) {
            return ['ok' => true, 'skipped' => 'no sales in export'];
        }
        $src = 0;
        foreach (Reader::rows($m->path('sales')) as $r) {
            $id = strtolower((string) ($r['id'] ?? ''));
            if (isset($imported['sales'][$id]) && in_array(strtolower((string) ($r['payment_status'] ?? '')), ['pending', 'credit'], true)) {
                $src += self::cents($r['total_amount'] ?? '0') - self::cents($r['amount_paid'] ?? '0');
            }
        }
        if ($m->has('debt_repayments')) {
            foreach (Reader::rows($m->path('debt_repayments')) as $r) {
                if (isset($imported['debt_repayments'][strtolower((string) ($r['id'] ?? ''))])) {
                    $src -= self::cents($r['amount'] ?? '0');
                }
            }
        }
        $sid = $this->pdo->quote($runId);
        $dst = (int) $this->pdo->query("SELECT COALESCE(SUM(ROUND((s.total_amount - s.amount_paid - COALESCE((SELECT SUM(amount) FROM debt_repayments d WHERE d.sale_id = s.id),0)) * 100)),0)
            FROM sales s JOIN migration_imported mi ON mi.run_id = $sid AND mi.target_table = 'sales' AND mi.target_key = s.id WHERE s.is_credit = 1")->fetchColumn();
        return ['ok' => $src === $dst, 'source_minor_units' => $src, 'imported_minor_units' => $dst];
    }

    /** @param array<string,array<string,true>> $imported @return array<string,mixed> */
    private function accounts(Manifest $m, string $runId, array $imported): array
    {
        if (!$m->has('auth_users')) {
            return ['ok' => true, 'skipped' => 'no auth_users in export'];
        }
        $usable = $unusable = $verified = 0;
        foreach (Reader::rows($m->path('auth_users')) as $r) {
            if (!isset($imported['users'][strtolower((string) ($r['id'] ?? ''))])) {
                continue;
            }
            preg_match('/^\$2[aby]\$\d{2}\$[.\/A-Za-z0-9]{53}$/', (string) ($r['encrypted_password'] ?? '')) ? $usable++ : $unusable++;
            if (!empty($r['email_confirmed_at'])) {
                $verified++;
            }
        }
        $sid = $this->pdo->quote($runId);
        $q = $this->pdo->query("SELECT SUM(u.legacy_bcrypt_hash IS NOT NULL), SUM(u.legacy_bcrypt_hash IS NULL), SUM(u.email_verified_at IS NOT NULL), SUM(u.password_hash IS NOT NULL)
            FROM users u JOIN migration_imported mi ON mi.run_id = $sid AND mi.target_table = 'users' AND mi.target_key = u.id")->fetch(PDO::FETCH_NUM);
        [$dU, $dN, $dV, $withNew] = array_map('intval', $q);
        return ['ok' => $usable === $dU && $unusable === $dN && $verified === $dV, 'users_who_can_sign_in_with_old_password' => $dU, 'users_who_must_reset_password' => $dN,
            'verified_emails_source' => $verified, 'verified_emails_imported' => $dV, 'note' => 'Whether real GoTrue hashes verify in PHP can only be proven with a real export.'];
    }

    /** Money string/number → integer minor units (no floats). */
    private static function cents(mixed $v): int
    {
        try {
            $d = Mapper::dec($v);
        } catch (Reject) {
            return 0;
        }
        $neg = $d[0] === '-';
        [$i, $f] = explode('.', ltrim($d, '-'));
        $c = (int) $i * 100 + (int) $f;
        return $neg ? -$c : $c;
    }
}
