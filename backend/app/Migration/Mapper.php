<?php
declare(strict_types=1);

namespace LeenTrack\Migration;

/**
 * Pure source-row → target-row mapping. No database access. One method per source table; each returns the list of
 * [target table, row] writes it produces, or throws Reject. Money is copied verbatim (as a decimal string) and never
 * recomputed. Mapper never invents data: where a value is missing and there is no rule, it rejects or leaves NULL.
 */
final class Mapper
{
    private const PAYMENT = ['cash' => 'cash', 'card' => 'card', 'pos' => 'card', 'bank_transfer' => 'bank_transfer', 'transfer' => 'bank_transfer',
        'bank' => 'bank_transfer', 'mobile_money' => 'mobile_money', 'momo' => 'mobile_money', 'other' => 'other'];
    private const EXPENSE_PAYMENT = ['cash', 'bank_transfer', 'card', 'mobile_money', 'paystack', 'other'];

    public function __construct(private readonly Context $c)
    {
    }

    /** @param array<string,mixed> $r @return list<array{0:string,1:array<string,mixed>}> */
    public function map(string $table, array $r): array
    {
        if (isset($r['__invalid_json'])) {
            throw new Reject('invalid_json: ' . $r['__invalid_json']);
        }
        return match ($table) {
            'auth_users' => $this->authUser($r),
            'profiles' => $this->profile($r),
            'businesses' => $this->business($r),
            'staff' => $this->staff($r),
            'locations' => $this->location($r),
            'categories' => $this->simple($r, 'categories', ['name', 'description']),
            'customer_groups' => $this->customerGroup($r),
            'customers' => $this->customer($r),
            'suppliers' => $this->supplier($r),
            'expense_categories' => $this->simple($r, 'expense_categories', ['name', 'description']),
            'products' => $this->product($r),
            'sales' => $this->sale($r),
            'sale_items' => $this->saleItem($r),
            'debt_repayments' => $this->repayment($r),
            'expenses' => $this->expense($r),
            default => throw new Reject('unsupported_table'),
        };
    }

    // ---------------------------------------------------------------- identity

    private function authUser(array $r): array
    {
        $id = $this->id($r, 'id');
        $email = strtolower(trim((string) ($r['email'] ?? '')));
        if ($email === '' || !filter_var($email, FILTER_VALIDATE_EMAIL) || strlen($email) > 254) {
            throw new Reject('invalid_email');
        }
        if (isset($this->c->emails[$email])) {
            throw new Reject('duplicate_email (case-insensitive) of user ' . $this->c->emails[$email]);
        }
        $hash = (string) ($r['encrypted_password'] ?? '');
        $usable = (bool) preg_match('/^\$2[aby]\$\d{2}\$[.\/A-Za-z0-9]{53}$/', $hash);
        if ($hash !== '' && !$usable) {
            $this->c->warn('auth_users', $id, 'unusable_password_hash', 'user must use the reset flow');
        }
        $banned = self::ts($r['banned_until'] ?? null);
        $isBanned = $banned !== null && $banned > gmdate('Y-m-d H:i:s.000');
        $this->c->users[$id] = $email;
        $this->c->emails[$email] = $id;
        return [['users', [
            'id' => $id, 'email' => $email, 'password_hash' => null, 'legacy_bcrypt_hash' => $usable ? $hash : null,
            'email_verified_at' => self::ts($r['email_confirmed_at'] ?? null),
            'phone' => self::str($r['phone'] ?? null, 32), 'phone_verified_at' => self::ts($r['phone_confirmed_at'] ?? null),
            'status' => $isBanned ? 'disabled' : 'active', 'last_login_at' => self::ts($r['last_sign_in_at'] ?? null),
            'created_at' => self::ts($r['created_at'] ?? null) ?? self::now(), 'updated_at' => self::ts($r['updated_at'] ?? null) ?? self::now(),
        ]]];
    }

    private function profile(array $r): array
    {
        $id = $this->id($r, 'id');
        if (!isset($this->c->users[$id])) {
            throw new Reject('profile_without_user');
        }
        // profiles.role is deliberately NOT copied: it mixed platform and business roles and is never a privilege here.
        $cur = strtoupper((string) ($r['currency'] ?? ''));
        $cur = preg_match('/^[A-Z]{3}$/', $cur) === 1 ? $cur : null;
        $this->c->profiles[$id] = ['full_name' => self::str($r['full_name'] ?? null, 150), 'currency' => $cur,
            'business_type' => self::str($r['business_type'] ?? null, 60), 'address' => self::str($r['address'] ?? null, 300), 'avatar' => null];
        if (!empty($r['avatar_url'])) {
            $this->c->warn('profiles', $id, 'avatar_not_migrated', 'avatar files are a separate step (P5)');
        }
        return [['user_profiles', ['user_id' => $id, 'full_name' => $this->c->profiles[$id]['full_name'], 'address' => $this->c->profiles[$id]['address'],
            'currency' => $cur ?? 'NGN', 'avatar_path' => null, 'notification_prefs' => null,
            'created_at' => self::ts($r['created_at'] ?? null) ?? self::now(), 'updated_at' => self::ts($r['updated_at'] ?? null) ?? self::now()]]];
    }

    // ---------------------------------------------------------------- tenancy

    private function business(array $r): array
    {
        $id = $this->id($r, 'id');
        $owner = (string) ($r['owner_id'] ?? '') !== '' ? (string) $r['owner_id'] : (string) ($r['user_id'] ?? '');
        if ($owner === '' || !isset($this->c->users[$owner])) {
            throw new Reject('owner_not_imported');
        }
        $name = self::str($r['name'] ?? null, 150);
        if ($name === null) {
            throw new Reject('missing_name');
        }
        $plan = match (strtolower(trim((string) ($r['plan'] ?? 'free')))) {
            '', 'free' => 'free', 'starter', 'growth' => 'growth', 'plus' => 'plus', 'pro', 'gold', 'business' => 'business',
            default => throw new Reject('unknown_plan: ' . self::str($r['plan'] ?? null, 30)),
        };
        $status = strtolower(trim((string) ($r['plan_status'] ?? 'active')));
        if (!in_array($status, ['active', 'cancelled', 'suspended', 'expired'], true)) {
            throw new Reject('unknown_plan_status: ' . self::str($r['plan_status'] ?? null, 30));
        }
        $expiry = self::ts($r['plan_expiry'] ?? null);
        if ($plan !== 'free' && $expiry === null) {
            $this->c->warn('businesses', $id, 'paid_plan_without_expiry', 'imported as-is; owner must decide (G-73)');
        }
        $tax = self::dec($r['tax_rate'] ?? '0');
        if ((float) $tax < 0 || (float) $tax > 100) {
            throw new Reject('tax_rate_out_of_range');
        }
        $p = $this->c->profiles[$owner] ?? null;
        $cur = strtoupper((string) ($r['currency'] ?? ''));
        $cur = preg_match('/^[A-Z]{3}$/', $cur) === 1 ? $cur : ($p['currency'] ?? 'NGN');
        $this->c->businesses[$id] = ['owner' => $owner, 'currency' => $cur, 'tax_rate' => $tax];
        $created = self::ts($r['created_at'] ?? null) ?? self::now();
        $this->c->memberUsers["$id|$owner"] = true;
        $this->c->memberEmails["$id|" . $this->c->users[$owner]] = true;
        return [
            ['businesses', ['id' => $id, 'name' => $name, 'business_type' => $p['business_type'] ?? null, 'currency' => $cur, 'tax_rate' => $tax,
                'owner_user_id' => $owner, 'plan' => $plan, 'plan_status' => $status, 'plan_expiry' => $expiry,
                'paystack_customer_id' => self::str($r['paystack_customer_id'] ?? null, 80),
                'paystack_subscription_code' => self::str($r['paystack_subscription_code'] ?? null, 80),
                'created_at' => $created, 'updated_at' => self::ts($r['updated_at'] ?? null) ?? $created]],
            ['business_members', ['id' => self::derive("owner:$id"), 'business_id' => $id, 'user_id' => $owner, 'email' => $this->c->users[$owner],
                'name' => $p['full_name'] ?? null, 'role' => 'owner', 'status' => 'active', 'invited_by' => null, 'invite_token_hash' => null,
                'invite_expires_at' => null, 'joined_at' => $created, 'created_at' => $created, 'updated_at' => $created]],
        ];
    }

    private function staff(array $r): array
    {
        $id = $this->id($r, 'id');
        $biz = $this->business_id($r);
        $role = match (strtolower(trim((string) ($r['role'] ?? '')))) {
            'owner' => 'owner', 'manager', 'admin' => 'manager', 'cashier', 'staff' => 'cashier',
            default => throw new Reject('unknown_staff_role: ' . self::str($r['role'] ?? null, 30)),
        };
        if ($role === 'owner') {
            $this->c->skip('staff', 'owner_row_covered_by_business_owner');
            return [];
        }
        $status = match (strtolower(trim((string) ($r['status'] ?? 'active')))) {
            'invited', 'pending' => 'invited', 'active' => 'active', 'inactive', 'disabled' => 'inactive',
            default => throw new Reject('unknown_staff_status: ' . self::str($r['status'] ?? null, 30)),
        };
        $uid = (string) ($r['user_id'] ?? '');
        $uid = $uid === '' ? null : $uid;
        if ($uid !== null && !isset($this->c->users[$uid])) {
            // Never grant access to an account that was not imported: keep the person as a pending invite, no access.
            $this->c->warn('staff', $id, 'staff_user_not_imported', 'kept as pending invite with no access');
            $uid = null;
            $status = $status === 'inactive' ? 'inactive' : 'invited';
        }
        $email = strtolower(trim((string) ($r['email'] ?? ($uid !== null ? ($this->c->users[$uid] ?? '') : ''))));
        if ($email === '' || !filter_var($email, FILTER_VALIDATE_EMAIL)) {
            throw new Reject('staff_without_valid_email');
        }
        if ($status === 'invited') {
            $uid = null;   // an invitation grants nothing until accepted (closes S-16)
        }
        if (($uid !== null && isset($this->c->memberUsers["$biz|$uid"])) || isset($this->c->memberEmails["$biz|$email"])) {
            $this->c->skip('staff', 'duplicate_of_existing_member');
            return [];
        }
        if ($uid !== null) {
            $this->c->memberUsers["$biz|$uid"] = true;
        }
        $this->c->memberEmails["$biz|$email"] = true;
        $this->c->owned['staff'][$id] = $biz;
        $created = self::ts($r['created_at'] ?? null) ?? self::now();
        return [['business_members', ['id' => $id, 'business_id' => $biz, 'user_id' => $uid, 'email' => $email, 'name' => self::str($r['name'] ?? null, 150),
            'role' => $role, 'status' => $status, 'invited_by' => null, 'invite_token_hash' => null, 'invite_expires_at' => null,
            'joined_at' => $status === 'active' ? (self::ts($r['joined_at'] ?? null) ?? $created) : null, 'created_at' => $created, 'updated_at' => $created]]];
    }

    private function location(array $r): array
    {
        $id = $this->id($r, 'id');
        $biz = $this->business_id($r);
        $name = self::str($r['name'] ?? null, 150) ?? throw new Reject('missing_name');
        $type = strtolower((string) ($r['location_type'] ?? 'store'));
        $type = in_array($type, ['store', 'warehouse', 'kiosk', 'office'], true) ? $type : 'store';
        $hours = $r['business_hours'] ?? null;
        $this->c->owned['locations'][$id] = $biz;
        $created = self::ts($r['created_at'] ?? null) ?? self::now();
        return [['locations', ['id' => $id, 'business_id' => $biz, 'name' => $name, 'location_type' => $type, 'address' => self::str($r['address'] ?? null, 300),
            'city' => self::str($r['city'] ?? null, 100), 'state' => self::str($r['state'] ?? null, 100), 'postal_code' => self::str($r['postal_code'] ?? null, 20),
            'country' => self::str($r['country'] ?? null, 100), 'phone' => self::str($r['phone'] ?? null, 40), 'email' => self::str($r['email'] ?? null, 150),
            'manager_name' => self::str($r['manager_name'] ?? null, 150), 'is_active' => ($r['is_active'] ?? true) === false ? 0 : 1, 'is_default' => 0,
            'timezone' => self::str($r['timezone'] ?? null, 64) ?? 'Africa/Lagos',
            'business_hours' => $hours === null ? null : json_encode($hours, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES),
            'created_at' => $created, 'updated_at' => self::ts($r['updated_at'] ?? null) ?? $created]]];
    }

    // ---------------------------------------------------------------- catalogue

    /** @param list<string> $textCols */
    private function simple(array $r, string $table, array $textCols): array
    {
        $id = $this->id($r, 'id');
        $biz = $this->business_id($r);
        $name = self::str($r['name'] ?? null, 100) ?? throw new Reject('missing_name');
        $this->c->owned[$table][$id] = $biz;
        $created = self::ts($r['created_at'] ?? null) ?? self::now();
        return [[$table, ['id' => $id, 'business_id' => $biz, 'name' => $name, 'description' => self::str($r['description'] ?? null, 300),
            'created_at' => $created, 'updated_at' => self::ts($r['updated_at'] ?? null) ?? $created]]];
    }

    private function customerGroup(array $r): array
    {
        $id = $this->id($r, 'id');
        $biz = $this->business_id($r);
        $name = self::str($r['name'] ?? null, 100) ?? throw new Reject('missing_name');
        $d = self::dec($r['discount_percentage'] ?? '0');
        if ((float) $d < 0 || (float) $d > 100) {
            throw new Reject('discount_out_of_range');
        }
        $this->c->owned['customer_groups'][$id] = $biz;
        $created = self::ts($r['created_at'] ?? null) ?? self::now();
        return [['customer_groups', ['id' => $id, 'business_id' => $biz, 'name' => $name, 'description' => self::str($r['description'] ?? null, 300),
            'discount_percentage' => $d, 'created_at' => $created, 'updated_at' => self::ts($r['updated_at'] ?? null) ?? $created]]];
    }

    private function customer(array $r): array
    {
        $id = $this->id($r, 'id');
        $biz = $this->business_id($r);
        $name = self::str($r['name'] ?? null, 150);
        if ($name === null) {   // G-34: some rows only have first/last name
            $name = self::str(trim(((string) ($r['first_name'] ?? '')) . ' ' . ((string) ($r['last_name'] ?? ''))), 150);
            if ($name !== null) {
                $this->c->warn('customers', $id, 'name_from_first_last');
            }
        }
        $name ?? throw new Reject('missing_name');
        $group = $this->optionalRef('customer_groups', $r['group_id'] ?? null, $biz, 'customers', $id);
        $points = (int) ($r['loyalty_points'] ?? 0);
        $spent = self::dec($r['total_spent'] ?? '0');
        $visits = (int) ($r['visit_count'] ?? 0);
        if ($points < 0 || (float) $spent < 0 || $visits < 0) {
            throw new Reject('negative_counter');
        }
        $this->c->owned['customers'][$id] = $biz;
        $created = self::ts($r['created_at'] ?? null) ?? self::now();
        $email = self::str($r['email'] ?? null, 254);
        return [['customers', ['id' => $id, 'business_id' => $biz, 'customer_group_id' => $group, 'name' => $name, 'email' => $email === null ? null : strtolower($email),
            'phone' => self::str($r['phone'] ?? null, 32), 'address' => self::str($r['address'] ?? null, 300), 'date_of_birth' => self::date($r['date_of_birth'] ?? null),
            'notes' => self::str($r['notes'] ?? null, 1000), 'loyalty_points' => $points, 'total_spent' => $spent, 'visit_count' => $visits,
            'last_visit' => self::ts($r['last_visit'] ?? null), 'archived_at' => null, 'created_at' => $created, 'updated_at' => self::ts($r['updated_at'] ?? null) ?? $created]]];
    }

    private function supplier(array $r): array
    {
        $id = $this->id($r, 'id');
        $biz = $this->business_id($r);
        $name = self::str($r['name'] ?? null, 150) ?? throw new Reject('missing_name');
        $this->c->owned['suppliers'][$id] = $biz;
        $created = self::ts($r['created_at'] ?? null) ?? self::now();
        return [['suppliers', ['id' => $id, 'business_id' => $biz, 'name' => $name, 'contact_name' => self::str($r['contact_name'] ?? null, 150),
            'phone' => self::str($r['phone'] ?? null, 40), 'email' => self::str($r['email'] ?? null, 190), 'address' => self::str($r['address'] ?? null, 300),
            'notes' => self::str($r['notes'] ?? null, 1000), 'archived_at' => null, 'created_at' => $created, 'updated_at' => self::ts($r['updated_at'] ?? null) ?? $created]]];
    }

    private function product(array $r): array
    {
        $id = $this->id($r, 'id');
        $biz = $this->business_id($r);
        $name = self::str($r['name'] ?? null, 200) ?? throw new Reject('missing_name');
        $type = strtolower((string) ($r['item_type'] ?? 'product')) === 'service' ? 'service' : 'product';
        // The source carried two copies of price and cost; prefer the canonical columns, report disagreement.
        $sell = self::dec($r['selling_price'] ?? $r['price'] ?? '0');
        $cost = self::dec($r['cost_price'] ?? $r['cost'] ?? '0');
        foreach ([['selling_price', 'price', $sell], ['cost_price', 'cost', $cost]] as [$a, $b, $v]) {
            if (isset($r[$a], $r[$b]) && self::dec($r[$a]) !== self::dec($r[$b])) {
                $this->c->warn('products', $id, 'price_columns_differ', "$a={$r[$a]} vs $b={$r[$b]}; used $a");
            }
        }
        if ((float) $sell < 0 || (float) $cost < 0) {
            throw new Reject('negative_price');
        }
        $qty = (int) ($r['stock_quantity'] ?? 0);
        if ($qty < 0) {
            throw new Reject('negative_stock');
        }
        $barcode = self::str($r['barcode'] ?? null, 80);
        $cat = $this->optionalRef('categories', $r['category_id'] ?? null, $biz, 'products', $id);
        $this->c->products[$id] = ['business' => $biz, 'name' => $name, 'type' => $type];
        $created = self::ts($r['created_at'] ?? null) ?? self::now();
        $out = [['products', ['id' => $id, 'business_id' => $biz, 'category_id' => $cat, 'name' => $name, 'description' => self::str($r['description'] ?? null, 1000),
            'sku' => self::str($r['sku'] ?? null, 80), 'barcode' => $barcode, 'item_type' => $type, 'selling_price' => $sell, 'cost_price' => $cost,
            'stock_quantity' => $type === 'service' ? 0 : $qty, 'min_stock_level' => max(0, (int) ($r['min_stock_level'] ?? 0)),
            'reorder_level' => max(0, (int) ($r['reorder_level'] ?? 5)), 'image_url' => self::str($r['image_url'] ?? null, 500),
            'is_active' => ($r['is_active'] ?? true) === false ? 0 : 1, 'archived_at' => null, 'created_at' => $created, 'updated_at' => self::ts($r['updated_at'] ?? null) ?? $created]]];
        $loc = $this->c->defaultLocation[$biz] ?? null;
        if ($type === 'product' && $qty > 0) {
            if ($loc === null) {
                throw new Reject('no_default_location_for_business');
            }
            // Opening stock: the whole business-wide figure goes to the default outlet so Σ levels = stock_quantity (G-30).
            $out[] = ['stock_levels', ['product_id' => $id, 'location_id' => $loc, 'business_id' => $biz, 'quantity' => $qty, 'updated_at' => $created]];
            $out[] = ['stock_movements', ['business_id' => $biz, 'product_id' => $id, 'location_id' => $loc, 'delta' => $qty, 'quantity_after' => $qty,
                'reason' => 'opening', 'ref_type' => 'migration', 'ref_id' => '__RUN__', 'note' => 'Imported opening balance', 'actor_user_id' => null, 'created_at' => $created]];
        }
        return $out;
    }

    // ---------------------------------------------------------------- sales ledger (money copied verbatim)

    private function sale(array $r): array
    {
        $id = $this->id($r, 'id');
        $biz = $this->business_id($r);
        $receipt = self::str($r['receipt_number'] ?? $r['sale_number'] ?? null, 60) ?? throw new Reject('missing_receipt_number');
        if (isset($this->c->receipts["$biz|$receipt"])) {
            throw new Reject('duplicate_receipt_number');
        }
        $money = [];
        foreach (['subtotal', 'tax_amount', 'discount_amount', 'total_amount', 'amount_paid', 'change_amount'] as $k) {
            $money[$k] = self::dec($r[$k] ?? '0');
            if ((float) $money[$k] < 0) {
                throw new Reject("negative_$k");
            }
        }
        $raw = strtolower(trim((string) ($r['payment_method'] ?? 'cash')));
        $method = self::PAYMENT[$raw] ?? 'other';
        $status = match (strtolower(trim((string) ($r['payment_status'] ?? 'completed')))) {
            'completed', 'paid' => 'completed', 'pending', 'credit' => 'pending', 'refunded' => 'refunded', 'cancelled', 'canceled', 'voided' => 'voided',
            default => throw new Reject('unknown_payment_status: ' . self::str($r['payment_status'] ?? null, 30)),
        };
        $customer = $this->optionalRef('customers', $r['customer_id'] ?? null, $biz, 'sales', $id);
        $outlet = $this->optionalRef('locations', $r['outlet_id'] ?? null, $biz, 'sales', $id);
        $user = (string) ($r['user_id'] ?? '');
        $user = isset($this->c->users[$user]) ? $user : null;
        $this->c->owned['sales'][$id] = $biz;
        $this->c->receipts["$biz|$receipt"] = true;
        $created = self::ts($r['created_at'] ?? null) ?? self::now();
        return [['sales', ['id' => $id, 'business_id' => $biz, 'outlet_id' => $outlet, 'user_id' => $user, 'customer_id' => $customer, 'receipt_number' => $receipt,
            'subtotal' => $money['subtotal'], 'discount_amount' => $money['discount_amount'], 'group_discount' => '0.00', 'manual_discount' => $money['discount_amount'],
            'points_discount' => '0.00', 'points_redeemed' => 0, 'tax_rate' => $this->c->businesses[$biz]['tax_rate'] ?? '0.00', 'tax_amount' => $money['tax_amount'],
            'total_amount' => $money['total_amount'], 'amount_paid' => $money['amount_paid'], 'change_amount' => $money['change_amount'],
            'payment_method' => $method, 'payment_method_raw' => self::str($raw, 40), 'payment_status' => $status, 'is_credit' => $status === 'pending' ? 1 : 0,
            'notes' => self::str($r['notes'] ?? null, 500), 'client_operation_id' => null, 'request_hash' => null, 'client_created_at' => null,
            'voided_at' => null, 'voided_by' => null, 'void_reason' => null, 'created_at' => $created, 'updated_at' => self::ts($r['updated_at'] ?? null) ?? $created]]];
    }

    private function saleItem(array $r): array
    {
        $id = $this->id($r, 'id');
        $sale = (string) ($r['sale_id'] ?? '');
        $biz = $this->c->owned['sales'][$sale] ?? throw new Reject('sale_not_imported');
        $pid = (string) ($r['product_id'] ?? '');
        $p = $this->c->products[$pid] ?? throw new Reject('product_not_imported');
        if ($p['business'] !== $biz) {
            throw new Reject('product_belongs_to_another_business');
        }
        $qty = (int) ($r['quantity'] ?? 0);
        if ($qty <= 0) {
            throw new Reject('non_positive_quantity');
        }
        $unit = self::dec($r['unit_price'] ?? '0');
        $total = self::dec($r['total_price'] ?? '0');
        $cost = ($r['unit_cost'] ?? null) === null ? null : self::dec($r['unit_cost']);
        if ((float) $unit < 0 || (float) $total < 0 || ($cost !== null && (float) $cost < 0)) {
            throw new Reject('negative_amount');
        }
        return [['sale_items', ['id' => $id, 'sale_id' => $sale, 'business_id' => $biz, 'product_id' => $pid, 'product_name' => $p['name'], 'item_type' => $p['type'],
            'quantity' => $qty, 'unit_price' => $unit, 'total_price' => $total, 'unit_cost' => $cost, 'position' => 0,
            'created_at' => self::ts($r['created_at'] ?? null) ?? self::now()]]];
    }

    private function repayment(array $r): array
    {
        $id = $this->id($r, 'id');
        $sale = (string) ($r['sale_id'] ?? '');
        $biz = $this->c->owned['sales'][$sale] ?? throw new Reject('sale_not_imported');
        $amount = self::dec($r['amount'] ?? '0');
        if ((float) $amount <= 0) {
            throw new Reject('non_positive_amount');
        }
        $customer = $this->optionalRef('customers', $r['customer_id'] ?? null, $biz, 'debt_repayments', $id);
        $by = (string) ($r['created_by'] ?? '');
        $m = self::PAYMENT[strtolower(trim((string) ($r['payment_method'] ?? 'cash')))] ?? 'other';
        return [['debt_repayments', ['id' => $id, 'business_id' => $biz, 'sale_id' => $sale, 'customer_id' => $customer, 'amount' => $amount, 'payment_method' => $m,
            'notes' => self::str($r['notes'] ?? null, 300), 'client_operation_id' => null, 'created_by' => isset($this->c->users[$by]) ? $by : null,
            'created_at' => self::ts($r['created_at'] ?? null) ?? self::now()]]];
    }

    private function expense(array $r): array
    {
        $id = $this->id($r, 'id');
        $biz = $this->business_id($r);
        $amount = self::dec($r['amount'] ?? '0');
        if ((float) $amount <= 0) {
            throw new Reject('non_positive_amount');
        }
        $date = self::date($r['expense_date'] ?? null) ?? throw new Reject('missing_expense_date');
        $m = strtolower(trim((string) ($r['payment_method'] ?? 'cash')));
        $m = in_array($m, self::EXPENSE_PAYMENT, true) ? $m : 'other';
        $by = (string) ($r['user_id'] ?? '');
        $created = self::ts($r['created_at'] ?? null) ?? self::now();
        return [['expenses', ['id' => $id, 'business_id' => $biz, 'outlet_id' => $this->optionalRef('locations', $r['outlet_id'] ?? null, $biz, 'expenses', $id),
            'category_id' => $this->optionalRef('expense_categories', $r['category_id'] ?? null, $biz, 'expenses', $id), 'user_id' => isset($this->c->users[$by]) ? $by : null,
            'amount' => $amount, 'description' => self::str($r['description'] ?? null, 300) ?? '(no description)', 'notes' => null, 'payment_method' => $m,
            'payment_status' => self::str($r['payment_status'] ?? null, 20) ?? 'paid', 'payment_reference' => self::str($r['payment_reference'] ?? null, 100),
            'receipt_image_url' => self::str($r['receipt_image_url'] ?? null, 500), 'expense_date' => $date, 'deleted_at' => null, 'deleted_by' => null,
            'created_at' => $created, 'updated_at' => self::ts($r['updated_at'] ?? null) ?? $created]]];
    }

    // ---------------------------------------------------------------- helpers

    /** @param array<string,mixed> $r */
    private function id(array $r, string $k): string
    {
        $v = (string) ($r[$k] ?? '');
        if (!preg_match('/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i', $v)) {
            throw new Reject("invalid_$k");
        }
        return strtolower($v);
    }

    /** @param array<string,mixed> $r */
    private function business_id(array $r): string
    {
        $b = strtolower((string) ($r['business_id'] ?? ''));
        if (!isset($this->c->businesses[$b])) {
            throw new Reject('business_not_imported');
        }
        return $b;
    }

    /** An optional reference to a row of the same business; if it is missing or foreign it is cleared and reported (the row itself is kept). */
    private function optionalRef(string $table, mixed $ref, string $biz, string $srcTable, string $srcId): ?string
    {
        $ref = strtolower((string) ($ref ?? ''));
        if ($ref === '') {
            return null;
        }
        if (($this->c->owned[$table][$ref] ?? null) === $biz) {
            return $ref;
        }
        $this->c->warn($srcTable, $srcId, 'reference_cleared', "$table $ref is not an imported row of this business");
        return null;
    }

    public static function str(mixed $v, int $max): ?string
    {
        if ($v === null || is_array($v)) {
            return null;
        }
        $s = trim((string) $v);
        return $s === '' ? null : mb_substr($s, 0, $max);
    }

    /** Decimal string with 2 places, exactly as written in the source (no float arithmetic on money). */
    public static function dec(mixed $v): string
    {
        $s = trim((string) ($v ?? '0'));
        if ($s === '' || !preg_match('/^-?\d+(\.\d+)?$/', $s)) {
            throw new Reject('not_a_number: ' . mb_substr($s, 0, 20));
        }
        [$i, $f] = array_pad(explode('.', $s, 2), 2, '');
        if (strlen($f) > 2 && trim(substr($f, 2), '0') !== '') {
            throw new Reject('more_than_two_decimals: ' . $s);
        }
        return $i . '.' . str_pad(substr($f, 0, 2), 2, '0');
    }

    /** ISO-8601 / Postgres timestamp → UTC 'Y-m-d H:i:s.v' */
    public static function ts(mixed $v): ?string
    {
        if ($v === null || $v === '') {
            return null;
        }
        try {
            $d = new \DateTimeImmutable((string) $v, new \DateTimeZone('UTC'));
        } catch (\Throwable) {
            throw new Reject('bad_timestamp: ' . mb_substr((string) $v, 0, 30));
        }
        return $d->setTimezone(new \DateTimeZone('UTC'))->format('Y-m-d H:i:s.v');
    }

    public static function date(mixed $v): ?string
    {
        if ($v === null || $v === '') {
            return null;
        }
        $t = self::ts($v);
        return substr((string) $t, 0, 10);
    }

    public static function now(): string
    {
        return gmdate('Y-m-d H:i:s.000');
    }

    /** Deterministic UUID for rows the importer has to create itself (owner membership, "Main" outlet) so re-runs update, never duplicate. */
    public static function derive(string $seed): string
    {
        $h = md5('leentrack-migration:' . $seed);
        return sprintf('%s-%s-4%s-a%s-%s', substr($h, 0, 8), substr($h, 8, 4), substr($h, 13, 3), substr($h, 17, 3), substr($h, 20, 12));
    }
}
