<?php
declare(strict_types=1);

namespace LeenTrack\Tests\Integration;

use LeenTrack\Mail\FileMailer;
use LeenTrack\Mail\Mailer;
use LeenTrack\Services\PlanReminderService;

/** Plan-ending reminders: right stage, right time of day, once per end date, retried when sending fails, never to the wrong person. */
final class PlanReminderTest extends ApiTestCase
{
    private function at(string $utc): \DateTimeImmutable
    {
        return new \DateTimeImmutable($utc, new \DateTimeZone('UTC'));
    }

    private function svc(?Mailer $m = null): PlanReminderService
    {
        return new PlanReminderService($this->pdo, $m ?? new FileMailer(), 'https://app.example.test');
    }

    /** @return array{business_id:string,token:string} */
    private function paid(string $email, string $plan, string $expiry): array
    {
        $o = $this->signup($email, 'Shop ' . $email);
        $this->setPlan($o['business_id'], $plan, $expiry);
        FileMailer::$outbox = [];   // the sign-up mail is not what is being tested
        return $o;
    }

    public function testEachStageIsChosenFromTheEndDate(): void
    {
        $end = '2027-03-10 12:00:00';
        $cases = ['2027-02-01 10:00:00' => null, '2027-03-03 12:00:00' => 'd7', '2027-03-08 12:00:00' => 'd3', '2027-03-09 12:00:00' => 'd1',
            '2027-03-10 12:00:00' => 'ended', '2027-03-11 11:59:00' => 'ended', '2027-03-11 12:00:00' => 'free'];   // growth grace = 24 h
        foreach ($cases as $now => $stage) {
            $this->assertSame($stage, PlanReminderService::stageFor('growth', $end, $this->at($now)), $now);
        }
        $this->assertSame('ended', PlanReminderService::stageFor('plus', $end, $this->at('2027-03-12 11:59:00')), 'plus has 48 h of grace');
        $this->assertSame('free', PlanReminderService::stageFor('plus', $end, $this->at('2027-03-12 12:00:00')));
    }

    public function testMailGoesOnlyBetweenSevenAndTwentyInLagos(): void
    {
        $this->assertFalse(PlanReminderService::inSendWindow($this->at('2027-03-01 05:59:00')));   // 06:59 Lagos
        $this->assertTrue(PlanReminderService::inSendWindow($this->at('2027-03-01 06:00:00')));    // 07:00 Lagos
        $this->assertTrue(PlanReminderService::inSendWindow($this->at('2027-03-01 18:59:00')));    // 19:59 Lagos
        $this->assertFalse(PlanReminderService::inSendWindow($this->at('2027-03-01 19:00:00')));   // 20:00 Lagos
        $this->paid('quiet@example.com', 'growth', '2027-03-02 12:00:00');
        $r = $this->svc()->runDue($this->at('2027-03-01 22:00:00'));
        $this->assertSame([true, 0, 0], [$r['outside_window'], $r['sent'], $r['checked']]);
        $this->assertSame([], FileMailer::$outbox);
    }

    public function testOneMailPerStagePerEndDateAndTheOwnerIsTheRecipient(): void
    {
        $o = $this->paid('owner@example.com', 'growth', '2027-03-10 12:00:00');
        $now = $this->at('2027-03-04 09:00:00');            // 6 days left: stage d7
        $this->assertSame(1, $this->svc()->runDue($now)['sent']);
        $this->assertSame(0, $this->svc()->runDue($now->modify('+1 hour'))['sent'], 'not twice');
        $this->assertSame(1, count(FileMailer::$outbox));
        $m = FileMailer::last('owner@example.com');
        $this->assertNotNull($m);
        $this->assertStringContainsString('7 days', $m['subject']);
        $this->assertStringContainsString('https://app.example.test/billing', $m['body'] ?? $m['text'] ?? '');
        $this->assertSame(1, $this->svc()->runDue($this->at('2027-03-08 09:00:00'))['sent'], 'the next stage is a new mail');
        // paying again moves the end date, which starts a new set
        $this->setPlan($o['business_id'], 'growth', '2027-04-10 12:00:00');
        $this->assertSame(0, $this->svc()->runDue($this->at('2027-03-08 09:00:00'))['sent'], 'a month away: nothing due');
        $this->assertSame(1, $this->svc()->runDue($this->at('2027-04-04 09:00:00'))['sent'], 'a fresh d7 for the new end date');
    }

    public function testFreeAndSuspendedAndDeletedBusinessesGetNothing(): void
    {
        $this->signup('free@example.com', 'Free Shop');
        $s = $this->paid('susp@example.com', 'growth', '2027-03-10 12:00:00');
        $this->pdo->prepare("UPDATE businesses SET plan_status = 'suspended' WHERE id = ?")->execute([$s['business_id']]);
        $d = $this->paid('gone@example.com', 'growth', '2027-03-10 12:00:00');
        $this->pdo->prepare('UPDATE businesses SET deleted_at = NOW() WHERE id = ?')->execute([$d['business_id']]);
        $this->assertSame(0, $this->svc()->runDue($this->at('2027-03-09 09:00:00'))['sent']);
    }

    public function testAFailedSendIsRetriedAfterThirtyThenSixtyMinutesAndThenGivenUp(): void
    {
        $this->paid('retry@example.com', 'growth', '2027-03-10 12:00:00');
        $failing = new class implements Mailer { public int $tries = 0; public function send(string $to, string $subject, string $text): void { $this->tries++; throw new \RuntimeException('smtp down'); } };
        $t = $this->at('2027-03-04 09:00:00');
        $this->assertSame(1, $this->svc($failing)->runDue($t)['failed']);
        $this->assertSame(0, $this->svc($failing)->runDue($t->modify('+29 minutes'))['failed'] + $failing->tries - 1, 'too early: not tried again');
        $this->assertSame(1, $this->svc($failing)->runDue($t->modify('+30 minutes'))['failed']);
        $this->assertSame(1, $this->svc($failing)->runDue($t->modify('+91 minutes'))['failed'], 'after a further 60 minutes');
        $before = $failing->tries;
        $this->assertSame(0, $this->svc($failing)->runDue($t->modify('+10 hours'))['failed'] + $failing->tries - $before, 'three tries is the limit for this end date');
        $this->assertSame(3, $failing->tries);
    }

    public function testAFailedStageCanStillSucceedOnARetry(): void
    {
        $this->paid('late@example.com', 'growth', '2027-03-10 12:00:00');
        $flaky = new class implements Mailer { public bool $down = true; public int $sent = 0; public function send(string $to, string $subject, string $text): void { if ($this->down) { throw new \RuntimeException('x'); } $this->sent++; } };
        $t = $this->at('2027-03-04 09:00:00');
        $this->svc($flaky)->runDue($t);
        $flaky->down = false;
        $this->assertSame(1, $this->svc($flaky)->runDue($t->modify('+31 minutes'))['sent']);
        $this->assertSame('sent', $this->pdo->query("SELECT status FROM plan_reminder_log WHERE stage = 'd7'")->fetchColumn());
    }

    public function testTheEndedMailAndTheNowOnFreeNoticeAfterTheExpiryJob(): void
    {
        $o = $this->paid('ended@example.com', 'growth', '2027-03-10 12:00:00');
        $r = $this->svc()->runDue($this->at('2027-03-10 13:00:00'));
        $this->assertSame(1, $r['sent']);
        $this->assertStringContainsString('24 hours', FileMailer::last('ended@example.com')['subject']);
        // past the grace period the job switches the business to Free and records it; the next run sends the one notice
        \LeenTrack\Core\Clock::freeze($this->at('2027-03-11 13:00:00'));
        $this->assertSame(1, $this->container->billing()->expirePlans()['expired'] ?? 1);
        $this->assertSame('free', $this->pdo->query("SELECT plan FROM businesses WHERE id = '{$o['business_id']}'")->fetchColumn());
        $this->assertSame(1, (int) $this->pdo->query("SELECT COUNT(*) FROM plan_expiry_events WHERE business_id = '{$o['business_id']}'")->fetchColumn());
        $r = $this->svc()->runDue($this->at('2027-03-11 14:00:00'));
        $this->assertSame(1, $r['sent']);
        $this->assertStringContainsString('Free plan', FileMailer::last('ended@example.com')['subject']);
        $this->assertSame(0, $this->svc()->runDue($this->at('2027-03-11 15:00:00'))['sent'], 'told once');
        $this->assertSame(0, $this->svc()->runDue($this->at('2027-03-20 15:00:00'))['sent'], 'and not after the notice window');
    }
}
