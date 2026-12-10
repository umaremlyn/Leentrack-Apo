<?php
declare(strict_types=1);

namespace LeenTrack\Repositories;

use PDO;

final class BillingRepository
{
    private const COLS = 'id,business_id,user_id,provider,reference,plan,cycle,currency,amount_minor,auto_renew,status,provider_transaction_id,failure_reason,period_start,period_end,paid_at,settled_via,created_at';

    public function __construct(private readonly PDO $pdo)
    {
    }

    /** @param array<string,mixed> $p */
    public function insertPayment(array $p): void
    {
        $this->pdo->prepare('INSERT INTO payments (id,business_id,user_id,reference,plan,cycle,currency,amount_minor,auto_renew) VALUES (?,?,?,?,?,?,?,?,?)')
            ->execute([$p['id'], $p['business_id'], $p['user_id'], $p['reference'], $p['plan'], $p['cycle'], $p['currency'], $p['amount_minor'], (int) ($p['auto_renew'] ?? 0)]);
    }

    /** @return array<string,mixed>|null */
    public function payment(string $id): ?array
    {
        $st = $this->pdo->prepare('SELECT ' . self::COLS . ' FROM payments WHERE id = ?');
        $st->execute([$id]);
        return $st->fetch() ?: null;
    }

    /** @return array<string,mixed>|null */
    public function byReference(string $reference): ?array
    {
        $st = $this->pdo->prepare('SELECT ' . self::COLS . " FROM payments WHERE provider = 'paystack' AND reference = ?");
        $st->execute([$reference]);
        return $st->fetch() ?: null;
    }

    /** @return array<string,mixed>|null */
    public function lockByReference(string $reference): ?array
    {
        $st = $this->pdo->prepare('SELECT ' . self::COLS . " FROM payments WHERE provider = 'paystack' AND reference = ? FOR UPDATE");
        $st->execute([$reference]);
        return $st->fetch() ?: null;
    }

    /** @param array<string,mixed> $f */
    public function updatePayment(string $id, array $f): void
    {
        $allowed = ['status', 'provider_transaction_id', 'failure_reason', 'period_start', 'period_end', 'paid_at', 'settled_via'];
        $sets = []; $vals = [];
        foreach ($f as $k => $v) { if (in_array($k, $allowed, true)) { $sets[] = "$k = ?"; $vals[] = $v; } }
        if (!$sets) { return; }
        $vals[] = $id;
        $this->pdo->prepare('UPDATE payments SET ' . implode(',', $sets) . ' WHERE id = ?')->execute($vals);
    }

    /** @return array{rows:list<array<string,mixed>>,total:int} */
    public function history(string $bid, int $limit, int $offset): array
    {
        $st = $this->pdo->prepare('SELECT COUNT(*) FROM payments WHERE business_id = ?');
        $st->execute([$bid]);
        $total = (int) $st->fetchColumn();
        $st = $this->pdo->prepare('SELECT ' . self::COLS . " FROM payments WHERE business_id = ? ORDER BY created_at DESC, id LIMIT $limit OFFSET $offset");
        $st->execute([$bid]);
        return ['rows' => $st->fetchAll(), 'total' => $total];
    }

    /** @return array<string,mixed>|null */
    public function lastPayment(string $bid): ?array
    {
        $st = $this->pdo->prepare('SELECT ' . self::COLS . " FROM payments WHERE business_id = ? AND status = 'success' ORDER BY paid_at DESC, id LIMIT 1");
        $st->execute([$bid]);
        return $st->fetch() ?: null;
    }

    public function pendingCountSince(string $bid, string $sinceSql): int
    {
        $st = $this->pdo->prepare("SELECT COUNT(*) FROM payments WHERE business_id = ? AND status = 'pending' AND created_at >= ?");
        $st->execute([$bid, $sinceSql]);
        return (int) $st->fetchColumn();
    }

    /** @return array<string,mixed>|null */
    public function lockBusiness(string $bid): ?array
    {
        $st = $this->pdo->prepare('SELECT id,name,owner_user_id,plan,plan_status,plan_expiry,currency FROM businesses WHERE id = ? AND deleted_at IS NULL FOR UPDATE');
        $st->execute([$bid]);
        return $st->fetch() ?: null;
    }

    public function activatePlan(string $bid, string $plan, string $expirySql, ?string $customerCode): void
    {
        $this->pdo->prepare("UPDATE businesses SET plan = ?, plan_status = 'active', plan_expiry = ?, paystack_customer_id = COALESCE(?, paystack_customer_id) WHERE id = ?")->execute([$plan, $expirySql, $customerCode, $bid]);
    }

    /** @return list<array{id:string,name:string,plan:string}> businesses past expiry (to be moved to free) */
    /** Paid plans whose end date PLUS grace period has passed (the live site's rule): only these may be moved to Free. */
    public function expired(string $nowSql): array
    {
        $g = \LeenTrack\Services\PlanCatalog::graceHoursSql();
        $st = $this->pdo->prepare("SELECT id,name,plan,plan_expiry FROM businesses WHERE deleted_at IS NULL AND plan <> 'free' AND plan_expiry IS NOT NULL AND DATE_ADD(plan_expiry, INTERVAL $g HOUR) < ? ORDER BY plan_expiry LIMIT 1000");
        $st->execute([$nowSql]);
        return $st->fetchAll();
    }

    public function recordSwitchToFree(string $bid, string $plan, ?string $expiry): void
    {
        $this->pdo->prepare('INSERT INTO plan_expiry_events (business_id, previous_plan, previous_expiry, switched_at) VALUES (?,?,?,?)')->execute([$bid, $plan, $expiry, \LeenTrack\Core\Clock::sql()]);
    }

    public function markExpired(string $bid, string $nowSql): bool
    {
        $g = \LeenTrack\Services\PlanCatalog::graceHoursSql();
        $st = $this->pdo->prepare("UPDATE businesses SET plan = 'free', plan_status = 'expired' WHERE id = ? AND plan <> 'free' AND plan_expiry IS NOT NULL AND DATE_ADD(plan_expiry, INTERVAL $g HOUR) < ?");
        $st->execute([$bid, $nowSql]);
        return $st->rowCount() === 1;
    }

    /** @return bool true when this delivery has NOT been seen before */
    public function recordEvent(string $hash, string $type, ?string $reference, string $outcome): bool
    {
        $st = $this->pdo->prepare("INSERT IGNORE INTO webhook_events (provider, payload_hash, event_type, reference, outcome) VALUES ('paystack',?,?,?,?)");
        $st->execute([$hash, substr($type, 0, 60), $reference, $outcome]);
        return $st->rowCount() === 1;
    }

    public function setEventOutcome(string $hash, string $outcome): void
    {
        $this->pdo->prepare("UPDATE webhook_events SET outcome = ? WHERE provider = 'paystack' AND payload_hash = ?")->execute([$outcome, $hash]);
    }

    public function userEmail(string $userId): ?string
    {
        $st = $this->pdo->prepare('SELECT email FROM users WHERE id = ? AND deleted_at IS NULL');
        $st->execute([$userId]);
        return $st->fetchColumn() ?: null;
    }

    public function deleteOldRetained(string $olderThanSql): int
    {
        $st = $this->pdo->prepare('DELETE FROM payments WHERE business_id IS NULL AND created_at < ?');
        $st->execute([$olderThanSql]);
        return $st->rowCount();
    }
    // ---- automatic renewal (opt-in saved card) ------------------------------------------------------------------------
    /** @return array<string,mixed>|null */
    public function renewal(string $bid): ?array
    {
        $st = $this->pdo->prepare('SELECT * FROM auto_renewals WHERE business_id = ?');
        $st->execute([$bid]);
        return $st->fetch() ?: null;
    }

    public function saveRenewal(string $bid, string $userId, string $email, string $sealedToken, ?string $brand, ?string $last4, string $plan, string $cycle, string $currency): void
    {
        $this->pdo->prepare("INSERT INTO auto_renewals (business_id,user_id,email,authorization_enc,card_brand,card_last4,plan,cycle,currency,status) VALUES (?,?,?,?,?,?,?,?,?,'active')
            ON DUPLICATE KEY UPDATE user_id=VALUES(user_id), email=VALUES(email), authorization_enc=VALUES(authorization_enc), card_brand=VALUES(card_brand), card_last4=VALUES(card_last4),
              plan=VALUES(plan), cycle=VALUES(cycle), currency=VALUES(currency), status='active', for_expiry=NULL, attempts=0, last_attempt_at=NULL, last_result=NULL, last_error=NULL")
            ->execute([$bid, $userId, $email, $sealedToken, $brand, $last4, $plan, $cycle, $currency]);
    }

    /** Turning it off deletes the stored card token, not just a flag. */
    public function deleteRenewal(string $bid): bool
    {
        $st = $this->pdo->prepare('DELETE FROM auto_renewals WHERE business_id = ?');
        $st->execute([$bid]);
        return $st->rowCount() > 0;
    }

    /** @return list<array<string,mixed>> saved cards of businesses on that plan whose end date is within a day (or past it, inside grace) */
    public function renewalCandidates(string $nowSql): array
    {
        $g = \LeenTrack\Services\PlanCatalog::graceHoursSql('b.plan');
        $st = $this->pdo->prepare("SELECT r.*, b.name AS business_name, b.plan AS current_plan, b.plan_status, DATE_FORMAT(b.plan_expiry, '%Y-%m-%d %H:%i:%s.%f') AS plan_expiry, u.email AS owner_email
            FROM auto_renewals r JOIN businesses b ON b.id = r.business_id AND b.deleted_at IS NULL
            JOIN users u ON u.id = b.owner_user_id AND u.status = 'active'
            WHERE r.status = 'active' AND b.plan = r.plan AND b.plan_status = 'active' AND b.plan_expiry IS NOT NULL
              AND b.plan_expiry <= DATE_ADD(?, INTERVAL 1 DAY) AND DATE_ADD(b.plan_expiry, INTERVAL $g HOUR) > ? ORDER BY r.business_id");
        $st->execute([$nowSql, $nowSql]);
        return $st->fetchAll();
    }

    public function setRenewalAttempt(string $bid, string $forExpiry, int $attempts, string $nowSql, string $result, ?string $error): void
    {
        $this->pdo->prepare('UPDATE auto_renewals SET for_expiry = ?, attempts = ?, last_attempt_at = ?, last_result = ?, last_error = ? WHERE business_id = ?')->execute([$forExpiry, $attempts, $nowSql, $result, $error, $bid]);
    }

    public function setRenewalResult(string $bid, string $result, ?string $error): void
    {
        $this->pdo->prepare('UPDATE auto_renewals SET last_result = ?, last_error = ? WHERE business_id = ?')->execute([$result, $error, $bid]);
    }
}
