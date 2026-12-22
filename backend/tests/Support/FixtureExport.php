<?php
declare(strict_types=1);

namespace LeenTrack\Tests\Support;

/**
 * SYNTHETIC export shaped like the old system's tables (Supabase migrations 001–026). Every name is obviously fake; nothing here
 * resembles a real person. It deliberately contains defects (duplicate e-mail, orphan references, bad numbers, malformed line, …)
 * so tests can prove each is quarantined or reported rather than silently dropped. Proves the tooling only, never real data.
 */
final class FixtureExport
{
    public static function id(int $n): string
    {
        return sprintf('00000000-0000-4000-8000-%012d', $n);
    }

    /** @return array<string,mixed> ids and expectations tests assert against */
    public static function build(string $dir): array
    {
        @mkdir($dir, 0777, true);
        $good = password_hash('fixture-pass', PASSWORD_BCRYPT, ['cost' => 4]);   // a locally generated $2y$ hash
        $id = [self::class, 'id'];
        $t = '2026-01-10T09:00:00+00:00';

        $uA = $id(1); $uStaff = $id(2); $uB = $id(3); $uDup = $id(4); $uBan = $id(5); $uNoBiz = $id(6);
        $bA = $id(100); $bB = $id(101); $bC = $id(102); $bD = $id(103);
        $locA1 = $id(200); $locA2 = $id(201);
        $catA = $id(300); $grpA = $id(310);
        $cust1 = $id(400); $cust2 = $id(401); $cust3 = $id(402); $custB = $id(403);
        $p1 = $id(500); $p2 = $id(501); $p3 = $id(502); $p4 = $id(503);
        $s1 = $id(600); $s2 = $id(601); $s3 = $id(602); $s4 = $id(603); $s5 = $id(604); $s6 = $id(605);

        $data = [
            'auth_users' => [
                ['id' => $uA, 'email' => 'Owner.A@fixture.invalid', 'encrypted_password' => $good, 'email_confirmed_at' => $t, 'phone' => '+0000000001', 'created_at' => $t, 'last_sign_in_at' => $t],
                ['id' => $uStaff, 'email' => 'cashier@fixture.invalid', 'encrypted_password' => $good, 'email_confirmed_at' => null, 'created_at' => $t],
                ['id' => $uB, 'email' => 'owner.b@fixture.invalid', 'encrypted_password' => 'not-a-bcrypt-hash', 'email_confirmed_at' => $t, 'created_at' => $t],
                ['id' => $uDup, 'email' => 'OWNER.A@fixture.invalid', 'encrypted_password' => $good, 'created_at' => $t],           // duplicate e-mail (case)
                ['id' => $uBan, 'email' => 'banned@fixture.invalid', 'encrypted_password' => $good, 'banned_until' => '2999-01-01T00:00:00Z', 'created_at' => $t],
                ['id' => 'not-a-uuid', 'email' => 'x@fixture.invalid', 'encrypted_password' => $good],
            ],
            'profiles' => [
                ['id' => $uA, 'full_name' => 'Fixture Owner A', 'business_type' => 'retail', 'currency' => 'ngn', 'role' => 'admin', 'avatar_url' => 'https://example.invalid/a.png'],
                ['id' => $uB, 'full_name' => 'Fixture Owner B', 'business_type' => 'tailoring', 'currency' => 'GHS', 'role' => 'owner'],
                ['id' => $id(999), 'full_name' => 'Orphan Profile'],
            ],
            'businesses' => [
                ['id' => $bA, 'name' => 'Fixture Store A', 'owner_id' => $uA, 'user_id' => $uA, 'plan' => 'pro', 'plan_status' => 'active', 'plan_expiry' => '2027-01-01T00:00:00Z', 'tax_rate' => '7.50', 'created_at' => $t],
                ['id' => $bB, 'name' => 'Fixture Store B', 'user_id' => $uB, 'plan' => 'starter', 'plan_status' => 'active', 'created_at' => $t],   // paid plan, no expiry
                ['id' => $bC, 'name' => 'Owner Not Imported', 'owner_id' => $id(998), 'plan' => 'free'],
                ['id' => $bD, 'name' => 'Bad Plan', 'owner_id' => $uA, 'plan' => 'platinum'],
            ],
            'staff' => [
                ['id' => $id(700), 'business_id' => $bA, 'user_id' => $uStaff, 'name' => 'Fixture Cashier', 'email' => 'cashier@fixture.invalid', 'role' => 'cashier', 'status' => 'active', 'created_at' => $t],
                ['id' => $id(701), 'business_id' => $bA, 'user_id' => null, 'email' => 'invitee@fixture.invalid', 'role' => 'manager', 'status' => 'invited'],
                ['id' => $id(702), 'business_id' => $bA, 'user_id' => $uDup, 'email' => 'dupuser@fixture.invalid', 'role' => 'cashier', 'status' => 'active'],   // user was rejected → no access
                ['id' => $id(703), 'business_id' => $bA, 'user_id' => $uA, 'email' => 'owner.a@fixture.invalid', 'role' => 'owner', 'status' => 'active'],
                ['id' => $id(704), 'business_id' => $bA, 'user_id' => null, 'email' => 'INVITEE@fixture.invalid', 'role' => 'manager', 'status' => 'invited'],
                ['id' => $id(705), 'business_id' => $bA, 'email' => 'weird@fixture.invalid', 'role' => 'superuser', 'status' => 'active'],
            ],
            'locations' => [
                ['id' => $locA1, 'business_id' => $bA, 'name' => 'Main Shop', 'is_active' => true, 'created_at' => '2026-01-01T00:00:00Z'],
                ['id' => $locA2, 'business_id' => $bA, 'name' => 'Warehouse', 'location_type' => 'warehouse', 'is_active' => true, 'created_at' => '2026-02-01T00:00:00Z'],
            ],
            'categories' => [['id' => $catA, 'business_id' => $bA, 'name' => 'Drinks']],
            'customer_groups' => [['id' => $grpA, 'business_id' => $bA, 'name' => 'VIP', 'discount_percentage' => '10']],
            'customers' => [
                ['id' => $cust1, 'business_id' => $bA, 'name' => 'Fixture Customer One', 'group_id' => $grpA, 'loyalty_points' => 3, 'total_spent' => '1500.50', 'visit_count' => 2, 'email' => 'C1@Fixture.invalid'],
                ['id' => $cust2, 'business_id' => $bA, 'first_name' => 'Fixture', 'last_name' => 'Two'],
                ['id' => $cust3, 'business_id' => $bA, 'name' => 'Fixture Three', 'group_id' => $id(397)],   // dangling group
                ['id' => $custB, 'business_id' => $bB, 'name' => 'Other Business Customer'],
            ],
            'suppliers' => [['id' => $id(450), 'business_id' => $bA, 'name' => 'Fixture Supplies']],
            'expense_categories' => [['id' => $id(460), 'business_id' => $bA, 'name' => 'Rent']],
            'products' => [
                ['id' => $p1, 'business_id' => $bA, 'category_id' => $catA, 'name' => 'Fixture Soda', 'selling_price' => '250.00', 'price' => '240.00', 'cost_price' => '100', 'stock_quantity' => 10, 'barcode' => '111'],
                ['id' => $p2, 'business_id' => $bA, 'name' => 'Fixture Alteration', 'item_type' => 'service', 'selling_price' => '1000', 'cost_price' => '0', 'stock_quantity' => 0],
                ['id' => $p3, 'business_id' => $bA, 'name' => 'Negative Stock', 'selling_price' => '5', 'stock_quantity' => -3],
                ['id' => $p4, 'business_id' => $bB, 'name' => 'Fixture B Item', 'price' => '99.90', 'cost' => '50.10', 'stock_quantity' => 5],
            ],
            'sales' => [
                ['id' => $s1, 'business_id' => $bA, 'user_id' => $uStaff, 'customer_id' => $cust1, 'receipt_number' => 'R-0001', 'subtotal' => '500.00', 'tax_amount' => '37.50', 'discount_amount' => '0', 'total_amount' => '537.50', 'amount_paid' => '537.50', 'change_amount' => '0', 'payment_method' => 'cash', 'payment_status' => 'completed', 'created_at' => '2026-03-01T10:00:00Z'],
                ['id' => $s2, 'business_id' => $bA, 'user_id' => $uA, 'customer_id' => $cust1, 'receipt_number' => 'R-0002', 'subtotal' => '1000.00', 'tax_amount' => '75.00', 'discount_amount' => '0', 'total_amount' => '1075.00', 'amount_paid' => '200.00', 'payment_method' => 'POS', 'payment_status' => 'pending', 'created_at' => '2026-03-02T10:00:00Z'],
                ['id' => $s3, 'business_id' => $bA, 'sale_number' => 'R-0001', 'subtotal' => '1', 'total_amount' => '1', 'amount_paid' => '1', 'payment_status' => 'completed'],   // duplicate receipt
                ['id' => $s4, 'business_id' => $bA, 'sale_number' => 'S-77', 'subtotal' => '250', 'tax_amount' => '18.75', 'total_amount' => '268.75', 'amount_paid' => '300', 'change_amount' => '31.25', 'payment_method' => 'crypto', 'payment_status' => 'completed', 'created_at' => '2026-03-03T10:00:00Z'],
                ['id' => $s5, 'business_id' => $bA, 'receipt_number' => 'R-NEG', 'subtotal' => '1', 'total_amount' => '-5', 'amount_paid' => '0', 'payment_status' => 'completed'],
                ['id' => $s6, 'business_id' => $bA, 'customer_id' => $custB, 'receipt_number' => 'R-0006', 'subtotal' => '10', 'total_amount' => '10', 'amount_paid' => '10', 'payment_status' => 'completed', 'created_at' => '2026-03-04T10:00:00Z'],
            ],
            'sale_items' => [
                ['id' => $id(800), 'sale_id' => $s1, 'product_id' => $p1, 'quantity' => 2, 'unit_price' => '250', 'total_price' => '500', 'unit_cost' => '100'],
                ['id' => $id(801), 'sale_id' => $s2, 'product_id' => $p2, 'quantity' => 1, 'unit_price' => '1000', 'total_price' => '1000'],
                ['id' => $id(802), 'sale_id' => $s3, 'product_id' => $p1, 'quantity' => 1, 'unit_price' => '1', 'total_price' => '1'],          // sale was rejected
                ['id' => $id(803), 'sale_id' => $s1, 'product_id' => $p4, 'quantity' => 1, 'unit_price' => '1', 'total_price' => '1'],          // product of another business
                ['id' => $id(804), 'sale_id' => $s1, 'product_id' => $p1, 'quantity' => 0, 'unit_price' => '1', 'total_price' => '0'],
                ['id' => $id(805), 'sale_id' => $s4, 'product_id' => $p1, 'quantity' => 1, 'unit_price' => '250', 'total_price' => '250'],
            ],
            'debt_repayments' => [
                ['id' => $id(900), 'sale_id' => $s2, 'customer_id' => $cust1, 'amount' => '300.00', 'payment_method' => 'transfer', 'created_at' => '2026-03-10T10:00:00Z'],
                ['id' => $id(901), 'sale_id' => $id(999), 'amount' => '5'],
            ],
            'expenses' => [
                ['id' => $id(950), 'business_id' => $bA, 'category_id' => $id(460), 'amount' => '12000.00', 'description' => 'Fixture rent', 'payment_method' => 'bank_transfer', 'expense_date' => '2026-03-01'],
                ['id' => $id(951), 'business_id' => $bA, 'amount' => '0', 'description' => 'Zero', 'expense_date' => '2026-03-01'],
                ['id' => $id(952), 'business_id' => $bA, 'amount' => '10', 'description' => 'No date'],
            ],
        ];

        $data += [
            'loyalty_settings' => [['business_id' => $bA, 'enabled' => true, 'spend_per_point' => '5000', 'point_value' => '50', 'updated_by' => $uA]],
            'business_branding' => [['business_id' => $bA, 'logo_data' => 'javascript:alert(1)', 'phone' => '+0000000009', 'footer_note' => 'Thanks (fixture)'],
                ['business_id' => $bB, 'logo_data' => 'data:image/png;base64,iVBORw0KGgo=', 'email' => 'b@fixture.invalid']],
            'loyalty_ledger' => [
                ['seq' => 1, 'business_id' => $bA, 'customer_id' => $cust1, 'sale_id' => $s1, 'kind' => 'earn', 'money' => '537.50', 'points' => 3, 'progress_after' => '37.50', 'balance_after' => 3],
                ['seq' => 2, 'business_id' => $bA, 'customer_id' => $id(397), 'kind' => 'earn', 'points' => 1, 'balance_after' => 1],   // customer not imported
                ['business_id' => $bA, 'customer_id' => $cust1, 'kind' => 'earn', 'points' => 1],                                      // no seq
            ],
            'sale_edits' => [
                ['id' => $id(1000), 'sale_id' => $s1, 'edited_by' => $uA, 'reason' => 'price fix', 'old_total' => '500', 'new_total' => '537.50', 'paid_so_far' => '537.50', 'balance_due' => '0', 'before_items' => [['p' => 'x']], 'after_items' => '[{"p":"y"}]'],
                ['id' => $id(1001), 'sale_id' => $id(998), 'old_total' => '1', 'new_total' => '1', 'paid_so_far' => '0', 'balance_due' => '0', 'before_items' => [], 'after_items' => []],
            ],
            'purchase_orders' => [
                ['id' => $id(1100), 'business_id' => $bA, 'supplier_id' => $id(450), 'order_number' => 'PO-1', 'status' => 'sent', 'total_cost' => '2000.00', 'ordered_at' => $t],
                ['id' => $id(1101), 'business_id' => $bA, 'status' => 'draft', 'total_cost' => '1'],   // no order number
            ],
            'purchase_order_items' => [
                ['id' => $id(1110), 'purchase_order_id' => $id(1100), 'product_id' => $p1, 'product_name' => 'Fixture Soda', 'quantity_ordered' => 20, 'quantity_received' => 0, 'unit_cost' => '100', 'total_cost' => '2000'],
                ['id' => $id(1111), 'purchase_order_id' => $id(1100), 'product_id' => $p1, 'quantity_ordered' => 1, 'quantity_received' => 5, 'unit_cost' => '1'],
            ],
            'location_transfers' => [
                ['id' => $id(1200), 'business_id' => $bA, 'from_location_id' => $locA1, 'to_location_id' => $locA2, 'status' => 'completed', 'transfer_number' => 'TR-1', 'created_at' => $t],
                ['id' => $id(1201), 'business_id' => $bA, 'from_location_id' => $locA1, 'to_location_id' => $locA1, 'status' => 'pending'],
            ],
            'transfer_items' => [
                ['id' => $id(1210), 'transfer_id' => $id(1200), 'product_id' => $p1, 'quantity' => 2],
                ['id' => $id(1211), 'transfer_id' => $id(1200), 'product_id' => $p4, 'quantity_requested' => 1],
            ],
            'billing_history' => [
                ['id' => $id(1300), 'business_id' => $bA, 'plan' => 'pro', 'amount' => '9000', 'currency' => 'ngn', 'status' => 'successful', 'paystack_reference' => 'FIXTURE-REF-1', 'paid_at' => $t, 'provider' => 'paystack'],
                ['id' => $id(1301), 'business_id' => $bA, 'plan' => 'free', 'amount' => '0', 'currency' => 'NGN', 'status' => 'successful', 'payment_ref' => 'FIXTURE-REF-2'],
                ['id' => $id(1302), 'business_id' => $bA, 'plan' => 'growth', 'amount' => '1000', 'currency' => 'NGN', 'status' => 'successful', 'payment_ref' => 'FIXTURE-REF-3', 'provider' => 'manual'],
            ],
        ];

        $tables = [];
        foreach ($data as $name => $rows) {
            $lines = array_map(static fn (array $r) => json_encode($r, JSON_UNESCAPED_SLASHES), $rows);
            if ($name === 'categories') {
                $lines[] = '{this line is not json';   // malformed line
            }
            file_put_contents("$dir/$name.ndjson", implode("\n", $lines) . "\n");
            $tables[$name] = ['file' => "$name.ndjson", 'rows' => count($lines), 'sha256' => hash_file('sha256', "$dir/$name.ndjson")];
        }
        file_put_contents("$dir/manifest.json", json_encode(['fixture' => true, 'exported_at' => '2026-01-01T00:00:00Z', 'tables' => $tables], JSON_PRETTY_PRINT));
        return compact('uA', 'uStaff', 'uB', 'bA', 'bB', 'p1', 'p2', 'p4', 'locA1', 's1', 's2', 's4', 'cust1', 'cust2');
    }
}
