<?php
declare(strict_types=1);

namespace LeenTrack\Tests\Unit;

use LeenTrack\Services\Permissions;
use LeenTrack\Services\PlanCatalog;
use PHPUnit\Framework\TestCase;

/** G-PLAN-1: every assertion of the original lib/plan-limits.test.ts, plus the rest of plan-limits.ts. */
final class PlanCatalogTest extends TestCase
{
    /** @return array<string,mixed> */
    private function golden(): array
    {
        return json_decode((string) file_get_contents(__DIR__ . '/../Golden/plans.json'), true);
    }

    public function testEveryLimitPremiumFeatureAndGraceHourMatchesTheLiveSite(): void
    {
        $g = $this->golden();
        foreach ($g['limits'] as $res => $byPlan) {
            foreach ($byPlan as $plan => $v) {
                $this->assertSame($v === 'inf' ? PlanCatalog::INF : $v, PlanCatalog::limit($plan, $res), "$res / $plan");
            }
            $this->assertEqualsCanonicalizing(array_keys($byPlan), array_keys(PlanCatalog::LIMITS[$res]), "$res has the same plans");
        }
        $this->assertEqualsCanonicalizing(array_keys($g['limits']), array_keys(PlanCatalog::LIMITS), 'the same resources are limited');
        foreach ($g['premium'] as $feature => $plans) {
            foreach (['free', 'growth', 'plus', 'business'] as $plan) {
                $this->assertSame(in_array($plan, $plans, true), PlanCatalog::isPremium($plan, $feature), "$feature / $plan");
            }
        }
        $this->assertEqualsCanonicalizing(array_keys($g['premium']), array_keys(PlanCatalog::PREMIUM));
        $this->assertSame($g['grace_hours'], PlanCatalog::GRACE_HOURS);
    }

    public function testNormalizeLegacyNamesAndPlus(): void
    {
        $this->assertSame('growth', PlanCatalog::normalize('starter'));
        $this->assertSame('business', PlanCatalog::normalize('pro'));
        $this->assertSame('business', PlanCatalog::normalize('gold'));
        $this->assertSame('business', PlanCatalog::normalize('business'));
        $this->assertSame('growth', PlanCatalog::normalize('growth'));
        $this->assertSame('plus', PlanCatalog::normalize('plus'));
        $this->assertSame('plus', PlanCatalog::normalize(' Plus '), 'plus is its own plan, not Free and not Growth');
        foreach ([null, '', 'expired', 'cancelled', 'suspended', 'enterprise'] as $x) {
            $this->assertSame('free', PlanCatalog::normalize($x), (string) $x);
        }
        $this->assertSame('business', PlanCatalog::normalize(' PRO '));
    }

    public function testTheLiveSitesOwnAssertionsAboutLocationsAndOutlets(): void
    {
        foreach (['pro', 'gold', 'business', 'plus'] as $p) { $this->assertTrue(PlanCatalog::isPremium($p, 'locations'), $p); }
        foreach (['growth', 'starter', 'free', null] as $p) { $this->assertFalse(PlanCatalog::isPremium($p, 'locations'), (string) $p); }
        $this->assertSame(1, PlanCatalog::limit('free', 'outlets'));
        $this->assertSame(1, PlanCatalog::limit('starter', 'outlets'));
        $this->assertSame(1, PlanCatalog::limit('growth', 'outlets'));
        $this->assertSame(3, PlanCatalog::limit('plus', 'outlets'));
        foreach (['pro', 'gold', 'business'] as $p) { $this->assertSame(PlanCatalog::INF, PlanCatalog::limit($p, 'outlets'), $p); }
        $this->assertFalse(3 >= PlanCatalog::limit('business', 'outlets'));
        foreach (array_keys(PlanCatalog::LIMITS) as $r) {
            $v = array_map(fn ($p) => PlanCatalog::limit($p, $r), ['free', 'growth', 'plus', 'business']);
            for ($i = 1; $i < 4; $i++) { $this->assertGreaterThanOrEqual($v[$i - 1], $v[$i], "a higher plan never has a lower limit: $r"); }
        }
    }

    public function testEffectivePlanKeepsWorkingThroughTheGracePeriodThenIsFree(): void
    {
        $at = fn (string $s) => new \DateTimeImmutable($s, new \DateTimeZone('UTC'));
        $b = fn (string $plan, string $status, ?string $exp) => ['plan' => $plan, 'plan_status' => $status, 'plan_expiry' => $exp];
        // Business/Plus: 48 h grace, Growth: 24 h
        $end = '2026-06-01 12:00:00';
        $this->assertSame('business', PlanCatalog::effective($b('business', 'active', $end), $at('2026-06-01 11:59:59')));
        $this->assertSame('business', PlanCatalog::effective($b('business', 'active', $end), $at('2026-06-03 11:59:59')), 'still inside the 48 h grace');
        $this->assertSame('free', PlanCatalog::effective($b('business', 'active', $end), $at('2026-06-03 12:00:00')), 'grace over');
        $this->assertSame('plus', PlanCatalog::effective($b('plus', 'active', $end), $at('2026-06-03 11:59:59')));
        $this->assertSame('free', PlanCatalog::effective($b('plus', 'active', $end), $at('2026-06-03 12:00:00')));
        $this->assertSame('growth', PlanCatalog::effective($b('growth', 'active', $end), $at('2026-06-02 11:59:59')), 'Growth gets 24 h');
        $this->assertSame('free', PlanCatalog::effective($b('growth', 'active', $end), $at('2026-06-02 12:00:00')));
        $this->assertSame('free', PlanCatalog::effective($b('growth', 'suspended', '2027-01-01 00:00:00'), $at('2026-06-01 12:00:00')), 'suspended is Free at once');
        $this->assertSame('free', PlanCatalog::effective($b('growth', 'expired', null), $at('2026-06-01 12:00:00')));
        $this->assertSame('growth', PlanCatalog::effective($b('starter', 'active', null), $at('2026-06-01 12:00:00')), 'no expiry = does not lapse');
        $this->assertSame('free', PlanCatalog::effective($b('free', 'active', null), $at('2026-06-01 12:00:00')));
        $this->assertTrue(PlanCatalog::inGrace($b('business', 'active', $end), $at('2026-06-02 00:00:00')));
        $this->assertFalse(PlanCatalog::inGrace($b('business', 'active', $end), $at('2026-06-01 11:00:00')), 'not ended yet');
        $this->assertFalse(PlanCatalog::inGrace($b('business', 'active', $end), $at('2026-06-04 00:00:00')), 'grace over');
        $this->assertSame('2026-06-03 12:00:00', PlanCatalog::stopsAt('business', $end)->format('Y-m-d H:i:s'));
    }

    public function testSqlAndPhpUseTheSameGraceHours(): void
    {
        $sql = PlanCatalog::graceHoursSql('p');
        foreach (PlanCatalog::GRACE_HOURS as $plan => $h) {
            if ($plan !== 'free') { $this->assertStringContainsString("WHEN '$plan' THEN $h", $sql); }
        }
    }

    public function testPermissionMatrixMirrorsSourceSidebarAndEditRules(): void
    {
        $this->assertTrue(Permissions::can('cashier', 'sales.create'));
        $this->assertFalse(Permissions::can('cashier', 'sales.edit'));
        $this->assertFalse(Permissions::can('cashier', 'expenses.manage'));
        $this->assertFalse(Permissions::can('cashier', 'credit.repay'));
        $this->assertTrue(Permissions::can('manager', 'sales.edit'));
        $this->assertTrue(Permissions::can('manager', 'dashboard.read'));
        $this->assertFalse(Permissions::can('manager', 'staff.manage'));
        $this->assertFalse(Permissions::can('manager', 'billing.manage'));
        $this->assertTrue(Permissions::can('owner', 'staff.manage'));
        $this->assertSame([], Permissions::for('admin'), 'unknown / platform roles carry no business permissions');
        $this->assertSame([], Permissions::for(''));
    }
}
