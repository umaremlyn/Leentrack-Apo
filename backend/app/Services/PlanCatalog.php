<?php
declare(strict_types=1);

namespace LeenTrack\Services;

/**
 * Plans, limits, premium features and grace periods: a faithful port of the LIVE site's lib/plan-limits.ts (Free, Growth, Plus, Business).
 * tests/Golden/plans.json is extracted from that source text by tools/golden/gen_plans.mjs, and PlanCatalogTest compares every value, so a
 * change on the live site shows up as a failing test here instead of a silent difference. Enforced server-side.
 */
final class PlanCatalog
{
    public const INF = PHP_INT_MAX;

    public const LIMITS = [
        'products'   => ['free' => 50,  'growth' => 300,  'plus' => 1500,  'business' => self::INF],
        'categories' => ['free' => 5,   'growth' => 30,   'plus' => 100,   'business' => self::INF],
        'outlets'    => ['free' => 1,   'growth' => 1,    'plus' => 3,     'business' => self::INF],
        'customers'  => ['free' => 100, 'growth' => 1000, 'plus' => 5000,  'business' => self::INF],
        'sales'      => ['free' => 200, 'growth' => 5000, 'plus' => 25000, 'business' => self::INF],
        'staff'      => ['free' => 1,   'growth' => 2,    'plus' => 5,     'business' => self::INF],
    ];

    public const PREMIUM = [
        'exportReports'     => ['growth', 'plus', 'business'],
        'advancedAnalytics' => ['business'],
        'staffManagement'   => ['growth', 'plus', 'business'],
        'locations'         => ['plus', 'business'],          // more than one outlet starts at Plus
    ];

    /** After a paid plan's end date everything keeps working for this long, so a late renewal (a transfer, a weekend) does not stop the shop. */
    public const GRACE_HOURS = ['free' => 0, 'growth' => 24, 'plus' => 48, 'business' => 48];

    /** Lowest to highest. A customer may renew or move up, never down while a higher plan is still running. */
    public const RANK = ['free' => 0, 'growth' => 1, 'plus' => 2, 'business' => 3];

    public static function normalize(?string $plan): string
    {
        $p = strtolower(trim($plan ?? 'free'));
        return match ($p) {
            'starter' => 'growth',
            'pro', 'gold' => 'business',
            'growth', 'plus', 'business', 'free' => $p,
            default => 'free',   // includes expired|cancelled|suspended leaking in, and unknown values
        };
    }

    public static function isPremium(?string $plan, string $feature): bool
    {
        return in_array(self::normalize($plan), self::PREMIUM[$feature] ?? [], true);
    }

    public static function limit(?string $plan, string $resource): int
    {
        $l = self::LIMITS[$resource];
        return $l[self::normalize($plan)] ?? $l['free'];
    }

    public static function graceHours(?string $plan): int
    {
        return self::GRACE_HOURS[self::normalize($plan)] ?? 0;
    }

    /** The moment a paid plan really stops working: its end date plus the plan's grace period. Null for a plan with no end date. */
    public static function stopsAt(?string $plan, ?string $planExpiry): ?\DateTimeImmutable
    {
        if ($planExpiry === null) { return null; }
        return (new \DateTimeImmutable($planExpiry, new \DateTimeZone('UTC')))->modify('+' . self::graceHours($plan) . ' hours');
    }

    /** SQL fragment: the grace period in hours for the plan in column [$col], from the same table (so SQL and PHP can never disagree). */
    public static function graceHoursSql(string $col = 'plan'): string
    {
        $when = '';
        foreach (self::GRACE_HOURS as $plan => $h) { if ($plan !== 'free') { $when .= " WHEN '$plan' THEN $h"; } }
        return "(CASE $col$when ELSE 0 END)";
    }

    /**
     * The plan that actually applies right now. A suspended or expired business is Free. A paid plan keeps working until its end date PLUS its
     * grace period (the live site's rule); after that it is Free even before the scheduled job downgrades it, so access cannot outlive payment.
     * @param array{plan:string,plan_status:string,plan_expiry:?string} $b
     */
    public static function effective(array $b, ?\DateTimeImmutable $now = null): string
    {
        $now ??= \LeenTrack\Core\Clock::now();
        $plan = self::normalize($b['plan']);
        if ($plan === 'free') { return 'free'; }
        if ($b['plan_status'] === 'suspended' || $b['plan_status'] === 'expired') { return 'free'; }
        $stops = self::stopsAt($plan, $b['plan_expiry']);
        if ($stops !== null && $stops <= $now) { return 'free'; }
        return $plan;
    }

    /** True while a paid plan is past its end date but still inside its grace period. @param array{plan:string,plan_status:string,plan_expiry:?string} $b */
    public static function inGrace(array $b, ?\DateTimeImmutable $now = null): bool
    {
        $now ??= \LeenTrack\Core\Clock::now();
        if (self::effective($b, $now) === 'free' || $b['plan_expiry'] === null) { return false; }
        return new \DateTimeImmutable($b['plan_expiry'], new \DateTimeZone('UTC')) <= $now;
    }
}
