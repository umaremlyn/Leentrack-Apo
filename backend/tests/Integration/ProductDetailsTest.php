<?php
declare(strict_types=1);

namespace LeenTrack\Tests\Integration;

/** Trade details on items: expiry/batch (pharmacy) and duration/rate (beauty, professional services), plus the expiring-stock list. */
final class ProductDetailsTest extends ApiTestCase
{
    private function shop(string $email = 'pharm@example.com', string $biz = 'Care Pharmacy'): array
    {
        return $this->signup($email, $biz);
    }

    private function day(int $offset): string
    {
        return gmdate('Y-m-d', strtotime(($offset >= 0 ? '+' : '') . $offset . ' days'));
    }

    /** @param array<string,mixed> $extra */
    private function item(array $o, string $name, array $extra = [], int $expect = 201, int $stock = 5): array
    {
        [$s, $j] = $this->call('POST', '/products', $extra + ['name' => $name, 'selling_price' => '100.00', 'cost_price' => '60.00', 'stock_quantity' => $stock], $o['token'], $o['business_id']);
        $this->assertSame($expect, $s, json_encode($j));
        return $j;
    }

    public function testAProductKeepsItsExpiryAndBatchAndAServiceItsDurationAndRate(): void
    {
        $o = $this->shop();
        $p = $this->item($o, 'Amoxicillin 500mg', ['details' => ['expiry_date' => $this->day(200), 'batch_no' => 'B-2041']])['data'];
        $this->assertSame([$this->day(200), 'B-2041', null, null], array_values($p['details']));
        $s = $this->item($o, 'Haircut', ['item_type' => 'service', 'details' => ['duration_minutes' => 45, 'rate_unit' => 'fixed']])['data'];
        $this->assertSame([null, null, 45, 'fixed'], array_values($s['details']));
        $plain = $this->item($o, 'Soap')['data'];
        $this->assertSame([null, null, null, null], array_values($plain['details']), 'an item with no details still has the object, all empty');
        [, $j] = $this->call('GET', "/products/{$p['id']}", null, $o['token'], $o['business_id']);
        $this->assertSame('B-2041', $j['data']['details']['batch_no']);
        [, $j] = $this->call('GET', '/products', null, $o['token'], $o['business_id']);
        $byName = array_column($j['data'], null, 'name');
        $this->assertSame('B-2041', $byName['Amoxicillin 500mg']['details']['batch_no']);
        $this->assertSame(45, $byName['Haircut']['details']['duration_minutes']);
    }

    public function testExpiryBelongsToProductsAndDurationToServices(): void
    {
        $o = $this->shop();
        $j = $this->item($o, 'Facial', ['item_type' => 'service', 'details' => ['expiry_date' => $this->day(10)]], 422);
        $this->assertArrayHasKey('details.expiry_date', $j['error']['fields'] ?? $j['error']['details'] ?? $j['error']);
        $j = $this->item($o, 'Syrup', ['details' => ['duration_minutes' => 30]], 422);
        $this->assertArrayHasKey('details.duration_minutes', $j['error']['fields'] ?? $j['error']['details'] ?? $j['error']);
    }

    public function testBadDetailsAreRefused(): void
    {
        $o = $this->shop();
        foreach ([['expiry_date' => '2027-02-30'], ['expiry_date' => 'soon'], ['expiry_date' => '1999-01-01'], ['batch_no' => str_repeat('x', 61)], ['colour' => 'red'], ['duration_minutes' => 4], ['rate_unit' => 'week']] as $d) {
            $this->item($o, 'X' . md5(json_encode($d)), ['item_type' => isset($d['duration_minutes']) || isset($d['rate_unit']) ? 'service' : 'product', 'details' => $d], 422);
        }
        $this->item($o, 'Y', ['details' => 'tomorrow'], 422);
        $this->item($o, 'Z', ['details' => ['a', 'b']], 422);
    }

    public function testDetailsMergeOnEditAndClearWhenEmptied(): void
    {
        $o = $this->shop();
        $id = $this->item($o, 'Paracetamol', ['details' => ['expiry_date' => $this->day(100), 'batch_no' => 'B1']])['data']['id'];
        [$s, $j] = $this->call('PATCH', "/products/$id", ['details' => ['batch_no' => 'B2']], $o['token'], $o['business_id']);
        $this->assertSame([200, $this->day(100), 'B2'], [$s, $j['data']['details']['expiry_date'], $j['data']['details']['batch_no']], 'only what was sent changes');
        [$s, $j] = $this->call('PATCH', "/products/$id", ['name' => 'Paracetamol 500', 'selling_price' => '120.00'], $o['token'], $o['business_id']);
        $this->assertSame([200, 'B2'], [$s, $j['data']['details']['batch_no']], 'an edit that does not mention details leaves them alone');
        [$s, $j] = $this->call('PATCH', "/products/$id", ['details' => ['expiry_date' => null, 'batch_no' => null]], $o['token'], $o['business_id']);
        $this->assertSame([200, [null, null, null, null]], [$s, array_values($j['data']['details'])]);
        $this->assertSame(0, (int) $this->pdo->query("SELECT COUNT(*) FROM product_details WHERE product_id='$id'")->fetchColumn(), 'an all-empty row is removed');
    }

    public function testTheExpiringListShowsExpiredAndSoonStockOnlyAndNeverAnotherBusinesss(): void
    {
        $o = $this->shop();
        $this->item($o, 'Expired syrup', ['details' => ['expiry_date' => $this->day(-20), 'batch_no' => 'E1']]);
        $this->item($o, 'Soon tablets', ['details' => ['expiry_date' => $this->day(30)]]);
        $this->item($o, 'Far tablets', ['details' => ['expiry_date' => $this->day(400)]]);
        $this->item($o, 'Expired but none left', ['details' => ['expiry_date' => $this->day(-5)]], 201, 0);
        $gone = $this->item($o, 'Expired and archived', ['details' => ['expiry_date' => $this->day(-9)]])['data']['id'];
        $this->call('DELETE', "/products/$gone", null, $o['token'], $o['business_id']);
        $this->item($o, 'No date');
        [$s, $j] = $this->call('GET', '/products/expiring', null, $o['token'], $o['business_id']);
        $this->assertSame(200, $s, json_encode($j));
        $this->assertSame(['Expired syrup', 'Soon tablets'], array_column($j['data'], 'name'), 'soonest first; none-left, archived, far and undated items are left out');
        $this->assertSame(['expired', 'soon'], array_column($j['data'], 'status'));
        $this->assertTrue($j['data'][0]['days_left'] < 0 && $j['data'][1]['days_left'] > 0);
        $this->assertSame([90, 1, 1], [$j['meta']['days'], $j['meta']['expired'], $j['meta']['soon']]);
        [, $j] = $this->call('GET', '/products/expiring?days=10', null, $o['token'], $o['business_id']);
        $this->assertSame(['Expired syrup'], array_column($j['data'], 'name'));
        [, $j] = $this->call('GET', '/products/expiring?days=500', null, $o['token'], $o['business_id']);
        $this->assertSame(['Expired syrup', 'Soon tablets', 'Far tablets'], array_column($j['data'], 'name'));
        foreach (['days=0', 'days=abc', 'days=731', 'colour=red'] as $q) {
            [$s] = $this->call('GET', "/products/expiring?$q", null, $o['token'], $o['business_id']);
            $this->assertSame(422, $s, $q);
        }
        $b = $this->shop('other@example.com', 'Other Pharmacy');
        [, $j] = $this->call('GET', '/products/expiring', null, $b['token'], $b['business_id']);
        $this->assertSame([], $j['data']);
    }

    public function testACashierCanSeeWhatIsExpiringButCannotChangeDetails(): void
    {
        $o = $this->shop();
        $this->setPlan($o['business_id'], 'growth');
        $id = $this->item($o, 'Soon tablets', ['details' => ['expiry_date' => $this->day(20)]])['data']['id'];
        $cashier = $this->addStaff($o, 'cashier@example.com', 'cashier');
        [$s, $j] = $this->call('GET', '/products/expiring', null, $cashier['token'], $o['business_id']);
        $this->assertSame([200, 1], [$s, count($j['data'])]);
        [$s] = $this->call('PATCH', "/products/$id", ['details' => ['batch_no' => 'HACK']], $cashier['token'], $o['business_id']);
        $this->assertSame(403, $s);
    }

    public function testDeletingTheAccountRemovesProductDetailsToo(): void
    {
        $o = $this->shop('gone@example.com', 'Gone Pharmacy');
        $this->item($o, 'Syrup', ['details' => ['expiry_date' => $this->day(50), 'batch_no' => 'G1']]);
        [$s] = $this->call('POST', '/me/deletion', ['password' => self::PW, 'confirm' => 'DELETE'], $o['token']);
        $this->assertSame(202, $s);
        $this->pdo->exec("UPDATE users SET deletion_scheduled_at = '2000-01-01' WHERE id=(SELECT owner_user_id FROM businesses WHERE id='{$o['business_id']}')");
        $this->assertSame(1, (new \LeenTrack\Services\Container($this->app))->account()->purgeDue()['accounts']);
        $this->assertSame(0, (int) $this->pdo->query("SELECT COUNT(*) FROM product_details WHERE business_id='{$o['business_id']}'")->fetchColumn());
    }
}
