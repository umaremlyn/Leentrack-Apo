<?php
declare(strict_types=1);

namespace LeenTrack\Services;

use LeenTrack\Core\Clock;
use LeenTrack\Mail\Mailer;
use PDO;

/**
 * Plan-ending reminder e-mails: a port of the live site's reminder job (its migration 020 + send-plan-reminders function).
 * One e-mail per business, per end date, per stage: 7 days before, 3 days before, 1 day before, "ended - you are in the grace period",
 * and "you are now on Free" once the grace period is over. The unique key (business, end date, stage) is what makes "never twice" true;
 * paying again changes the end date and so starts a fresh set. Mail goes only between 07:00 and 20:00 Lagos time (UTC+1), a failed send
 * is retried after 30 then 60 minutes, and after 3 tries the stage is given up for that end date. Owner's e-mail only; no card or price data.
 */
final class PlanReminderService
{
    public const STAGES = ['d7', 'd3', 'd1', 'ended', 'free'];
    private const MAX_TRIES = 3;
    private const RETRY_MINUTES = [30, 60];
    private const SEND_FROM_UTC_HOUR = 6;    // 07:00 Lagos
    private const SEND_UNTIL_UTC_HOUR = 19;  // 20:00 Lagos (exclusive)
    private const FREE_NOTICE_DAYS = 5;

    public function __construct(private readonly PDO $pdo, private readonly Mailer $mailer, private readonly string $webUrl)
    {
    }

    /** True inside the allowed sending window. */
    public static function inSendWindow(\DateTimeImmutable $now): bool
    {
        $h = (int) $now->setTimezone(new \DateTimeZone('UTC'))->format('G');
        return $h >= self::SEND_FROM_UTC_HOUR && $h < self::SEND_UNTIL_UTC_HOUR;
    }

    /** The stage a still-paid plan is in, or null when no reminder is due yet. */
    public static function stageFor(string $plan, string $expiry, \DateTimeImmutable $now): ?string
    {
        $end = new \DateTimeImmutable($expiry, new \DateTimeZone('UTC'));
        $stops = PlanCatalog::stopsAt($plan, $expiry);
        if ($stops !== null && $now >= $stops) { return 'free'; }
        if ($now >= $end) { return 'ended'; }
        if ($now >= $end->modify('-1 day')) { return 'd1'; }
        if ($now >= $end->modify('-3 days')) { return 'd3'; }
        if ($now >= $end->modify('-7 days')) { return 'd7'; }
        return null;
    }

    /** @return array{checked:int,sent:int,skipped:int,failed:int,outside_window:bool} */
    public function runDue(?\DateTimeImmutable $now = null): array
    {
        $now ??= Clock::now();
        $out = ['checked' => 0, 'sent' => 0, 'skipped' => 0, 'failed' => 0, 'outside_window' => false];
        if (!self::inSendWindow($now)) { $out['outside_window'] = true; return $out; }

        foreach ($this->candidates($now) as $c) {
            $out['checked']++;
            $log = $this->logRow($c['business_id'], $c['plan_expiry'], $c['stage']);
            if ($log !== null && ($log['status'] === 'sent' || (int) $log['attempts'] >= self::MAX_TRIES
                || ($log['next_attempt_at'] !== null && strtotime($log['next_attempt_at'] . ' UTC') > $now->getTimestamp()))) { $out['skipped']++; continue; }
            [$subject, $body] = $this->message($c);
            try {
                $this->mailer->send($c['email'], $subject, $body);
                $this->record($c, 'sent', $log, null, $now);
                $out['sent']++;
            } catch (\Throwable $e) {
                $this->record($c, 'failed', $log, mb_substr($e->getMessage(), 0, 300), $now);
                $out['failed']++;
            }
        }
        return $out;
    }

    /**
     * Everything that should get a mail right now (the caller filters out what was already sent).
     * @return list<array{business_id:string,business_name:string,email:string,plan:string,plan_expiry:string,stage:string}>
     */
    private function candidates(\DateTimeImmutable $now): array
    {
        $rows = [];
        // still on a paid plan: d7 / d3 / d1 / ended; the plan record is trusted only for what it says, never for who to mail
        $st = $this->pdo->query("SELECT b.id AS business_id, b.name AS business_name, b.plan, DATE_FORMAT(b.plan_expiry, '%Y-%m-%d %H:%i:%s.%f') AS plan_expiry, u.email
            FROM businesses b JOIN users u ON u.id = b.owner_user_id AND u.status = 'active'
            WHERE b.deleted_at IS NULL AND b.plan <> 'free' AND b.plan_status = 'active' AND b.plan_expiry IS NOT NULL ORDER BY b.id");
        foreach ($st->fetchAll() as $r) {
            $stage = self::stageFor((string) $r['plan'], (string) $r['plan_expiry'], $now);
            if ($stage === null || $stage === 'free') { continue; }   // 'free' for a not-yet-switched business: the expire job will switch it, and the next run sends the notice
            $rows[] = ['business_id' => (string) $r['business_id'], 'business_name' => (string) $r['business_name'], 'email' => (string) $r['email'], 'plan' => (string) $r['plan'],
                'plan_expiry' => (string) $r['plan_expiry'], 'stage' => $stage];
        }
        // recently switched to Free by the expiry job: one "you are now on Free" notice per end date
        $since = $now->modify('-' . self::FREE_NOTICE_DAYS . ' days')->format('Y-m-d H:i:s');
        $st = $this->pdo->prepare("SELECT b.id AS business_id, b.name AS business_name, e.previous_plan AS plan, DATE_FORMAT(e.previous_expiry, '%Y-%m-%d %H:%i:%s.%f') AS plan_expiry, u.email
            FROM plan_expiry_events e JOIN businesses b ON b.id = e.business_id AND b.deleted_at IS NULL AND b.plan = 'free'
            JOIN users u ON u.id = b.owner_user_id AND u.status = 'active'
            WHERE e.switched_at >= ? AND e.previous_expiry IS NOT NULL ORDER BY e.id");
        $st->execute([$since]);
        foreach ($st->fetchAll() as $r) {
            $rows[] = ['business_id' => (string) $r['business_id'], 'business_name' => (string) $r['business_name'], 'email' => (string) $r['email'], 'plan' => (string) $r['plan'],
                'plan_expiry' => (string) $r['plan_expiry'], 'stage' => 'free'];
        }
        return $rows;
    }

    /** @return array<string,mixed>|null */
    private function logRow(string $bid, string $expiry, string $stage): ?array
    {
        $st = $this->pdo->prepare('SELECT status, attempts, next_attempt_at FROM plan_reminder_log WHERE business_id = ? AND plan_expiry = ? AND stage = ?');
        $st->execute([$bid, $expiry, $stage]);
        return $st->fetch() ?: null;
    }

    /** @param array<string,string> $c @param array<string,mixed>|null $log */
    private function record(array $c, string $status, ?array $log, ?string $error, \DateTimeImmutable $now): void
    {
        $attempts = $log === null ? 1 : (int) $log['attempts'] + 1;
        $next = null;
        if ($status === 'failed' && $attempts < self::MAX_TRIES) { $next = $now->modify('+' . self::RETRY_MINUTES[$attempts - 1] . ' minutes')->format('Y-m-d H:i:s.v'); }
        $this->pdo->prepare('INSERT INTO plan_reminder_log (business_id, plan_expiry, stage, status, attempts, last_error, next_attempt_at) VALUES (?,?,?,?,?,?,?)
            ON DUPLICATE KEY UPDATE status = VALUES(status), attempts = VALUES(attempts), last_error = VALUES(last_error), next_attempt_at = VALUES(next_attempt_at)')
            ->execute([$c['business_id'], $c['plan_expiry'], $c['stage'], $status, $attempts, $error, $next]);
    }

    /** @param array<string,string> $c @return array{0:string,1:string} */
    private function message(array $c): array
    {
        $plan = ucfirst($c['plan']);
        $name = $c['business_name'];
        $day = (new \DateTimeImmutable($c['plan_expiry'], new \DateTimeZone('UTC')))->setTimezone(new \DateTimeZone('Africa/Lagos'))->format('j F Y');
        $grace = PlanCatalog::graceHours($c['plan']);
        $link = rtrim($this->webUrl, '/') . '/billing';
        $tail = "\n\nRenew here: $link\n\nYou are receiving this because you own $name on LeenTrack.";
        return match ($c['stage']) {
            'd7' => ["Your $plan plan ends in 7 days", "Hello,\n\nYour $plan plan for $name ends on $day. Renew before then so nothing changes for you or your staff.$tail"],
            'd3' => ["Your $plan plan ends in 3 days", "Hello,\n\nYour $plan plan for $name ends on $day, in about 3 days. Renew now to keep your higher limits and features.$tail"],
            'd1' => ["Your $plan plan ends tomorrow", "Hello,\n\nYour $plan plan for $name ends on $day, which is tomorrow. Renew today so there is no interruption.$tail"],
            'ended' => ["Your $plan plan has ended: $grace hours left to renew", "Hello,\n\nYour $plan plan for $name ended on $day. Everything keeps working for another $grace hours so a late renewal does not stop your shop. After that the business moves to the Free plan (your records are kept).$tail"],
            default => ["$name is now on the Free plan", "Hello,\n\nThe $plan plan for $name ended on $day and the grace period is over, so the business is now on the Free plan. Your records are all still there; some limits and features are reduced. Renew any time to get them back.$tail"],
        };
    }
}
