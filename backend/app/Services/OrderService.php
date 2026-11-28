<?php
declare(strict_types=1);

namespace LeenTrack\Services;

use LeenTrack\Core\ApiException;
use LeenTrack\Core\Clock;
use LeenTrack\Core\Db;
use LeenTrack\Core\Money;
use LeenTrack\Core\Pager;
use LeenTrack\Core\Request;
use LeenTrack\Core\Uuid;
use LeenTrack\Core\Validator;
use LeenTrack\Http\TenantContext;
use LeenTrack\Repositories\SaleRepository;
use LeenTrack\Services\Profit\PeriodRange;
use PDO;

/**
 * Tailoring pack: customer measurements and work orders (stages, due dates, deposits).
 *
 * Rules the server enforces (the app never decides them):
 *  - every amount is computed here: paid = sum of recorded payments, balance = total - paid; a payment can never exceed the balance;
 *  - a payment or an order is retry-safe through `client_operation_id` (same id + same content = same result, different content = 409);
 *  - an order can only be collected when nothing is owed; a collected or cancelled order is closed for good;
 *  - an order with money received cannot be cancelled here (a refund is a human decision, not a button);
 *  - everything is scoped to the caller's business, and to their outlets when they are restricted to some.
 * Orders are NOT sales: they never touch stock, the sales list or the dashboard's "earned" figure.
 */
final class OrderService
{
    public const STAGES = ['received', 'cutting', 'sewing', 'fitting', 'ready', 'collected'];
    private const METHODS = ['cash', 'bank_transfer', 'card', 'mobile_money', 'other'];
    private const MEASURE_KEY = '/^[A-Za-z][A-Za-z0-9 _\/().\'-]{0,39}$/';

    public function __construct(private readonly PDO $pdo, private readonly SaleRepository $sales, private readonly AuditService $audit)
    {
    }

    // ============================================================================================ measurements
    /** @param array<string,mixed> $q @return array{rows:list<array<string,mixed>>,meta:array<string,mixed>} */
    public function measurements(TenantContext $t, array $q): array
    {
        $t->require('measurements.read');
        if ($extra = array_diff(array_keys($q), ['customer_id', 'page', 'per_page'])) { throw ApiException::validation([(string) reset($extra) => ['Unknown filter.']]); }
        $cid = $this->optUuid($q, 'customer_id');
        $pg = Pager::fromQuery($q, 50);
        $where = 'm.business_id = ? AND m.deleted_at IS NULL' . ($cid !== null ? ' AND m.customer_id = ?' : '');
        $args = $cid !== null ? [$t->businessId, $cid] : [$t->businessId];
        $n = $this->pdo->prepare("SELECT COUNT(*) FROM measurement_sets m WHERE $where");
        $n->execute($args);
        $st = $this->pdo->prepare("SELECT m.*, c.name AS customer_name FROM measurement_sets m JOIN customers c ON c.id = m.customer_id WHERE $where ORDER BY m.created_at DESC, m.id LIMIT {$pg->perPage} OFFSET {$pg->offset()}");
        $st->execute($args);
        return ['rows' => array_map($this->measurementView(...), $st->fetchAll()), 'meta' => $pg->meta((int) $n->fetchColumn())];
    }

    /** @param array<string,mixed> $body @return array<string,mixed> */
    public function createMeasurement(TenantContext $t, array $body, Request $req): array
    {
        $t->require('measurements.write');
        $v = new Validator($body);
        $v->only(['customer_id', 'label', 'unit', 'fields', 'notes']);
        $customerId = $v->uuid('customer_id');
        $label = $v->string('label', 1, 60);
        $unit = $v->enum('unit', ['in', 'cm'], false, 'in');
        $notes = $v->string('notes', 1, 500, false);
        $fields = $this->measureFields($v, $body['fields'] ?? null);
        $v->done();
        $this->customer($t->businessId, (string) $customerId);
        $id = Uuid::v4();
        $this->pdo->prepare('INSERT INTO measurement_sets (id,business_id,customer_id,label,unit,fields,notes,taken_by) VALUES (?,?,?,?,?,?,?,?)')
            ->execute([$id, $t->businessId, $customerId, $label, $unit, json_encode($fields, JSON_UNESCAPED_UNICODE), $notes, $t->userId]);
        $this->audit->log('measurement.create', $req, $t->userId, $t->businessId, 'measurement', $id, null, ['customer_id' => $customerId, 'label' => $label]);
        return $this->measurementView($this->measurementRow($t->businessId, $id));
    }

    /** @param array<string,mixed> $body @return array<string,mixed> */
    public function updateMeasurement(TenantContext $t, string $id, array $body, Request $req): array
    {
        $t->require('measurements.write');
        $this->measurementRow($t->businessId, $id);
        $v = new Validator($body);
        $v->only(['label', 'unit', 'fields', 'notes']);
        $set = [];
        $args = [];
        if ($v->has('label')) { $set[] = 'label = ?'; $args[] = $v->string('label', 1, 60); }
        if ($v->has('unit')) { $set[] = 'unit = ?'; $args[] = $v->enum('unit', ['in', 'cm']); }
        if ($v->has('notes')) { $set[] = 'notes = ?'; $args[] = $v->string('notes', 1, 500, false); }
        if ($v->has('fields')) { $set[] = 'fields = ?'; $args[] = json_encode($this->measureFields($v, $body['fields']), JSON_UNESCAPED_UNICODE); }
        $v->done();
        if ($set) {
            $this->pdo->prepare('UPDATE measurement_sets SET ' . implode(', ', $set) . ' WHERE business_id = ? AND id = ?')->execute([...$args, $t->businessId, $id]);
            $this->audit->log('measurement.update', $req, $t->userId, $t->businessId, 'measurement', $id, null, ['changed' => array_map(fn ($s) => explode(' ', $s)[0], $set)]);
        }
        return $this->measurementView($this->measurementRow($t->businessId, $id));
    }

    public function deleteMeasurement(TenantContext $t, string $id, Request $req): void
    {
        $t->require('measurements.write');
        $this->measurementRow($t->businessId, $id);
        $this->pdo->prepare('UPDATE measurement_sets SET deleted_at = ? WHERE business_id = ? AND id = ?')->execute([Clock::sql(), $t->businessId, $id]);
        $this->audit->log('measurement.delete', $req, $t->userId, $t->businessId, 'measurement', $id);
    }

    // ============================================================================================ orders
    /** @param array<string,mixed> $q @return array{rows:list<array<string,mixed>>,meta:array<string,mixed>} */
    public function orders(TenantContext $t, array $q): array
    {
        $t->require('orders.read');
        if ($extra = array_diff(array_keys($q), ['status', 'stage', 'customer_id', 'overdue', 'search', 'page', 'per_page'])) { throw ApiException::validation([(string) reset($extra) => ['Unknown filter.']]); }
        $status = (string) ($q['status'] ?? 'open');
        if (!in_array($status, ['open', 'closed', 'all'], true)) { throw ApiException::validation(['status' => ['Use open, closed or all.']]); }
        $where = ['o.business_id = ?'];
        $args = [$t->businessId];
        if ($status === 'open') { $where[] = 'o.collected_at IS NULL AND o.cancelled_at IS NULL'; }
        if ($status === 'closed') { $where[] = '(o.collected_at IS NOT NULL OR o.cancelled_at IS NOT NULL)'; }
        if (isset($q['stage'])) {
            if (!is_string($q['stage']) || !in_array($q['stage'], [...self::STAGES, 'cancelled'], true)) { throw ApiException::validation(['stage' => ['Unknown stage.']]); }
            $where[] = 'o.stage = ?';
            $args[] = $q['stage'];
        }
        if (($cid = $this->optUuid($q, 'customer_id')) !== null) { $where[] = 'o.customer_id = ?'; $args[] = $cid; }
        if (isset($q['overdue']) && in_array((string) $q['overdue'], ['1', 'true'], true)) {
            $where[] = 'o.collected_at IS NULL AND o.cancelled_at IS NULL AND o.due_date < ?';
            $args[] = $this->today($t->businessId);
        }
        if (isset($q['search'])) {
            if (!is_string($q['search']) || $q['search'] === '' || mb_strlen($q['search']) > 100) { throw ApiException::validation(['search' => ['Must be text up to 100 characters.']]); }
            $like = '%' . addcslashes($q['search'], '%_\\') . '%';
            $where[] = '(o.title LIKE ? OR o.order_number LIKE ? OR c.name LIKE ?)';
            array_push($args, $like, $like, $like);
        }
        if ($t->outletIds !== null) {
            if ($t->outletIds === []) { $where[] = 'o.outlet_id IS NULL'; }
            else { $where[] = '(o.outlet_id IS NULL OR o.outlet_id IN (' . implode(',', array_fill(0, count($t->outletIds), '?')) . '))'; array_push($args, ...$t->outletIds); }
        }
        $pg = Pager::fromQuery($q, 50);
        $w = implode(' AND ', $where);
        $n = $this->pdo->prepare("SELECT COUNT(*) FROM work_orders o JOIN customers c ON c.id = o.customer_id WHERE $w");
        $n->execute($args);
        $st = $this->pdo->prepare("SELECT o.*, c.name AS customer_name, c.phone AS customer_phone,
                COALESCE((SELECT SUM(p.amount) FROM work_order_payments p WHERE p.order_id = o.id), 0) AS paid
            FROM work_orders o JOIN customers c ON c.id = o.customer_id WHERE $w
            ORDER BY (o.collected_at IS NOT NULL OR o.cancelled_at IS NOT NULL), o.due_date IS NULL, o.due_date, o.created_at DESC, o.id
            LIMIT {$pg->perPage} OFFSET {$pg->offset()}");
        $st->execute($args);
        $today = $this->today($t->businessId);
        return ['rows' => array_map(fn ($o) => $this->orderView($o, $today), $st->fetchAll()), 'meta' => $pg->meta((int) $n->fetchColumn())];
    }

    /** @return array<string,mixed> */
    public function order(TenantContext $t, string $id): array
    {
        $t->require('orders.read');
        $o = $this->orderRow($t, $id);
        return $this->detail($t, $o);
    }

    /**
     * @param array<string,mixed> $body
     * @return array{order:array<string,mixed>,replayed:bool}
     */
    public function createOrder(TenantContext $t, array $body, ?string $headerKey, Request $req): array
    {
        $t->require('orders.write');
        $v = new Validator($body);
        $v->only(['customer_id', 'title', 'details', 'total_amount', 'due_date', 'measurement_id', 'outlet_id', 'deposit_amount', 'deposit_method', 'client_operation_id']);
        $customerId = (string) $v->uuid('customer_id');
        $title = (string) $v->string('title', 1, 200);
        $details = $v->string('details', 1, 1000, false);
        $total = $v->money('total_amount', true);
        $due = $this->dateField($v, $body, 'due_date');
        $measurementId = $v->uuid('measurement_id', false);
        $outletId = $v->uuid('outlet_id', false);
        $deposit = $v->has('deposit_amount') && $body['deposit_amount'] !== null ? $v->money('deposit_amount', false) : null;
        $method = $v->has('deposit_method') ? $v->enum('deposit_method', self::METHODS, false, 'cash') : 'cash';
        $op = $this->operationId($v, $headerKey);
        if ($total !== null && $total->isZero()) { $v->addError('total_amount', 'Enter the price agreed for this order.'); }
        if ($total !== null && $deposit !== null && $deposit->gt($total)) { $v->addError('deposit_amount', 'The deposit cannot be more than the price (' . $total->toString() . ').'); }
        $v->done();
        $total ??= Money::zero();
        if ($deposit !== null && $deposit->isZero()) { $deposit = null; }
        if ($outletId !== null && !$t->canAccessOutlet($outletId)) { throw ApiException::notFound('Outlet not found.'); }

        try {
            $id = Db::transaction($this->pdo, function () use ($t, $customerId, $title, $details, $total, $due, $measurementId, $outletId, $deposit, $method, $op, $req) {
                if ($same = $this->orderByOperation($t->businessId, $op)) {
                    if ($same['customer_id'] !== $customerId || $same['title'] !== $title || Money::parse($same['total_amount'])->minor !== $total->minor) {
                        throw new ApiException('idempotency_conflict', 'This operation id was already used for a different order.', 409);
                    }
                    return ['id' => (string) $same['id'], 'replayed' => true];
                }
                $this->customer($t->businessId, $customerId);
                if ($measurementId !== null) {
                    $m = $this->measurementRow($t->businessId, $measurementId);
                    if ($m['customer_id'] !== $customerId) { throw ApiException::validation(['measurement_id' => ['That measurement belongs to a different customer.']]); }
                }
                if ($outletId !== null) {
                    $loc = $this->pdo->prepare('SELECT 1 FROM locations WHERE business_id = ? AND id = ?');
                    $loc->execute([$t->businessId, $outletId]);
                    if (!$loc->fetchColumn()) { throw ApiException::notFound('Outlet not found.'); }
                }
                $id = Uuid::v4();
                $number = sprintf('ORD-%04d', $this->sales->nextSequence($t->businessId, 'order'));
                $this->pdo->prepare('INSERT INTO work_orders (id,business_id,outlet_id,customer_id,measurement_id,order_number,title,details,total_amount,due_date,stage,client_operation_id,created_by)
                    VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)')
                    ->execute([$id, $t->businessId, $outletId, $customerId, $measurementId, $number, $title, $details, $total->toString(), $due, 'received', $op, $t->userId]);
                $this->event($t, $id, 'received', null);
                if ($deposit !== null) { $this->insertPayment($t, $id, $deposit, (string) $method, 'Deposit', $op); }
                $this->audit->log('order.create', $req, $t->userId, $t->businessId, 'order', $id, null, ['number' => $number, 'total' => $total->toString(), 'deposit' => $deposit?->toString()]);
                return ['id' => $id, 'replayed' => false];
            });
        } catch (\PDOException $e) {
            if ((int) ($e->errorInfo[1] ?? 0) === 1062 && str_contains($e->getMessage(), 'uq_orders_operation')) {
                $same = $this->orderByOperation($t->businessId, $op);
                if ($same !== null) { $id = ['id' => (string) $same['id'], 'replayed' => true]; } else { throw $e; }
            } else { throw $e; }
        }
        return ['order' => $this->detail($t, $this->orderRow($t, $id['id'])), 'replayed' => $id['replayed']];
    }

    /** @param array<string,mixed> $body @return array<string,mixed> */
    public function updateOrder(TenantContext $t, string $id, array $body, Request $req): array
    {
        $t->require('orders.write');
        $v = new Validator($body);
        $v->only(['title', 'details', 'total_amount', 'due_date', 'measurement_id']);
        $total = $v->has('total_amount') ? $v->money('total_amount', true) : null;
        $title = $v->has('title') ? $v->string('title', 1, 200) : null;
        $details = $v->has('details') ? $v->string('details', 1, 1000, false) : null;
        $due = $v->has('due_date') ? $this->dateField($v, $body, 'due_date') : null;
        $measurementId = $v->has('measurement_id') ? $v->uuid('measurement_id', false) : null;
        if ($total !== null && $total->isZero()) { $v->addError('total_amount', 'Enter the price agreed for this order.'); }
        $v->done();
        Db::transaction($this->pdo, function () use ($t, $id, $body, $total, $title, $details, $due, $measurementId, $req) {
            $o = $this->orderRow($t, $id, true);
            $this->mustBeOpen($o);
            $set = [];
            $args = [];
            if ($title !== null) { $set[] = 'title = ?'; $args[] = $title; }
            if (array_key_exists('details', $body)) { $set[] = 'details = ?'; $args[] = $details; }
            if (array_key_exists('due_date', $body)) { $set[] = 'due_date = ?'; $args[] = $due; }
            if ($total !== null) {
                $paid = Money::parse($this->paid($t->businessId, $id));
                if ($total->lt($paid)) { throw ApiException::validation(['total_amount' => ['The price cannot be less than what has already been paid (' . $paid->toString() . ').']]); }
                $set[] = 'total_amount = ?';
                $args[] = $total->toString();
            }
            if (array_key_exists('measurement_id', $body)) {
                if ($measurementId !== null) {
                    $m = $this->measurementRow($t->businessId, $measurementId);
                    if ($m['customer_id'] !== $o['customer_id']) { throw ApiException::validation(['measurement_id' => ['That measurement belongs to a different customer.']]); }
                }
                $set[] = 'measurement_id = ?';
                $args[] = $measurementId;
            }
            if ($set) {
                $this->pdo->prepare('UPDATE work_orders SET ' . implode(', ', $set) . ' WHERE business_id = ? AND id = ?')->execute([...$args, $t->businessId, $id]);
                $this->audit->log('order.update', $req, $t->userId, $t->businessId, 'order', $id, ['total' => $o['total_amount']], ['changed' => array_map(fn ($s) => explode(' ', $s)[0], $set), 'total' => $total?->toString()]);
            }
        });
        return $this->detail($t, $this->orderRow($t, $id));
    }

    /** @param array<string,mixed> $body @return array<string,mixed> */
    public function setStage(TenantContext $t, string $id, array $body, Request $req): array
    {
        $t->require('orders.write');
        $v = new Validator($body);
        $v->only(['stage', 'note']);
        $stage = (string) $v->enum('stage', self::STAGES);
        $note = $v->string('note', 1, 300, false);
        $v->done();
        Db::transaction($this->pdo, function () use ($t, $id, $stage, $note, $req) {
            $o = $this->orderRow($t, $id, true);
            $this->mustBeOpen($o);
            if ($o['stage'] === $stage) { return; }
            if ($stage === 'collected') {
                $balance = Money::parse($o['total_amount'])->sub(Money::parse($this->paid($t->businessId, $id)));
                if ($balance->minor > 0) { throw new ApiException('balance_due', 'Collect the remaining ' . $balance->toString() . ' first: an order is handed over only when it is paid in full.', 409); }
                $this->pdo->prepare('UPDATE work_orders SET stage = ?, collected_at = ? WHERE business_id = ? AND id = ?')->execute([$stage, Clock::sql(), $t->businessId, $id]);
            } else {
                $this->pdo->prepare('UPDATE work_orders SET stage = ? WHERE business_id = ? AND id = ?')->execute([$stage, $t->businessId, $id]);
            }
            $this->event($t, $id, $stage, $note);
            $this->audit->log('order.stage', $req, $t->userId, $t->businessId, 'order', $id, ['stage' => $o['stage']], ['stage' => $stage]);
        });
        return $this->detail($t, $this->orderRow($t, $id));
    }

    /**
     * @param array<string,mixed> $body
     * @return array{order:array<string,mixed>,replayed:bool}
     */
    public function pay(TenantContext $t, string $id, array $body, ?string $headerKey, Request $req): array
    {
        $t->require('orders.write');
        $v = new Validator($body);
        $v->only(['amount', 'method', 'note', 'client_operation_id']);
        $amount = $v->money('amount', true);
        $method = $v->has('method') ? (string) $v->enum('method', self::METHODS, false, 'cash') : 'cash';
        $note = $v->string('note', 1, 300, false);
        $op = $this->operationId($v, $headerKey);
        if ($amount !== null && $amount->isZero()) { $v->addError('amount', 'Enter the amount they are paying.'); }
        $v->done();
        $amount ??= Money::zero();

        $replayed = false;
        try {
            $replayed = Db::transaction($this->pdo, function () use ($t, $id, $amount, $method, $note, $op, $req) {
                $o = $this->orderRow($t, $id, true);                                   // lock the order: two racing payments are serialised here
                if ($same = $this->paymentByOperation($t->businessId, $op)) {
                    if ($same['order_id'] !== $id || Money::parse($same['amount'])->minor !== $amount->minor || $same['payment_method'] !== $method || ($same['note'] ?? null) !== $note) {
                        throw new ApiException('idempotency_conflict', 'This operation id was already used for a different payment.', 409);
                    }
                    return true;
                }
                $this->mustBeOpen($o);
                $balance = Money::parse($o['total_amount'])->sub(Money::parse($this->paid($t->businessId, $id)));
                if ($balance->minor < 1) { throw new ApiException('paid_in_full', 'Nothing is owed on this order.', 409); }
                if ($amount->gt($balance)) { throw ApiException::validation(['amount' => ['Amount cannot be more than what is owed (' . $balance->toString() . ').']]); }
                $this->insertPayment($t, $id, $amount, $method, $note, $op);
                $this->audit->log('order.payment', $req, $t->userId, $t->businessId, 'order', $id, ['balance' => $balance->toString()], ['paid' => $amount->toString(), 'balance' => $balance->sub($amount)->toString(), 'method' => $method]);
                return false;
            });
        } catch (\PDOException $e) {
            if ((int) ($e->errorInfo[1] ?? 0) === 1062 && str_contains($e->getMessage(), 'uq_wop_operation')) { $replayed = true; } else { throw $e; }
        }
        return ['order' => $this->detail($t, $this->orderRow($t, $id)), 'replayed' => $replayed];
    }

    /** @param array<string,mixed> $body @return array<string,mixed> */
    public function cancel(TenantContext $t, string $id, array $body, Request $req): array
    {
        $t->require('orders.cancel');
        $v = new Validator($body);
        $v->only(['reason']);
        $reason = $v->string('reason', 1, 300);
        $v->done();
        Db::transaction($this->pdo, function () use ($t, $id, $reason, $req) {
            $o = $this->orderRow($t, $id, true);
            $this->mustBeOpen($o);
            $paid = Money::parse($this->paid($t->businessId, $id));
            if ($paid->minor > 0) { throw new ApiException('has_payments', 'Money (' . $paid->toString() . ') has been received on this order, so it cannot be cancelled here. Agree the refund with the customer first.', 409); }
            $this->pdo->prepare("UPDATE work_orders SET stage = 'cancelled', cancelled_at = ?, cancel_reason = ? WHERE business_id = ? AND id = ?")->execute([Clock::sql(), $reason, $t->businessId, $id]);
            $this->event($t, $id, 'cancelled', $reason);
            $this->audit->log('order.cancel', $req, $t->userId, $t->businessId, 'order', $id, ['stage' => $o['stage']], ['reason' => $reason]);
        });
        return $this->detail($t, $this->orderRow($t, $id));
    }

    /** @return array<string,mixed> */
    public function summary(TenantContext $t): array
    {
        $t->require('orders.read');
        $bid = $t->businessId;
        $today = $this->today($bid);
        $scope = '';
        $args = [$bid];
        if ($t->outletIds !== null) {
            if ($t->outletIds === []) { $scope = ' AND o.outlet_id IS NULL'; }
            else { $scope = ' AND (o.outlet_id IS NULL OR o.outlet_id IN (' . implode(',', array_fill(0, count($t->outletIds), '?')) . '))'; array_push($args, ...$t->outletIds); }
        }
        $st = $this->pdo->prepare("SELECT o.stage, o.due_date, o.total_amount,
                COALESCE((SELECT SUM(p.amount) FROM work_order_payments p WHERE p.order_id = o.id), 0) AS paid
            FROM work_orders o WHERE o.business_id = ? AND o.collected_at IS NULL AND o.cancelled_at IS NULL$scope");
        $st->execute($args);
        $byStage = array_fill_keys(array_slice(self::STAGES, 0, 5), 0);
        $owed = Money::zero();
        $overdue = 0;
        $dueSoon = 0;
        $week = (new \DateTimeImmutable($today))->modify('+7 days')->format('Y-m-d');
        $open = 0;
        foreach ($st->fetchAll() as $o) {
            $open++;
            $byStage[$o['stage']] = ($byStage[$o['stage']] ?? 0) + 1;
            $owed = $owed->add(Money::parse($o['total_amount'])->sub(Money::parse($o['paid'])));
            if ($o['due_date'] !== null && $o['due_date'] < $today) { $overdue++; }
            elseif ($o['due_date'] !== null && $o['due_date'] <= $week) { $dueSoon++; }
        }
        $tz = new \DateTimeZone($this->sales->businessTimezone($bid));
        $month = PeriodRange::of('month', Clock::now(), $tz);
        $rp = $this->pdo->prepare("SELECT COALESCE(SUM(p.amount), 0) FROM work_order_payments p JOIN work_orders o ON o.id = p.order_id
            WHERE p.business_id = ? AND p.created_at >= ? AND p.created_at < ?$scope");
        $rp->execute([$bid, Clock::sql($month['from']), Clock::sql($month['to']), ...array_slice($args, 1)]);
        return ['open' => $open, 'by_stage' => $byStage, 'overdue' => $overdue, 'due_this_week' => $dueSoon,
            'owed' => $owed->toString(), 'received_this_month' => Money::parse((string) $rp->fetchColumn())->toString()];
    }

    // ============================================================================================ internals
    /** @param array<string,mixed> $o @return array<string,mixed> */
    private function detail(TenantContext $t, array $o): array
    {
        $id = (string) $o['id'];
        $o['paid'] = $this->paid($t->businessId, $id);
        $view = $this->orderView($o, $this->today($t->businessId));
        $p = $this->pdo->prepare('SELECT id, amount, payment_method, note, created_at FROM work_order_payments WHERE business_id = ? AND order_id = ? ORDER BY created_at, id');
        $p->execute([$t->businessId, $id]);
        $view['payments'] = array_map(fn ($x) => ['id' => $x['id'], 'amount' => $x['amount'], 'method' => $x['payment_method'], 'note' => $x['note'], 'created_at' => $this->iso($x['created_at'])], $p->fetchAll());
        $e = $this->pdo->prepare('SELECT stage, note, created_at FROM work_order_events WHERE business_id = ? AND order_id = ? ORDER BY id');
        $e->execute([$t->businessId, $id]);
        $view['events'] = array_map(fn ($x) => ['stage' => $x['stage'], 'note' => $x['note'], 'at' => $this->iso($x['created_at'])], $e->fetchAll());
        $view['measurement'] = $o['measurement_id'] !== null ? $this->measurementView($this->measurementRow($t->businessId, (string) $o['measurement_id'], true)) : null;
        return $view;
    }

    /** @param array<string,mixed> $o @return array<string,mixed> */
    private function orderView(array $o, string $today): array
    {
        $total = Money::parse($o['total_amount']);
        $paid = Money::parse((string) ($o['paid'] ?? '0'));
        $closed = $o['collected_at'] !== null || $o['cancelled_at'] !== null;
        return [
            'id' => $o['id'], 'order_number' => $o['order_number'], 'title' => $o['title'], 'details' => $o['details'],
            'customer' => ['id' => $o['customer_id'], 'name' => $o['customer_name'] ?? null, 'phone' => $o['customer_phone'] ?? null],
            'measurement_id' => $o['measurement_id'], 'outlet_id' => $o['outlet_id'],
            'total_amount' => $total->toString(), 'paid' => $paid->toString(), 'balance' => $total->sub($paid)->toString(),
            'due_date' => $o['due_date'], 'stage' => $o['stage'], 'closed' => $closed,
            'is_overdue' => !$closed && $o['due_date'] !== null && $o['due_date'] < $today,
            'collected_at' => $o['collected_at'] !== null ? $this->iso($o['collected_at']) : null,
            'cancelled_at' => $o['cancelled_at'] !== null ? $this->iso($o['cancelled_at']) : null, 'cancel_reason' => $o['cancel_reason'],
            'created_at' => $this->iso($o['created_at']),
        ];
    }

    /** @param array<string,mixed> $m @return array<string,mixed> */
    private function measurementView(array $m): array
    {
        return ['id' => $m['id'], 'customer_id' => $m['customer_id'], 'customer_name' => $m['customer_name'] ?? null, 'label' => $m['label'], 'unit' => $m['unit'],
            'fields' => json_decode((string) $m['fields'], true) ?: new \stdClass(), 'notes' => $m['notes'], 'created_at' => $this->iso($m['created_at'])];
    }

    /** @return array<string,string> */
    private function measureFields(Validator $v, mixed $raw): array
    {
        if (!is_array($raw) || $raw === [] || array_is_list($raw)) { $v->addError('fields', 'Send the measurements as { "Chest": "40", … } with at least one entry.'); return []; }
        if (count($raw) > 40) { $v->addError('fields', 'At most 40 measurements per set.'); return []; }
        $out = [];
        foreach ($raw as $k => $val) {
            $k = (string) $k;
            if (!preg_match(self::MEASURE_KEY, $k)) { $v->addError('fields', "\"$k\" is not a usable measurement name."); continue; }
            if ($val === null || $val === '') { continue; }                           // a blank box in the form is simply "not measured"
            if ((!is_string($val) && !is_int($val) && !is_float($val)) || !preg_match('/^\d{1,3}(\.\d{1,2})?$/', (string) $val)) { $v->addError('fields', "\"$k\" must be a number such as 40 or 40.5."); continue; }
            $out[$k] = number_format((float) $val, 2, '.', '');
        }
        if ($out === [] && !$v->failed()) { $v->addError('fields', 'Enter at least one measurement.'); }
        return $out;
    }

    private function operationId(Validator $v, ?string $headerKey): string
    {
        $op = $v->has('client_operation_id') ? $v->uuid('client_operation_id') : null;
        if ($op === null && $headerKey !== null) {
            if (Uuid::isValid($headerKey)) { $op = $headerKey; } else { $v->addError('client_operation_id', 'Idempotency-Key must be a UUID.'); }
        }
        if ($op === null && !$v->has('client_operation_id')) { $v->addError('client_operation_id', 'This field is required (a UUID generated by the device, reused on retry).'); }
        return (string) $op;
    }

    /** @param array<string,mixed> $body */
    private function dateField(Validator $v, array $body, string $key): ?string
    {
        if (!array_key_exists($key, $body) || $body[$key] === null || $body[$key] === '') { return null; }
        $d = $body[$key];
        if (!is_string($d) || !preg_match('/^(\d{4})-(\d{2})-(\d{2})$/', $d, $m) || !checkdate((int) $m[2], (int) $m[3], (int) $m[1]) || (int) $m[1] < 2000 || (int) $m[1] > 2100) {
            $v->addError($key, 'Must be a date as YYYY-MM-DD.');
            return null;
        }
        return $d;
    }

    private function today(string $bid): string
    {
        return Clock::now()->setTimezone(new \DateTimeZone($this->sales->businessTimezone($bid)))->format('Y-m-d');
    }

    /** @param array<string,mixed> $o */
    private function mustBeOpen(array $o): void
    {
        if ($o['collected_at'] !== null) { throw new ApiException('closed', 'This order was already collected.', 409); }
        if ($o['cancelled_at'] !== null) { throw new ApiException('closed', 'This order was cancelled.', 409); }
    }

    private function paid(string $bid, string $orderId): string
    {
        $st = $this->pdo->prepare('SELECT COALESCE(SUM(amount), 0) FROM work_order_payments WHERE business_id = ? AND order_id = ?');
        $st->execute([$bid, $orderId]);
        return (string) $st->fetchColumn();
    }

    private function insertPayment(TenantContext $t, string $orderId, Money $amount, string $method, ?string $note, string $op): void
    {
        $this->pdo->prepare('INSERT INTO work_order_payments (id,business_id,order_id,amount,payment_method,note,client_operation_id,created_by) VALUES (?,?,?,?,?,?,?,?)')
            ->execute([Uuid::v4(), $t->businessId, $orderId, $amount->toString(), $method, $note, $op, $t->userId]);
    }

    private function event(TenantContext $t, string $orderId, string $stage, ?string $note): void
    {
        $this->pdo->prepare('INSERT INTO work_order_events (business_id,order_id,stage,note,created_by) VALUES (?,?,?,?,?)')->execute([$t->businessId, $orderId, $stage, $note, $t->userId]);
    }

    /** @return array<string,mixed> */
    private function customer(string $bid, string $id): array
    {
        $st = $this->pdo->prepare('SELECT id, name, phone FROM customers WHERE business_id = ? AND id = ? AND archived_at IS NULL');
        $st->execute([$bid, $id]);
        return $st->fetch() ?: throw ApiException::notFound('Customer not found.');
    }

    /** @return array<string,mixed> */
    private function measurementRow(string $bid, string $id, bool $withDeleted = false): array
    {
        if (!Uuid::isValid($id)) { throw ApiException::notFound('Measurement not found.'); }
        $st = $this->pdo->prepare('SELECT m.*, c.name AS customer_name FROM measurement_sets m JOIN customers c ON c.id = m.customer_id WHERE m.business_id = ? AND m.id = ?' . ($withDeleted ? '' : ' AND m.deleted_at IS NULL'));
        $st->execute([$bid, $id]);
        return $st->fetch() ?: throw ApiException::notFound('Measurement not found.');
    }

    /** @return array<string,mixed> */
    private function orderRow(TenantContext $t, string $id, bool $lock = false): array
    {
        if (!Uuid::isValid($id)) { throw ApiException::notFound('Order not found.'); }
        $st = $this->pdo->prepare('SELECT o.*, c.name AS customer_name, c.phone AS customer_phone FROM work_orders o JOIN customers c ON c.id = o.customer_id WHERE o.business_id = ? AND o.id = ?' . ($lock ? ' FOR UPDATE' : ''));
        $st->execute([$t->businessId, $id]);
        $o = $st->fetch();
        if (!$o || ($o['outlet_id'] !== null && !$t->canAccessOutlet((string) $o['outlet_id']))) { throw ApiException::notFound('Order not found.'); }
        return $o;
    }

    /** @return array<string,mixed>|null */
    private function orderByOperation(string $bid, string $op): ?array
    {
        $st = $this->pdo->prepare('SELECT * FROM work_orders WHERE business_id = ? AND client_operation_id = ?');
        $st->execute([$bid, $op]);
        return $st->fetch() ?: null;
    }

    /** @return array<string,mixed>|null */
    private function paymentByOperation(string $bid, string $op): ?array
    {
        $st = $this->pdo->prepare('SELECT * FROM work_order_payments WHERE business_id = ? AND client_operation_id = ?');
        $st->execute([$bid, $op]);
        return $st->fetch() ?: null;
    }

    /** @param array<string,mixed> $q */
    private function optUuid(array $q, string $k): ?string
    {
        if (!isset($q[$k])) { return null; }
        if (!is_string($q[$k]) || !Uuid::isValid($q[$k])) { throw ApiException::validation([$k => ['Must be a valid id.']]); }
        return $q[$k];
    }

    private function iso(string $sqlUtc): string
    {
        return (new \DateTimeImmutable($sqlUtc, new \DateTimeZone('UTC')))->format('Y-m-d\TH:i:s.v\Z');
    }
}
