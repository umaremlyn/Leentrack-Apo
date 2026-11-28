<?php
declare(strict_types=1);

namespace LeenTrack\Tests\Integration;

use LeenTrack\Core\Uuid;

/** Tailoring pack: measurements and work orders. The money rules are the point of these tests. */
final class OrderTest extends ApiTestCase
{
    /** @return array{token:string,business_id:string,customer:string} */
    private function shop(string $email = 'tailor@example.com', string $biz = 'Tunde Tailors'): array
    {
        $o = $this->signup($email, $biz);
        $o['customer'] = $this->customer($o, 'Ada Obi');
        return $o;
    }

    private function customer(array $o, string $name): string
    {
        [$s, $j] = $this->call('POST', '/customers', ['name' => $name, 'phone' => '08030000000'], $o['token'], $o['business_id']);
        $this->assertSame(201, $s, json_encode($j));
        return (string) $j['data']['id'];
    }

    /** @param array<string,mixed> $extra */
    private function order(array $o, array $extra = [], int $expect = 201): array
    {
        [$s, $j] = $this->call('POST', '/orders', $extra + ['customer_id' => $o['customer'], 'title' => 'Agbada, 2 pieces', 'total_amount' => '40000.00', 'client_operation_id' => Uuid::v4()], $o['token'], $o['business_id']);
        $this->assertSame($expect, $s, json_encode($j));
        return $j;
    }

    private function pay(array $o, string $orderId, string $amount, ?string $op = null, string $method = 'cash', int $expect = 201): array
    {
        [$s, $j] = $this->call('POST', "/orders/$orderId/payments", ['amount' => $amount, 'method' => $method, 'client_operation_id' => $op ?? Uuid::v4()], $o['token'], $o['business_id']);
        $this->assertSame($expect, $s, json_encode($j));
        return $j;
    }

    // ------------------------------------------------------------------ orders and money
    public function testAnOrderStartsReceivedWithTheAgreedPriceAndNothingPaid(): void
    {
        $o = $this->shop();
        $j = $this->order($o, ['due_date' => '2031-01-15', 'details' => 'Blue and gold']);
        $d = $j['data'];
        $this->assertSame('ORD-0001', $d['order_number']);
        $this->assertSame(['received', '40000.00', '0.00', '40000.00', false], [$d['stage'], $d['total_amount'], $d['paid'], $d['balance'], $d['closed']]);
        $this->assertSame('Ada Obi', $d['customer']['name']);
        $this->assertSame(['received'], array_column($d['events'], 'stage'));
        $this->assertSame('ORD-0002', $this->order($o)['data']['order_number'], 'numbers count up per business');
    }

    public function testADepositIsRecordedWithTheOrderAndNeverMoreThanThePrice(): void
    {
        $o = $this->shop();
        $d = $this->order($o, ['deposit_amount' => '15000.00', 'deposit_method' => 'bank_transfer'])['data'];
        $this->assertSame(['15000.00', '25000.00'], [$d['paid'], $d['balance']]);
        $this->assertCount(1, $d['payments']);
        $this->assertSame('bank_transfer', $d['payments'][0]['method']);
        [$s, $j] = $this->call('POST', '/orders', ['customer_id' => $o['customer'], 'title' => 'X', 'total_amount' => '100.00', 'deposit_amount' => '100.01', 'client_operation_id' => Uuid::v4()], $o['token'], $o['business_id']);
        $this->assertSame(422, $s);
        $this->assertArrayHasKey('deposit_amount', $j['error']['fields'] ?? $j['error']['details'] ?? $j['error']);
    }

    public function testPaymentsAddUpAndCanNeverExceedTheBalance(): void
    {
        $o = $this->shop();
        $id = $this->order($o, ['total_amount' => '1000.00'])['data']['id'];
        $this->assertSame(['400.00', '600.00'], [$this->pay($o, $id, '400.00')['data']['paid'], $this->pay($o, $id, '0.00', null, 'cash', 422)['data']['balance'] ?? '600.00']);
        $j = $this->pay($o, $id, '600.01', null, 'cash', 422);
        $this->assertArrayHasKey('amount', $j['error']['fields'] ?? $j['error']['details'] ?? $j['error']);
        $done = $this->pay($o, $id, '600.00')['data'];
        $this->assertSame(['1000.00', '0.00'], [$done['paid'], $done['balance']]);
        $this->pay($o, $id, '1.00', null, 'cash', 409);                                       // nothing owed any more
    }

    public function testReplayingAPaymentWithTheSameOperationIdDoesNotPayTwice(): void
    {
        $o = $this->shop();
        $id = $this->order($o, ['total_amount' => '1000.00'])['data']['id'];
        $op = Uuid::v4();
        $first = $this->pay($o, $id, '300.00', $op);
        $again = $this->pay($o, $id, '300.00', $op, 'cash', 200);
        $this->assertTrue($again['meta']['replayed']);
        $this->assertSame('300.00', $again['data']['paid'], 'one payment, not two');
        $this->assertCount(1, $again['data']['payments']);
        $this->pay($o, $id, '250.00', $op, 'cash', 409);                                      // same id, different content
        $this->assertSame($first['data']['paid'], '300.00');
    }

    public function testReplayingOrderCreationDoesNotCreateASecondOrderOrASecondDeposit(): void
    {
        $o = $this->shop();
        $op = Uuid::v4();
        $a = $this->order($o, ['client_operation_id' => $op, 'deposit_amount' => '5000.00']);
        $b = $this->order($o, ['client_operation_id' => $op, 'deposit_amount' => '5000.00'], 200);
        $this->assertSame($a['data']['id'], $b['data']['id']);
        $this->assertTrue($b['meta']['replayed']);
        $this->assertSame('5000.00', $b['data']['paid']);
        $this->assertSame(1, (int) $this->pdo->query("SELECT COUNT(*) FROM work_orders WHERE business_id='{$o['business_id']}'")->fetchColumn());
        $this->order($o, ['client_operation_id' => $op, 'total_amount' => '41000.00'], 409);
    }

    public function testAnOrderIsCollectedOnlyWhenPaidInFullAndThenIsClosedForGood(): void
    {
        $o = $this->shop();
        $id = $this->order($o, ['total_amount' => '1000.00', 'deposit_amount' => '400.00'])['data']['id'];
        foreach (['cutting', 'sewing', 'fitting', 'ready'] as $stage) {
            [$s, $j] = $this->call('POST', "/orders/$id/stage", ['stage' => $stage], $o['token'], $o['business_id']);
            $this->assertSame([200, $stage], [$s, $j['data']['stage']], json_encode($j));
        }
        [$s, $j] = $this->call('POST', "/orders/$id/stage", ['stage' => 'collected'], $o['token'], $o['business_id']);
        $this->assertSame([409, 'balance_due'], [$s, $j['error']['code']]);
        $this->assertStringContainsString('600.00', $j['error']['message']);
        $this->pay($o, $id, '600.00');
        [$s, $j] = $this->call('POST', "/orders/$id/stage", ['stage' => 'collected'], $o['token'], $o['business_id']);
        $this->assertSame([200, true], [$s, $j['data']['closed']]);
        [$s, $j] = $this->call('POST', "/orders/$id/stage", ['stage' => 'fitting'], $o['token'], $o['business_id']);
        $this->assertSame([409, 'closed'], [$s, $j['error']['code']]);
        [$s] = $this->call('PATCH', "/orders/$id", ['title' => 'Changed'], $o['token'], $o['business_id']);
        $this->assertSame(409, $s);
    }

    public function testAnOrderCanGoBackToFittingAfterAnAdjustment(): void
    {
        $o = $this->shop();
        $id = $this->order($o)['data']['id'];
        foreach (['ready', 'fitting'] as $stage) {
            [$s, $j] = $this->call('POST', "/orders/$id/stage", ['stage' => $stage, 'note' => 'sleeve too tight'], $o['token'], $o['business_id']);
            $this->assertSame([200, $stage], [$s, $j['data']['stage']]);
        }
        [, $j] = $this->call('GET', "/orders/$id", null, $o['token'], $o['business_id']);
        $this->assertSame(['received', 'ready', 'fitting'], array_column($j['data']['events'], 'stage'));
        [$s] = $this->call('POST', "/orders/$id/stage", ['stage' => 'dancing'], $o['token'], $o['business_id']);
        $this->assertSame(422, $s);
    }

    public function testTheOwnerCanCancelAnUntouchedOrderButNotOneWithMoneyOnIt(): void
    {
        $o = $this->shop();
        $paid = $this->order($o, ['deposit_amount' => '100.00'])['data']['id'];
        [$s, $j] = $this->call('POST', "/orders/$paid/cancel", ['reason' => 'changed mind'], $o['token'], $o['business_id']);
        $this->assertSame([409, 'has_payments'], [$s, $j['error']['code']]);
        $free = $this->order($o)['data']['id'];
        [$s, $j] = $this->call('POST', "/orders/$free/cancel", ['reason' => 'changed mind'], $o['token'], $o['business_id']);
        $this->assertSame([200, 'cancelled', true], [$s, $j['data']['stage'], $j['data']['closed']]);
        $this->pay($o, $free, '10.00', null, 'cash', 409);
        [$s] = $this->call('POST', "/orders/$free/cancel", [], $o['token'], $o['business_id']);
        $this->assertSame(422, $s, 'a reason is required');
    }

    public function testThePriceCannotBeEditedBelowWhatIsAlreadyPaid(): void
    {
        $o = $this->shop();
        $id = $this->order($o, ['total_amount' => '1000.00', 'deposit_amount' => '600.00'])['data']['id'];
        [$s] = $this->call('PATCH', "/orders/$id", ['total_amount' => '599.99'], $o['token'], $o['business_id']);
        $this->assertSame(422, $s);
        [$s, $j] = $this->call('PATCH', "/orders/$id", ['total_amount' => '900.00', 'due_date' => '2031-02-01'], $o['token'], $o['business_id']);
        $this->assertSame([200, '300.00', '2031-02-01'], [$s, $j['data']['balance'], $j['data']['due_date']]);
    }

    public function testListFiltersAndTheSummaryAddUpFromTheServer(): void
    {
        $o = $this->shop();
        $a = $this->order($o, ['title' => 'Kaftan', 'total_amount' => '1000.00', 'deposit_amount' => '250.00', 'due_date' => '2001-01-01'])['data']['id'];
        $this->order($o, ['title' => 'Suit', 'total_amount' => '2000.00']);
        $this->call('POST', "/orders/$a/stage", ['stage' => 'cutting'], $o['token'], $o['business_id']);
        [, $j] = $this->call('GET', '/orders?stage=cutting', null, $o['token'], $o['business_id']);
        $this->assertSame(['Kaftan'], array_column($j['data'], 'title'));
        [, $j] = $this->call('GET', '/orders?overdue=1', null, $o['token'], $o['business_id']);
        $this->assertSame(['Kaftan'], array_column($j['data'], 'title'));
        [, $j] = $this->call('GET', '/orders?search=suit', null, $o['token'], $o['business_id']);
        $this->assertSame(['Suit'], array_column($j['data'], 'title'));
        [, $j] = $this->call('GET', '/orders/summary', null, $o['token'], $o['business_id']);
        $s = $j['data'];
        $this->assertSame([2, 1, '2750.00', '250.00'], [$s['open'], $s['overdue'], $s['owed'], $s['received_this_month']]);
        $this->assertSame(['received' => 1, 'cutting' => 1, 'sewing' => 0, 'fitting' => 0, 'ready' => 0], $s['by_stage']);
        [$s] = $this->call('GET', '/orders?color=red', null, $o['token'], $o['business_id']);
        $this->assertSame(422, $s, 'unknown filters are refused');
    }

    // ------------------------------------------------------------------ measurements
    public function testMeasurementsAreStoredAsCleanNumbersAndLinkToAnOrderOfTheSameCustomer(): void
    {
        $o = $this->shop();
        [$s, $j] = $this->call('POST', '/measurements', ['customer_id' => $o['customer'], 'label' => "Men's", 'unit' => 'in', 'fields' => ['Neck' => '15.5', 'Chest' => 40, 'Waist' => '', 'Shoulder' => '18'], 'notes' => 'prefers loose'], $o['token'], $o['business_id']);
        $this->assertSame(201, $s, json_encode($j));
        $this->assertSame(['Neck' => '15.50', 'Chest' => '40.00', 'Shoulder' => '18.00'], (array) $j['data']['fields'], 'blank boxes are simply not measured');
        $mid = $j['data']['id'];
        $linked = $this->order($o, ['measurement_id' => $mid])['data'];
        $this->assertSame($mid, $linked['measurement']['id']);
        $other = $this->customer($o, 'Chidi Eze');
        [$s, $j] = $this->call('POST', '/orders', ['customer_id' => $other, 'title' => 'Shirt', 'total_amount' => '500.00', 'measurement_id' => $mid, 'client_operation_id' => Uuid::v4()], $o['token'], $o['business_id']);
        $this->assertSame(422, $s, "someone else's measurements cannot be attached");
        [, $j] = $this->call('GET', "/measurements?customer_id={$o['customer']}", null, $o['token'], $o['business_id']);
        $this->assertCount(1, $j['data']);
    }

    public function testBadMeasurementsAreRefused(): void
    {
        $o = $this->shop();
        foreach ([['Neck' => 'abc'], ['Neck' => '-3'], ['Neck' => '1000'], [], ['Neck' => ''], ['<script>' => '4']] as $fields) {
            [$s] = $this->call('POST', '/measurements', ['customer_id' => $o['customer'], 'label' => 'X', 'fields' => $fields], $o['token'], $o['business_id']);
            $this->assertSame(422, $s, json_encode($fields));
        }
        [$s] = $this->call('POST', '/measurements', ['customer_id' => Uuid::v4(), 'label' => 'X', 'fields' => ['Neck' => '15']], $o['token'], $o['business_id']);
        $this->assertSame(404, $s, 'unknown customer');
    }

    public function testUpdatingAndRemovingMeasurements(): void
    {
        $o = $this->shop();
        [, $j] = $this->call('POST', '/measurements', ['customer_id' => $o['customer'], 'label' => 'Women', 'fields' => ['Bust' => '34']], $o['token'], $o['business_id']);
        $id = $j['data']['id'];
        [$s, $j] = $this->call('PATCH', "/measurements/$id", ['fields' => ['Bust' => '35', 'Hip' => '40'], 'unit' => 'cm'], $o['token'], $o['business_id']);
        $this->assertSame([200, 'cm', ['Bust' => '35.00', 'Hip' => '40.00']], [$s, $j['data']['unit'], (array) $j['data']['fields']]);
        [$s] = $this->call('DELETE', "/measurements/$id", null, $o['token'], $o['business_id']);
        $this->assertSame(200, $s);
        [, $j] = $this->call('GET', '/measurements', null, $o['token'], $o['business_id']);
        $this->assertSame([], $j['data']);
    }

    // ------------------------------------------------------------------ who may do what, and isolation
    public function testAnotherBusinessCanNeitherSeeNorTouchMyOrdersMeasurementsOrCustomers(): void
    {
        $a = $this->shop('a@example.com', 'Shop A');
        $b = $this->shop('b@example.com', 'Shop B');
        $id = $this->order($a, ['deposit_amount' => '50.00'])['data']['id'];
        [, $m] = $this->call('POST', '/measurements', ['customer_id' => $a['customer'], 'label' => 'X', 'fields' => ['Neck' => '15']], $a['token'], $a['business_id']);
        foreach ([['GET', "/orders/$id"], ['PATCH', "/orders/$id", ['title' => 'x']], ['POST', "/orders/$id/stage", ['stage' => 'cutting']], ['POST', "/orders/$id/cancel", ['reason' => 'x']],
                  ['POST', "/orders/$id/payments", ['amount' => '1.00', 'client_operation_id' => Uuid::v4()]], ['PATCH', "/measurements/{$m['data']['id']}", ['label' => 'x']], ['DELETE', "/measurements/{$m['data']['id']}"]] as $c) {
            [$s] = $this->call($c[0], $c[1], $c[2] ?? null, $b['token'], $b['business_id']);
            $this->assertSame(404, $s, "{$c[0]} {$c[1]}");
        }
        [, $j] = $this->call('GET', '/orders?status=all', null, $b['token'], $b['business_id']);
        $this->assertSame([], $j['data']);
        [$s] = $this->call('POST', '/orders', ['customer_id' => $a['customer'], 'title' => 'x', 'total_amount' => '1.00', 'client_operation_id' => Uuid::v4()], $b['token'], $b['business_id']);
        $this->assertSame(404, $s, "an order cannot be opened for another business's customer");
        [$s] = $this->call('GET', '/orders', null, $b['token'], $a['business_id']);
        $this->assertContains($s, [403, 404], "naming someone else's business id is refused");
        [$s] = $this->call('GET', '/orders');
        $this->assertSame(401, $s);
    }

    public function testACashierTakesOrdersAndPaymentsButOnlyAManagerCancels(): void
    {
        $o = $this->shop();
        $this->setPlan($o['business_id'], 'growth');
        $cashier = $this->addStaff($o, 'cashier@example.com', 'cashier');
        $c = ['token' => $cashier['token'], 'business_id' => $o['business_id'], 'customer' => $o['customer']];
        $id = $this->order($c, ['deposit_amount' => '10.00'])['data']['id'];
        $this->pay($c, $id, '5.00');
        [$s] = $this->call('POST', "/orders/$id/stage", ['stage' => 'cutting'], $c['token'], $c['business_id']);
        $this->assertSame(200, $s);
        $free = $this->order($c)['data']['id'];
        [$s] = $this->call('POST', "/orders/$free/cancel", ['reason' => 'x'], $c['token'], $c['business_id']);
        $this->assertSame(403, $s, 'cancelling is a manager decision');
        [$s] = $this->call('POST', "/orders/$free/cancel", ['reason' => 'customer called'], $o['token'], $o['business_id']);
        $this->assertSame(200, $s);
    }

    public function testEveryMoneyChangeIsAudited(): void
    {
        $o = $this->shop();
        $id = $this->order($o, ['deposit_amount' => '100.00'])['data']['id'];
        $this->pay($o, $id, '50.00');
        $n = (int) $this->pdo->query("SELECT COUNT(*) FROM audit_logs WHERE business_id='{$o['business_id']}' AND action IN ('order.create','order.payment')")->fetchColumn();
        $this->assertSame(2, $n);
    }

    public function testDeletingTheAccountRemovesOrdersPaymentsAndMeasurementsWithoutErrors(): void
    {
        $o = $this->shop('gone@example.com', 'Gone Tailors');
        $id = $this->order($o, ['deposit_amount' => '100.00'])['data']['id'];
        $this->pay($o, $id, '50.00');
        $this->call('POST', "/orders/$id/stage", ['stage' => 'cutting'], $o['token'], $o['business_id']);
        $this->call('POST', '/measurements', ['customer_id' => $o['customer'], 'label' => 'X', 'fields' => ['Neck' => '15']], $o['token'], $o['business_id']);
        [$s] = $this->call('POST', '/me/deletion', ['password' => self::PW, 'confirm' => 'DELETE'], $o['token']);
        $this->assertSame(202, $s);
        $this->pdo->exec("UPDATE users SET deletion_scheduled_at = '2000-01-01' WHERE id=(SELECT owner_user_id FROM businesses WHERE id='{$o['business_id']}')");
        $r = (new \LeenTrack\Services\Container($this->app))->account()->purgeDue();
        $this->assertSame(1, $r['accounts']);
        foreach (['work_orders', 'work_order_payments', 'work_order_events', 'measurement_sets'] as $table) {
            $this->assertSame(0, (int) $this->pdo->query("SELECT COUNT(*) FROM $table WHERE business_id='{$o['business_id']}'")->fetchColumn(), $table);
        }
    }
}
