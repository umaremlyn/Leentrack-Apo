<?php
declare(strict_types=1);

namespace LeenTrack\Migration;

use LeenTrack\Core\Uuid;
use PDO;

/**
 * Repeatable, idempotent import. Every source row is written with an upsert keyed on its preserved id, inside a savepoint,
 * so one bad row is quarantined without losing its neighbours. A dry run does everything and then rolls the whole thing back.
 */
final class Importer
{
    /** target table => key columns (for the "what did this run write" bookkeeping and rollback) */
    public const KEYS = [
        'users' => ['id'], 'user_profiles' => ['user_id'], 'businesses' => ['id'], 'business_members' => ['id'], 'locations' => ['id'],
        'categories' => ['id'], 'customer_groups' => ['id'], 'customers' => ['id'], 'suppliers' => ['id'], 'expense_categories' => ['id'],
        'products' => ['id'], 'stock_levels' => ['product_id', 'location_id'], 'sales' => ['id'], 'sale_items' => ['id'],
        'debt_repayments' => ['id'], 'expenses' => ['id'], 'loyalty_settings' => ['business_id'], 'business_branding' => ['business_id'],
        'loyalty_ledger' => ['id'], 'sale_edits' => ['id'], 'purchase_orders' => ['id'], 'purchase_order_items' => ['id'], 'transfers' => ['id'],
        'transfer_items' => ['id'], 'payments' => ['id'],
    ];
    /** import order of target tables is the manifest order; rollback deletes in the reverse of this list */
    private const ROLLBACK_ORDER = ['payments', 'transfer_items', 'transfers', 'purchase_order_items', 'purchase_orders', 'sale_edits', 'loyalty_ledger', 'business_branding', 'loyalty_settings', 'expenses', 'debt_repayments', 'sale_items', 'sales', 'stock_levels', 'products', 'expense_categories', 'suppliers', 'customers',
        'customer_groups', 'categories', 'locations', 'business_members', 'businesses', 'user_profiles', 'users'];

    /** @var array<string,\PDOStatement> */
    private array $stmts = [];
    private string $runId = '';

    public function __construct(private readonly PDO $pdo)
    {
    }

    /** @return array<string,mixed> the run summary (also stored in migration_runs.summary) */
    public function run(Manifest $m, string $kind): array
    {
        if (!in_array($kind, ['dry-run', 'import', 'delta'], true)) {
            throw new \InvalidArgumentException("Unknown run kind $kind");
        }
        $problems = $m->verify();
        if ($problems !== []) {
            throw new \RuntimeException("Export does not match its manifest; nothing imported:\n - " . implode("\n - ", $problems));
        }
        $this->runId = Uuid::v4();
        $dry = $kind === 'dry-run';
        $this->pdo->beginTransaction();
        $this->pdo->prepare('INSERT INTO migration_runs (id, kind, status, manifest_sha) VALUES (?,?,?,?)')->execute([$this->runId, $kind, 'running', $m->sha]);
        $ctx = new Context();
        $mapper = new Mapper($ctx);
        $stats = [];
        $this->stmts = [];
        try {
            foreach (Manifest::SUPPORTED as $table) {
                if (!$m->has($table)) {
                    continue;
                }
                $stats[$table] = $this->importTable($m, $table, $mapper, $ctx);
                if ($table === ($m->has('locations') ? 'locations' : 'businesses')) {
                    $this->ensureDefaultLocations($ctx);   // before products, which seed their opening stock there
                }
                if (!$dry) {
                    $this->commitAndReopen();
                }
            }
            $summary = $this->summary($m, $kind, $stats, $ctx);
            $this->pdo->prepare('UPDATE migration_runs SET status=?, summary=?, finished_at=CURRENT_TIMESTAMP(3) WHERE id=?')
                ->execute(['completed', json_encode($summary, JSON_UNESCAPED_SLASHES), $this->runId]);
            if ($dry) {
                $this->pdo->rollBack();
            } else {
                $this->pdo->commit();
            }
            return $summary;
        } catch (\Throwable $e) {
            if ($this->pdo->inTransaction()) {
                $this->pdo->rollBack();
            }
            if (!$dry) {
                // the run row was part of the rolled-back chunk or earlier committed: mark failure best-effort
                $this->pdo->prepare('UPDATE migration_runs SET status="failed", finished_at=CURRENT_TIMESTAMP(3) WHERE id=?')->execute([$this->runId]);
            }
            throw $e;
        }
    }

    public function runId(): string
    {
        return $this->runId;
    }

    /** @return array{read:int,imported:int,rejected:int,skipped:int} */
    private function importTable(Manifest $m, string $table, Mapper $mapper, Context $ctx): array
    {
        $s = ['read' => 0, 'imported' => 0, 'rejected' => 0, 'skipped' => 0];
        $skipBefore = array_sum($ctx->skipped);
        foreach (Reader::rows($m->path($table)) as $line => $row) {
            $s['read']++;
            $sid = isset($row['id']) && is_scalar($row['id']) ? (string) $row['id'] : null;
            $this->pdo->exec('SAVEPOINT row_sp');
            try {
                $writes = $mapper->map($table, $row);
                foreach ($writes as [$t, $data]) {
                    $this->write($t, $data);
                }
                $this->pdo->exec('RELEASE SAVEPOINT row_sp');
                if ($writes !== []) {
                    $s['imported']++;
                }
            } catch (Reject $e) {
                $this->pdo->exec('ROLLBACK TO SAVEPOINT row_sp');
                $this->pdo->exec('RELEASE SAVEPOINT row_sp');
                $this->reject($table, $sid, $e->getMessage(), $row);
                $s['rejected']++;
            } catch (\PDOException $e) {
                $this->pdo->exec('ROLLBACK TO SAVEPOINT row_sp');
                $this->pdo->exec('RELEASE SAVEPOINT row_sp');
                $this->reject($table, $sid, 'database_constraint: ' . mb_substr(preg_replace('/\s+/', ' ', $e->getMessage()) ?? '', 0, 150), $row);
                $s['rejected']++;
            }
        }
        $s['skipped'] = array_sum($ctx->skipped) - $skipBefore;
        return $s;
    }

    /** @param array<string,mixed> $data */
    private function write(string $table, array $data): void
    {
        if ($table === 'stock_movements') {
            $data['ref_id'] = $this->runId;
            $cols = array_keys($data);
            $this->pdo->prepare('INSERT INTO stock_movements (' . implode(',', $cols) . ') VALUES (' . implode(',', array_fill(0, count($cols), '?')) . ')')
                ->execute(array_values($data));
            return;
        }
        $cols = array_keys($data);
        $key = $table . '|' . implode(',', $cols);
        if (!isset($this->stmts[$key])) {
            $upd = [];
            foreach ($cols as $c) {
                if (!in_array($c, self::KEYS[$table], true)) {
                    $upd[] = "`$c` = new.`$c`";
                }
            }
            $this->stmts[$key] = $this->pdo->prepare(
                "INSERT INTO `$table` (`" . implode('`,`', $cols) . '`) VALUES (' . implode(',', array_fill(0, count($cols), '?')) . ") AS new ON DUPLICATE KEY UPDATE " . implode(', ', $upd)
            );
        }
        $this->stmts[$key]->execute(array_values($data));
        $k = implode('|', array_map(static fn (string $c) => (string) $data[$c], self::KEYS[$table]));
        $this->pdo->prepare('INSERT IGNORE INTO migration_imported (run_id, target_table, target_key) VALUES (?,?,?)')->execute([$this->runId, $table, $k]);
    }

    /** @param array<string,mixed> $row */
    private function reject(string $table, ?string $id, string $reason, array $row): void
    {
        unset($row['encrypted_password']);   // a rejected row's JSON is kept for the owner to review; never keep a password hash in it
        $this->pdo->prepare('INSERT INTO migration_rejects (run_id, source_table, source_id, reason, row_json) VALUES (?,?,?,?,?)')
            ->execute([$this->runId, $table, $id === null ? null : mb_substr($id, 0, 80), mb_substr($reason, 0, 200), json_encode($row, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES | JSON_PARTIAL_OUTPUT_ON_ERROR)]);
    }

    /** Every imported business gets exactly one default outlet: its earliest active one, or a created "Main" (never invented data beyond a name). */
    private function ensureDefaultLocations(Context $ctx): void
    {
        $first = [];
        foreach ($this->pdo->query('SELECT l.business_id, l.id FROM locations l JOIN migration_imported mi ON mi.run_id = ' . $this->pdo->quote($this->runId) . ' AND mi.target_table = "locations" AND mi.target_key = l.id
            WHERE l.is_active = 1 ORDER BY l.business_id, l.created_at, l.id') as $r) {
            $first[$r['business_id']] ??= $r['id'];
        }
        foreach (array_keys($ctx->businesses) as $biz) {
            if (isset($first[$biz])) {
                $this->pdo->prepare('UPDATE locations SET is_default = (id = ?) WHERE business_id = ?')->execute([$first[$biz], $biz]);
                $ctx->defaultLocation[$biz] = $first[$biz];
                continue;
            }
            $id = Mapper::derive("main:$biz");
            $this->write('locations', ['id' => $id, 'business_id' => $biz, 'name' => 'Main', 'location_type' => 'store', 'address' => null, 'city' => null, 'state' => null,
                'postal_code' => null, 'country' => null, 'phone' => null, 'email' => null, 'manager_name' => null, 'is_active' => 1, 'is_default' => 1,
                'timezone' => 'Africa/Lagos', 'business_hours' => null, 'created_at' => Mapper::now(), 'updated_at' => Mapper::now()]);
            $this->pdo->prepare('UPDATE locations SET is_default = (id = ?) WHERE business_id = ?')->execute([$id, $biz]);
            $ctx->defaultLocation[$biz] = $id;
            $ctx->owned['locations'][$id] = $biz;
            $ctx->warn('businesses', $biz, 'default_outlet_created', 'business had no active outlet; "Main" created');
        }
    }

    private function commitAndReopen(): void
    {
        $this->pdo->commit();
        $this->pdo->beginTransaction();
    }

    /** @param array<string,array<string,int>> $stats @return array<string,mixed> */
    private function summary(Manifest $m, string $kind, array $stats, Context $ctx): array
    {
        $codes = [];
        foreach ($ctx->warnings as $w) {
            $codes[$w['table'] . ':' . $w['code']] = ($codes[$w['table'] . ':' . $w['code']] ?? 0) + 1;
        }
        $rej = $this->pdo->prepare('SELECT source_table, reason, COUNT(*) n FROM migration_rejects WHERE run_id = ? GROUP BY source_table, reason ORDER BY source_table, n DESC');
        $rej->execute([$this->runId]);
        return ['run_id' => $this->runId, 'kind' => $kind, 'manifest_sha256' => $m->sha, 'exported_at' => $m->exportedAt, 'tables' => $stats,
            'not_imported_tables' => $m->unsupported(), 'warnings' => $codes, 'warning_samples' => array_slice($ctx->warnings, 0, 50),
            'skipped_by_design' => $ctx->skipped, 'rejects_by_reason' => $rej->fetchAll()];
    }

    /**
     * Remove exactly what a run wrote (never rows created later by users). Rows that later data depends on are kept and listed.
     * @return array{deleted:array<string,int>,kept:array<string,int>}
     */
    public function rollback(string $runId): array
    {
        $st = $this->pdo->prepare('SELECT status FROM migration_runs WHERE id = ?');
        $st->execute([$runId]);
        $status = $st->fetchColumn();
        if ($status === false) {
            throw new \RuntimeException('No such run.');
        }
        if ($status === 'rolled_back') {
            throw new \RuntimeException('This run was already rolled back.');
        }
        $deleted = $kept = [];
        $this->pdo->beginTransaction();
        try {
            $this->pdo->prepare('DELETE FROM stock_movements WHERE ref_type = "migration" AND ref_id = ?')->execute([$runId]);
            foreach (self::ROLLBACK_ORDER as $t) {
                $q = $this->pdo->prepare('SELECT target_key FROM migration_imported WHERE run_id = ? AND target_table = ?');
                $q->execute([$runId, $t]);
                $cols = self::KEYS[$t];
                $where = implode(' AND ', array_map(static fn ($c) => "`$c` = ?", $cols));
                $del = $this->pdo->prepare("DELETE FROM `$t` WHERE $where");
                foreach ($q->fetchAll(PDO::FETCH_COLUMN) as $key) {
                    $this->pdo->exec('SAVEPOINT rb');
                    try {
                        $del->execute(explode('|', (string) $key));
                        $deleted[$t] = ($deleted[$t] ?? 0) + $del->rowCount();
                        $this->pdo->exec('RELEASE SAVEPOINT rb');
                    } catch (\PDOException) {
                        $this->pdo->exec('ROLLBACK TO SAVEPOINT rb');
                        $this->pdo->exec('RELEASE SAVEPOINT rb');
                        $kept[$t] = ($kept[$t] ?? 0) + 1;   // something created after the import still depends on it
                    }
                }
            }
            $this->pdo->prepare('UPDATE migration_runs SET status="rolled_back", finished_at=CURRENT_TIMESTAMP(3) WHERE id = ?')->execute([$runId]);
            $this->pdo->commit();
        } catch (\Throwable $e) {
            $this->pdo->rollBack();
            throw $e;
        }
        return ['deleted' => $deleted, 'kept' => $kept];
    }
}
