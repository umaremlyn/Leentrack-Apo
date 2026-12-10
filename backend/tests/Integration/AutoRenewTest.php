<?php
declare(strict_types=1);

namespace LeenTrack\Tests\Integration;

use LeenTrack\Core\Clock;
use LeenTrack\Mail\FileMailer;
use LeenTrack\Tests\Support\FakeGateway;

/** Opt-in automatic renewal: only the owner's reusable card is kept (encrypted), charged at most twice per end date, never retried when the outcome is unknown. */
final class AutoRenewTest extends ApiTestCase
{
    private FakeGateway $gw;
    private const CARD = ['authorization_code' => 'AUTH_secretcode123', 'brand' => 'visa', 'last4' => '4081'];

    protected function setUp(): void
    {
        parent::setUp();
        $this->boot(['app_key' => 'base64:' . base64_encode(str_repeat('k', 32))]);
        $this->gw = new FakeGateway();
        $this->container->setGateway($this->gw);
        $this->container->setMailer(new FileMailer());
        Clock::freeze($this->at('2026-03-01 10:00:00'));
    }

    private function at(string $utc): \DateTimeImmutable
    {
        return new \DateTimeImmutable($utc, new \DateTimeZone('UTC'));
    }

    /** Owner pays for Growth (monthly, ends 2026-03-31 10:00) ticking "renew automatically". @param array<string,mixed> $remote what the provider says about the payment */
    private function subscribed(array $remote, string $email = 'owner@example.com'): array
    {
        $o = $this->signup($email);
        [$s, $j] = $this->call('POST', '/billing/checkout', ['plan' => 'growth', 'cycle' => 'monthly', 'auto_renew' => true], $o['token'], $o['business_id']);
        $this->assertSame(201, $s, json_encode($j));
        $ref = $j['data']['payment']['reference'];
        $this->gw->pay($ref, $remote);
        [$s] = $this->call('POST', '/billing/verify', ['reference' => $ref], $o['token'], $o['business_id']);
        $this->assertSame(200, $s);
        return $o;
    }

    private function renewState(array $o): array
    {
        return $this->call('GET', '/billing/auto-renew', null, $o['token'], $o['business_id'])[1]['data'];
    }

    private function renewalRow(array $o): ?array
    {
        return $this->pdo->query("SELECT * FROM auto_renewals WHERE business_id='{$o['business_id']}'")->fetch() ?: null;
    }

    private function expiry(array $o): string
    {
        return (string) $this->pdo->query("SELECT DATE_FORMAT(plan_expiry,'%Y-%m-%d %H:%i') FROM businesses WHERE id='{$o['business_id']}'")->fetchColumn();
    }

    private function good(): array
    {
        return ['customer_email' => 'owner@example.com', 'card' => self::CARD];
    }

    public function testTheOwnersReusableCardIsKeptEncryptedAndShownWithoutItsToken(): void
    {
        $o = $this->subscribed($this->good());
        $row = $this->renewalRow($o);
        $this->assertNotNull($row);
        $this->assertStringNotContainsString('secretcode', (string) $row['authorization_enc'], 'the token is not stored in the clear');
        $this->assertNotSame('', $row['authorization_enc']);
        $st = $this->renewState($o);
        $this->assertSame([true, true, 'growth', 'monthly', 'visa', '4081'], [$st['available'], $st['enabled'], $st['plan'], $st['cycle'], $st['card_brand'], $st['card_last4']]);
        $this->assertStringNotContainsString('secretcode', json_encode($st));
        $this->assertStringNotContainsString('authorization', json_encode($st));
    }

    public function testNothingIsSavedForSomeoneElsesCardANonReusableCardOrWhenNotAsked(): void
    {
        $a = $this->subscribed(['customer_email' => 'staff@example.com', 'card' => self::CARD], 'a@example.com');
        $this->assertNull($this->renewalRow($a), "not the owner's e-mail");
        $b = $this->subscribed(['customer_email' => 'b@example.com', 'card' => null], 'b@example.com');
        $this->assertNull($this->renewalRow($b), 'a card the provider says cannot be reused');
        $c = $this->signup('c@example.com');
        [, $j] = $this->call('POST', '/billing/checkout', ['plan' => 'growth', 'cycle' => 'monthly'], $c['token'], $c['business_id']);
        $this->gw->pay($j['data']['payment']['reference'], ['customer_email' => 'c@example.com', 'card' => self::CARD]);
        $this->call('POST', '/billing/verify', ['reference' => $j['data']['payment']['reference']], $c['token'], $c['business_id']);
        $this->assertNull($this->renewalRow($c), 'the box was not ticked');
    }

    public function testWithoutAKeyOnTheServerTheOptionIsRefusedInsteadOfStoringInTheClear(): void
    {
        $this->boot(['app_key' => '']);
        $this->container->setGateway($this->gw);
        $o = $this->signup('nokey@example.com');
        [$s, $j] = $this->call('POST', '/billing/checkout', ['plan' => 'growth', 'cycle' => 'monthly', 'auto_renew' => true], $o['token'], $o['business_id']);
        $this->assertSame([503, 'auto_renew_unavailable'], [$s, $j['error']['code']]);
        $this->assertFalse($this->renewState($o)['available']);
        $this->assertSame(0, (int) $this->pdo->query('SELECT COUNT(*) FROM payments')->fetchColumn(), 'no payment row was created');
    }

    public function testTurningItOffDeletesTheStoredToken(): void
    {
        $o = $this->subscribed($this->good());
        [$s, $j] = $this->call('DELETE', '/billing/auto-renew', null, $o['token'], $o['business_id']);
        $this->assertSame([200, false], [$s, $j['data']['enabled']]);
        $this->assertNull($this->renewalRow($o), 'the row, and so the token, is gone');
        $this->assertSame(1, (int) $this->pdo->query("SELECT COUNT(*) FROM audit_logs WHERE action='billing.auto_renew_off'")->fetchColumn());
    }

    public function testOnlyThePersonWhoManagesBillingSeesOrChangesIt(): void
    {
        $o = $this->subscribed($this->good());
        $this->setPlan($o['business_id'], 'plus', '2999-01-01 00:00:00');
        $cashier = $this->addStaff($o, 'cashier@example.com', 'cashier');
        $this->assertSame(403, $this->call('GET', '/billing/auto-renew', null, $cashier['token'], $o['business_id'])[0]);
        $this->assertSame(403, $this->call('DELETE', '/billing/auto-renew', null, $cashier['token'], $o['business_id'])[0]);
        $other = $this->signup('other@example.com');
        $this->assertFalse($this->renewState($other)['enabled'], "another business never sees this business's card");
    }

    public function testTheJobChargesTheSavedCardWithinADayOfTheEndDateAndExtendsFromTheOldEndDate(): void
    {
        $o = $this->subscribed($this->good());
        $this->assertSame('2026-03-31 10:00', $this->expiry($o));
        Clock::freeze($this->at('2026-03-15 10:00:00'));
        $this->assertSame(0, $this->container->billing()->runAutoRenew()['checked'], 'two weeks early: not due');
        Clock::freeze($this->at('2026-03-30 12:00:00'));
        $r = $this->container->billing()->runAutoRenew();
        $this->assertSame([1, 1, 0], [$r['checked'], $r['charged'], $r['failed']]);
        $this->assertCount(1, $this->gw->charges);
        $this->assertSame('AUTH_secretcode123', $this->gw->charges[0]['authorization_code']);
        $this->assertSame(100000, $this->gw->charges[0]['amount_minor'], 'the server price, never anything else');
        $this->assertStringStartsWith('LT-AR-', $this->gw->charges[0]['reference']);
        $this->assertSame('2026-04-30 10:00', $this->expiry($o), 'a month is added after the OLD end date');
        $this->assertSame('success', $this->renewalRow($o)['last_result']);
        $this->assertSame(0, $this->container->billing()->runAutoRenew()['checked'], 'the new end date is a month away: nothing more to do');
        $this->assertCount(1, $this->gw->charges);
    }

    public function testADeclinedCardIsTriedAtMostTwiceTwentyHoursApartAndTheOwnerIsTold(): void
    {
        $o = $this->subscribed($this->good());
        $this->gw->chargeResult = 'failed';
        Clock::freeze($this->at('2026-03-30 12:00:00'));
        $this->assertSame(1, $this->container->billing()->runAutoRenew()['failed']);
        $this->assertSame('failed', $this->renewalRow($o)['last_result']);
        $this->assertStringContainsString('could not renew', FileMailer::last('owner@example.com')['subject']);
        Clock::freeze($this->at('2026-03-30 20:00:00'));
        $this->assertSame(1, $this->container->billing()->runAutoRenew()['skipped'], 'too soon for another try');
        Clock::freeze($this->at('2026-03-31 09:00:00'));
        $this->assertSame(1, $this->container->billing()->runAutoRenew()['failed'], 'the second try, 21 hours later');
        Clock::freeze($this->at('2026-04-01 06:00:00'));
        $r = $this->container->billing()->runAutoRenew();
        $this->assertSame([1, 0, 0], [$r['skipped'], $r['charged'], $r['failed']], 'never a third try for this end date');
        $this->assertCount(2, $this->gw->charges);
        $this->assertSame('2026-03-31 10:00', $this->expiry($o), 'nothing was extended');
    }

    public function testAnOutcomeThatCannotBeKnownIsNeverRetried(): void
    {
        $o = $this->subscribed($this->good());
        $this->gw->chargeResult = 'unknown';
        Clock::freeze($this->at('2026-03-30 12:00:00'));
        $this->assertSame(1, $this->container->billing()->runAutoRenew()['needs_review']);
        $this->assertSame('needs_review', $this->renewalRow($o)['last_result']);
        Clock::freeze($this->at('2026-03-31 20:00:00'));
        $this->container->billing()->runAutoRenew();
        $this->assertCount(1, $this->gw->charges, 'a retry could charge twice, so there is none');
    }

    public function testASecondRunRightAfterTheFirstCannotChargeTwice(): void
    {
        $this->subscribed($this->good());
        $this->gw->chargeResult = 'pending';
        Clock::freeze($this->at('2026-03-30 12:00:00'));
        $this->container->billing()->runAutoRenew();
        $this->container->billing()->runAutoRenew();
        $this->assertCount(1, $this->gw->charges);
    }

    public function testAPlanThatWasChangedSinceIsNotChargedForTheOldOne(): void
    {
        $o = $this->subscribed($this->good());
        $this->setPlan($o['business_id'], 'plus', '2026-03-31 10:00:00');
        Clock::freeze($this->at('2026-03-30 12:00:00'));
        $this->assertSame(0, $this->container->billing()->runAutoRenew()['checked']);
        $this->assertCount(0, $this->gw->charges);
    }

    public function testDeletingTheAccountRemovesTheSavedCard(): void
    {
        $o = $this->subscribed($this->good());
        $this->call('POST', '/me/deletion', ['password' => self::PW, 'confirm' => 'DELETE'], $o['token']);
        $this->pdo->exec("UPDATE users SET deletion_scheduled_at = '2000-01-01' WHERE id='{$o['user_id']}'");
        $this->assertSame(1, $this->container->account()->purgeDue()['accounts']);
        $this->assertSame(0, (int) $this->pdo->query('SELECT COUNT(*) FROM auto_renewals')->fetchColumn());
    }
}
