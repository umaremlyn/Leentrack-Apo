<?php
declare(strict_types=1);

namespace LeenTrack\Tests\Integration;

use LeenTrack\Core\Migrator;
use LeenTrack\Migration\Importer;
use LeenTrack\Migration\Manifest;
use LeenTrack\Migration\Reconciler;
use LeenTrack\Tests\Support\FixtureExport;

/** FIXTURE-BASED: proves the importer/reconciler behave on synthetic data. It says nothing about any real export. */
final class DataMigrationTest extends DbTestCase
{
    private string $dir;
    /** @var array<string,mixed> */
    private array $ids;

    protected function setUp(): void
    {
        parent::setUp();
        (new Migrator($this->pdo, dirname(__DIR__, 2) . '/database/migrations'))->up();
        $this->dir = sys_get_temp_dir() . '/lt-fixture-' . bin2hex(random_bytes(4));
        $this->ids = FixtureExport::build($this->dir);
    }

    protected function tearDown(): void
    {
        foreach (glob($this->dir . '/*') ?: [] as $f) { @unlink($f); }
        @rmdir($this->dir);
    }

    private function n(string $sql, array $a = []): int
    {
        $s = $this->pdo->prepare($sql);
        $s->execute($a);
        return (int) $s->fetchColumn();
    }

    /** @return array<string,mixed> */
    private function import(): array
    {
        return (new Importer($this->pdo))->run(Manifest::load($this->dir), 'import');
    }

    public function testManifestDetectsTamperedFile(): void
    {
        file_put_contents($this->dir . '/expenses.ndjson', "\n", FILE_APPEND);
        file_put_contents($this->dir . '/categories.ndjson', "{}\n", FILE_APPEND);
        $problems = Manifest::load($this->dir)->verify();
        $this->assertNotSame([], $problems);
        $this->expectException(\RuntimeException::class);
        $this->import();
    }

    public function testDryRunWritesNothing(): void
    {
        $sum = (new Importer($this->pdo))->run(Manifest::load($this->dir), 'dry-run');
        $this->assertSame(0, $this->n('SELECT COUNT(*) FROM users'));
        $this->assertSame(0, $this->n('SELECT COUNT(*) FROM sales'));
        $this->assertSame(0, $this->n('SELECT COUNT(*) FROM migration_runs'));
        $this->assertGreaterThan(0, $sum['tables']['sales']['imported']);
    }

    public function testImportCountsRejectsAndKeepsMoneyVerbatim(): void
    {
        $sum = $this->import();
        $t = $sum['tables'];
        $this->assertSame(['read' => 6, 'imported' => 4, 'rejected' => 2, 'skipped' => 0], $t['auth_users']);   // duplicate e-mail + invalid id
        $this->assertSame(['read' => 4, 'imported' => 2, 'rejected' => 2, 'skipped' => 0], $t['businesses']);    // missing owner + unknown plan
        $this->assertSame(2, $t['sales']['rejected'] - 0, 'duplicate receipt and negative total');
        // sales that were kept: money identical to the source, never recomputed
        $row = $this->pdo->query("SELECT subtotal,tax_amount,total_amount,amount_paid,change_amount,payment_method,payment_method_raw,payment_status,is_credit FROM sales WHERE receipt_number='S-77'")->fetch();
        $this->assertSame(['268.75', '300.00', '31.25'], [$row['total_amount'], $row['amount_paid'], $row['change_amount']]);
        $this->assertSame('other', $row['payment_method']);          // unknown legacy value kept visible, not guessed
        $this->assertSame('crypto', $row['payment_method_raw']);
        $credit = $this->pdo->query("SELECT payment_method, is_credit, payment_status FROM sales WHERE receipt_number='R-0002'")->fetch();
        $this->assertSame(['card', 1, 'pending'], [$credit['payment_method'], (int) $credit['is_credit'], $credit['payment_status']]);
        // every reject has a reason and a kept source row
        $this->assertSame(0, $this->n("SELECT COUNT(*) FROM migration_rejects WHERE reason = '' OR row_json IS NULL"));
        $reasons = array_column($this->pdo->query('SELECT reason FROM migration_rejects')->fetchAll(), 'reason');
        $this->assertContains('duplicate_receipt_number', $reasons);
        $this->assertContains('owner_not_imported', $reasons);
        $this->assertContains('product_belongs_to_another_business', $reasons);
        $this->assertContains('sale_not_imported', $reasons);
        $this->assertNotEmpty(array_filter($reasons, static fn ($r) => str_starts_with($r, 'invalid_json')));
    }

    public function testAccountsAndAccessAreSafe(): void
    {
        $this->import();
        $u = $this->pdo->query("SELECT email, password_hash, legacy_bcrypt_hash, status, email_verified_at FROM users WHERE email='owner.a@fixture.invalid'")->fetch();
        $this->assertNull($u['password_hash']);
        $this->assertTrue(password_verify('fixture-pass', $u['legacy_bcrypt_hash']));   // a locally generated $2y$ hash verifies — proves the format only
        $this->assertNotNull($u['email_verified_at']);
        $this->assertNull($this->pdo->query("SELECT legacy_bcrypt_hash FROM users WHERE email='owner.b@fixture.invalid'")->fetchColumn(), 'unusable hash is not kept');
        $this->assertSame('disabled', $this->pdo->query("SELECT status FROM users WHERE email='banned@fixture.invalid'")->fetchColumn());
        // profile role 'admin' never becomes a platform privilege
        $this->assertSame(0, $this->n('SELECT COUNT(*) FROM platform_admins'));
        // invited / unlinked staff have no access
        $this->assertSame(0, $this->n("SELECT COUNT(*) FROM business_members WHERE status='active' AND user_id IS NULL"));
        $this->assertSame(1, $this->n("SELECT COUNT(*) FROM business_members WHERE business_id=? AND role='owner'", [$this->ids['bA']]));
        $this->assertSame(1, $this->n("SELECT COUNT(*) FROM business_members WHERE email='invitee@fixture.invalid'"), 'duplicate invitation (case) skipped');
        // rejected user's staff row is kept only as a pending invite
        $this->assertSame('invited', $this->pdo->query("SELECT status FROM business_members WHERE email='dupuser@fixture.invalid'")->fetchColumn());
    }

    public function testStockOpeningBalancesAndDefaultOutlets(): void
    {
        $this->import();
        // business A keeps its earliest active outlet as default; business B had none and gets "Main"
        $this->assertSame($this->ids['locA1'], $this->pdo->query("SELECT id FROM locations WHERE business_id='{$this->ids['bA']}' AND is_default=1")->fetchColumn());
        $this->assertSame('Main', $this->pdo->query("SELECT name FROM locations WHERE business_id='{$this->ids['bB']}' AND is_default=1")->fetchColumn());
        $this->assertSame(10, (int) $this->pdo->query("SELECT quantity FROM stock_levels WHERE product_id='{$this->ids['p1']}'")->fetchColumn());
        $this->assertSame(0, $this->n('SELECT COUNT(*) FROM stock_levels WHERE product_id = ?', [$this->ids['p2']]), 'services hold no stock');
        $this->assertSame(1, $this->n("SELECT COUNT(*) FROM stock_movements WHERE product_id = ? AND ref_type='migration'", [$this->ids['p1']]));
        // legacy duplicate price columns: canonical column wins, disagreement is reported
        $this->assertSame('250.00', $this->pdo->query("SELECT selling_price FROM products WHERE id='{$this->ids['p1']}'")->fetchColumn());
        $this->assertSame('99.90', $this->pdo->query("SELECT selling_price FROM products WHERE id='{$this->ids['p4']}'")->fetchColumn());
    }

    public function testBadReferencesAreClearedNotFatal(): void
    {
        $sum = $this->import();
        $this->assertGreaterThan(0, $sum['warnings']['sales:reference_cleared'] ?? 0);
        $this->assertNull($this->pdo->query("SELECT customer_id FROM sales WHERE receipt_number='R-0006'")->fetchColumn(), 'customer of another business is not attached');
        $this->assertSame('Fixture Two', $this->pdo->query("SELECT name FROM customers WHERE id='{$this->ids['cust2']}'")->fetchColumn(), 'name from first/last (G-34)');
        $this->assertArrayHasKey('businesses:paid_plan_without_expiry', $sum['warnings']);
        $this->assertSame('growth', $this->pdo->query("SELECT plan FROM businesses WHERE id='{$this->ids['bB']}'")->fetchColumn(), 'starter maps to growth');
        $this->assertSame('business', $this->pdo->query("SELECT plan FROM businesses WHERE id='{$this->ids['bA']}'")->fetchColumn(), 'pro maps to business');
    }

    public function testSecondSliceHistoryPurchasingTransfersAndBilling(): void
    {
        $sum = $this->import();
        $t = $sum['tables'];
        $this->assertSame(1, $t['loyalty_ledger']['imported']);
        $this->assertSame(2, $t['loyalty_ledger']['rejected']);
        $this->assertSame(1, $this->n('SELECT COUNT(*) FROM loyalty_ledger WHERE id = 1'), 'source seq kept as id');
        $this->assertSame(1, $t['sale_edits']['imported']);
        $this->assertJson((string) $this->pdo->query('SELECT after_items FROM sale_edits LIMIT 1')->fetchColumn());
        $this->assertSame('ordered', $this->pdo->query("SELECT status FROM purchase_orders WHERE order_number='PO-1'")->fetchColumn());
        $this->assertSame($this->ids['locA1'], $this->pdo->query("SELECT outlet_id FROM purchase_orders WHERE order_number='PO-1'")->fetchColumn());
        $this->assertSame(1, $this->n('SELECT COUNT(*) FROM purchase_order_items'));
        $this->assertSame(['completed', 2], [$this->pdo->query("SELECT status FROM transfers WHERE transfer_number='TR-1'")->fetchColumn(),
            (int) $this->pdo->query('SELECT quantity_requested FROM transfer_items')->fetchColumn()]);
        $this->assertSame(0, $this->n("SELECT COUNT(*) FROM stock_movements WHERE reason <> 'opening'"), 'transfers are history only: no stock replay');
        $this->assertSame(['business', 900000, 'success', 'NGN'], array_values($this->pdo->query("SELECT plan, amount_minor, status, currency FROM payments WHERE reference='FIXTURE-REF-1'")->fetch()));
        $this->assertSame(1, $this->n('SELECT COUNT(*) FROM payments'), 'free-plan and non-Paystack rows are quarantined');
        $this->assertArrayHasKey('billing_history:cycle_unknown_defaulted_to_monthly', $sum['warnings']);
        // an unsafe logo is dropped (and reported); a valid image data-URL is kept
        $this->assertNull($this->pdo->query("SELECT logo_data FROM business_branding WHERE business_id='{$this->ids['bA']}'")->fetchColumn());
        $this->assertNotNull($this->pdo->query("SELECT logo_data FROM business_branding WHERE business_id='{$this->ids['bB']}'")->fetchColumn());
        $this->assertSame('50.00', $this->pdo->query("SELECT point_value FROM loyalty_settings WHERE business_id='{$this->ids['bA']}'")->fetchColumn());
    }

    public function testImportIsIdempotent(): void
    {
        $this->import();
        $before = [$this->n('SELECT COUNT(*) FROM sales'), $this->n('SELECT COUNT(*) FROM sale_items'), $this->n('SELECT COUNT(*) FROM stock_levels'),
            $this->n('SELECT COUNT(*) FROM business_members'), $this->n('SELECT COUNT(*) FROM locations'), (int) $this->pdo->query('SELECT SUM(total_amount*100) FROM sales')->fetchColumn()];
        $this->import();   // second run over the same export
        $after = [$this->n('SELECT COUNT(*) FROM sales'), $this->n('SELECT COUNT(*) FROM sale_items'), $this->n('SELECT COUNT(*) FROM stock_levels'),
            $this->n('SELECT COUNT(*) FROM business_members'), $this->n('SELECT COUNT(*) FROM locations'), (int) $this->pdo->query('SELECT SUM(total_amount*100) FROM sales')->fetchColumn()];
        $this->assertSame($before, $after);
    }

    public function testReconciliationPassesChecksButNeverClaimsMoreThanItProved(): void
    {
        $sum = $this->import();
        $rec = (new Reconciler($this->pdo))->reconcile(Manifest::load($this->dir), $sum['run_id']);
        foreach (['row_counts', 'financial_totals', 'stock', 'open_credit', 'referential', 'accounts'] as $k) {
            $this->assertTrue($rec['checks'][$k]['ok'], "$k: " . json_encode($rec['checks'][$k]));
        }
        $this->assertSame('FAIL', $rec['verdict'], 'unwaived rejects and tables not covered must block a pass');
        $this->assertNotEmpty($rec['blockers']);
        $this->assertTrue($rec['fixture_data']);
        $this->assertStringContainsString('NOT that any real data', $rec['meaning']);
        // 1075 - 200 paid - 300 repaid = 575.00 still owed, in minor units
        $this->assertSame(57500, $rec['checks']['open_credit']['imported_minor_units']);
    }

    public function testReconciliationCatchesTamperingAfterImport(): void
    {
        $sum = $this->import();
        $this->pdo->exec("UPDATE sales SET total_amount = total_amount + 1 WHERE receipt_number='R-0001'");
        $rec = (new Reconciler($this->pdo))->reconcile(Manifest::load($this->dir), $sum['run_id']);
        $this->assertFalse($rec['checks']['financial_totals']['ok']);
        $this->assertSame('FAIL', $rec['verdict']);
    }

    public function testWaivedRejectsLetAFixtureExportPassAndNoLoudClaimIsMade(): void
    {
        $sum = $this->import();
        $this->pdo->prepare('UPDATE migration_rejects SET waived = 1 WHERE run_id = ?')->execute([$sum['run_id']]);
        $rec = (new Reconciler($this->pdo))->reconcile(Manifest::load($this->dir), $sum['run_id']);
        $this->assertSame([], $rec['blockers'], json_encode($rec['blockers']));
    }

    public function testATableThisToolDoesNotImportBlocksAPass(): void
    {
        $m = json_decode((string) file_get_contents($this->dir . '/manifest.json'), true);
        file_put_contents($this->dir . '/work_orders.ndjson', "{\"id\":\"x\"}\n");
        $m['tables']['work_orders'] = ['file' => 'work_orders.ndjson', 'rows' => 1, 'sha256' => hash_file('sha256', $this->dir . '/work_orders.ndjson')];
        file_put_contents($this->dir . '/manifest.json', json_encode($m));
        $sum = $this->import();
        $this->assertSame(['work_orders'], $sum['not_imported_tables']);
        $this->pdo->prepare('UPDATE migration_rejects SET waived = 1 WHERE run_id = ?')->execute([$sum['run_id']]);
        $rec = (new Reconciler($this->pdo))->reconcile(Manifest::load($this->dir), $sum['run_id']);
        $this->assertSame('FAIL', $rec['verdict']);
        $this->assertStringContainsString('work_orders', implode(' ', $rec['blockers']));
        @unlink($this->dir . '/work_orders.ndjson');
    }

    public function testRollbackRemovesOnlyWhatTheRunWrote(): void
    {
        $sum = $this->import();
        // a sale created AFTER the import by a user must survive a rollback attempt, and keep its dependencies alive
        $this->pdo->prepare("INSERT INTO customers (id, business_id, name) VALUES ('00000000-0000-4000-8000-000000009001', ?, 'Made After Cutover')")->execute([$this->ids['bA']]);
        $r = (new Importer($this->pdo))->rollback($sum['run_id']);
        $this->assertSame(0, $this->n('SELECT COUNT(*) FROM sales'));
        $this->assertSame(0, $this->n('SELECT COUNT(*) FROM products'));
        $this->assertSame(1, $this->n('SELECT COUNT(*) FROM customers'), 'the later customer is untouched');
        $this->assertSame(1, $r['kept']['businesses'] ?? 0, 'business A is kept because later data depends on it');
        $this->assertSame('rolled_back', $this->pdo->query("SELECT status FROM migration_runs WHERE id='{$sum['run_id']}'")->fetchColumn());
        $this->expectException(\RuntimeException::class);
        (new Importer($this->pdo))->rollback($sum['run_id']);
    }
}
