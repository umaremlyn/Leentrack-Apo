<?php
declare(strict_types=1);

namespace LeenTrack\Services;

use LeenTrack\Core\ApiException;
use LeenTrack\Core\Csv;
use LeenTrack\Core\Db;
use LeenTrack\Core\Pager;
use LeenTrack\Core\Request;
use LeenTrack\Core\Response;
use LeenTrack\Core\Uuid;
use LeenTrack\Core\Validator;
use LeenTrack\Http\TenantContext;
use LeenTrack\Repositories\CatalogRepository;
use PDO;

final class ProductService
{
    private const MAX_QTY = 10_000_000;

    public function __construct(
        private readonly PDO $pdo,
        private readonly CatalogRepository $repo,
        private readonly StockService $stock,
        private readonly AuditService $audit,
    ) {
    }

    /** @var array<string,array<string,mixed>> id => details row, filled in batches so a list is one extra query, not one per item */
    private array $detailsCache = [];

    /** @param array<string,mixed> $q @return array{rows:list<array<string,mixed>>,meta:array<string,int>} */
    public function list(TenantContext $t, array $q): array
    {
        $t->require('products.read');
        $allowed = ['search', 'category_id', 'type', 'active', 'barcode', 'stock_status', 'archived', 'sort', 'dir', 'page', 'per_page'];
        if ($extra = array_diff(array_keys($q), $allowed)) { throw ApiException::validation([(string) reset($extra) => ['Unknown filter.']]); }
        $f = [
            'search' => $this->str($q, 'search', 100),
            'category_id' => $this->uuid($q, 'category_id'),
            'type' => $this->oneOf($q, 'type', ['product', 'service']),
            'active' => isset($q['active']) ? $this->bool($q, 'active') : null,
            'barcode' => $this->str($q, 'barcode', 80),
            'stock_status' => $this->oneOf($q, 'stock_status', ['low', 'out', 'ok']),
            'archived' => isset($q['archived']) && $this->bool($q, 'archived'),
        ];
        if ($f['archived']) { $t->require('products.write'); }
        $sort = $this->oneOf($q, 'sort', ['name', 'created_at', 'selling_price', 'stock_quantity']) ?? 'name';
        $dir = $this->oneOf($q, 'dir', ['asc', 'desc']) ?? 'asc';
        $pg = Pager::fromQuery($q, 50);
        $r = $this->repo->products($t->businessId, $f, $t->outletIds, $sort, $dir, $pg->perPage, $pg->offset());
        $this->loadDetails($t->businessId, array_map(fn ($p) => (string) $p['id'], $r['rows']));
        return ['rows' => array_map(fn ($p) => $this->view($t, $p), $r['rows']), 'meta' => $pg->meta($r['total'])];
    }

    /** @return array<string,mixed> */
    public function get(TenantContext $t, string $id): array
    {
        $t->require('products.read');
        return $this->view($t, $this->find($t, $id));
    }

    /** @param array<string,mixed> $body @return array<string,mixed> */
    public function create(TenantContext $t, array $body, Request $req): array
    {
        $t->require('products.write');
        [$body, $details] = $this->splitDetails($body);
        $d = $this->parse($t, $body, true);
        $details = $this->checkDetails($details, (string) ($d['item_type'] ?? 'product'));
        $t->requireWithinLimit('products', $this->repo->countLiveProducts($t->businessId));
        $locationId = $this->openingLocation($t, $d['location_id']);
        $id = Uuid::v4();
        Db::transaction($this->pdo, function () use ($t, $d, $id, $locationId, $req, $details) {
            $this->assertCategory($t, $d['category_id']);
            $this->assertBarcodeFree($t, $d['barcode'], null);
            try {
                $this->repo->insertProduct($d + ['id' => $id, 'business_id' => $t->businessId]);
            } catch (\PDOException $e) {
                if ((int) ($e->errorInfo[1] ?? 0) === 1062) { throw ApiException::conflict('duplicate_barcode', 'Another item already uses this barcode.'); }
                throw $e;
            }
            if ($d['item_type'] === 'product' && $d['opening'] > 0) {
                $this->stock->applyDelta($t->businessId, $id, $locationId, $d['opening'], 'opening', 'product', $id, 'Opening stock', $t->userId);
            }
            if ($details !== null) { $this->saveDetails($t->businessId, $id, $details); }
        });
        $this->audit->log('product.create', $req, $t->userId, $t->businessId, 'product', $id, null, ['name' => $d['name'], 'item_type' => $d['item_type'], 'opening' => $d['opening']]);
        return $this->view($t, $this->find($t, $id));
    }

    /**
     * Stock is NOT editable here (use POST /stock/adjustments, which records who/why). The source's edit form overwrote stock silently.
     * @param array<string,mixed> $body @return array<string,mixed>
     */
    public function update(TenantContext $t, string $id, array $body, Request $req): array
    {
        $t->require('products.write');
        $before = $this->find($t, $id);
        [$body, $details] = $this->splitDetails($body);
        if (array_key_exists('stock_quantity', $body)) {
            throw ApiException::validation(['stock_quantity' => ['Use stock adjustments to change stock.']]);
        }
        $d = $this->parse($t, $body, false, (string) $before['item_type']);
        unset($d['opening'], $d['location_id']);
        $type = $d['item_type'] ?? $before['item_type'];
        $details = $this->checkDetails($details, (string) $type);
        if ($type !== $before['item_type']) {
            if ($type === 'service' && (int) $this->lockedStock($t, $id) !== 0) {
                throw ApiException::conflict('has_stock', 'Remove the remaining stock before converting this item to a service.');
            }
        }
        if ($type === 'service') { $d['barcode'] = null; $d['min_stock_level'] = 0; $d['reorder_level'] = 0; }
        if ($type === 'product' && $before['item_type'] === 'service' && !isset($d['reorder_level'])) { $d['reorder_level'] = ($d['min_stock_level'] ?? 0) ?: 5; }
        Db::transaction($this->pdo, function () use ($t, $id, $d, $details) {
            if ($details !== null) { $this->saveDetails($t->businessId, $id, $details); }
            if (array_key_exists('category_id', $d)) { $this->assertCategory($t, $d['category_id']); }
            if (array_key_exists('barcode', $d)) { $this->assertBarcodeFree($t, $d['barcode'], $id); }
            try {
                if ($d !== []) { $this->repo->updateProduct($t->businessId, $id, $d); }
            } catch (\PDOException $e) {
                if ((int) ($e->errorInfo[1] ?? 0) === 1062) { throw ApiException::conflict('duplicate_barcode', 'Another item already uses this barcode.'); }
                throw $e;
            }
        });
        $changed = array_intersect_key($before, $d);
        $this->audit->log('product.update', $req, $t->userId, $t->businessId, 'product', $id, $changed, array_map(fn ($v) => $v instanceof \LeenTrack\Core\Money ? (string) $v : $v, $d));
        return $this->view($t, $this->find($t, $id));
    }

    /**
     * Products are archived, never destroyed: stock history and (later) sales reference them. Archiving frees the barcode.
     */
    public function archive(TenantContext $t, string $id, Request $req): void
    {
        $t->require('products.write');
        $this->find($t, $id);
        $this->repo->setArchived($t->businessId, $id, true);
        $this->audit->log('product.archive', $req, $t->userId, $t->businessId, 'product', $id);
    }

    /** @return array<string,mixed> */
    public function restore(TenantContext $t, string $id, Request $req): array
    {
        $t->require('products.write');
        $p = $this->repo->product($t->businessId, $id, null, true) ?? throw ApiException::notFound();
        if ($p['archived_at'] === null) { throw ApiException::conflict('not_archived', 'This item is not archived.'); }
        $t->requireWithinLimit('products', $this->repo->countLiveProducts($t->businessId));
        if ($p['barcode'] !== null && $this->repo->productByBarcode($t->businessId, (string) $p['barcode'], $id)) {
            throw ApiException::conflict('duplicate_barcode', 'Another item now uses this barcode. Change it first.');
        }
        $this->repo->setArchived($t->businessId, $id, false);
        $this->audit->log('product.restore', $req, $t->userId, $t->businessId, 'product', $id);
        return $this->view($t, $this->find($t, $id));
    }

    /** CSV of live products (plan-gated like the source's reports export). Text cells are formula-injection-safe. */
    public function export(TenantContext $t): Response
    {
        $t->require('reports.read');
        $t->requireFeature('exportReports');
        $out = Csv::line(['name', 'sku', 'barcode', 'category', 'type', 'selling_price', 'cost_price', 'stock_quantity', 'min_stock_level', 'reorder_level', 'description', 'is_active']);
        foreach ($this->repo->exportRows($t->businessId, $t->outletIds) as $r) {
            $out .= Csv::line([
                Csv::safeText((string) $r['name']), Csv::safeText((string) ($r['sku'] ?? '')), (string) ($r['barcode'] ?? ''), Csv::safeText((string) ($r['category'] ?? '')),
                $r['item_type'], $r['selling_price'], $r['cost_price'], $r['item_type'] === 'service' ? 0 : (int) $r['stock'], (int) $r['min_stock_level'], (int) $r['reorder_level'],
                Csv::safeText((string) ($r['description'] ?? '')), $r['is_active'] ? 'true' : 'false',
            ]);
        }
        return Response::csv("\xEF\xBB\xBF" . $out, 'products-' . gmdate('Ymd') . '.csv');
    }

    // ------------------------------------------------------------------------------------------------------------
    /** @return array<string,mixed> */
    private function find(TenantContext $t, string $id): array
    {
        if (!Uuid::isValid($id)) { throw ApiException::notFound(); }
        return $this->repo->product($t->businessId, $id, $t->outletIds) ?? throw ApiException::notFound();
    }

    private function lockedStock(TenantContext $t, string $id): int
    {
        $st = $this->pdo->prepare('SELECT stock_quantity FROM products WHERE business_id = ? AND id = ?');
        $st->execute([$t->businessId, $id]);
        return (int) $st->fetchColumn();
    }

    private function assertCategory(TenantContext $t, ?string $categoryId): void
    {
        if ($categoryId !== null && $this->repo->category($t->businessId, $categoryId) === null) {
            throw ApiException::validation(['category_id' => ['Category not found.']]);
        }
    }

    private function assertBarcodeFree(TenantContext $t, ?string $barcode, ?string $exceptId): void
    {
        if ($barcode !== null && $this->repo->productByBarcode($t->businessId, $barcode, $exceptId) !== null) {
            throw ApiException::conflict('duplicate_barcode', 'Another item already uses this barcode.');
        }
    }

    /** Opening stock goes to the requested outlet, or the default outlet; a restricted member may only use their own outlets. */
    private function openingLocation(TenantContext $t, ?string $requested): string
    {
        $loc = $requested ?? $this->repo->defaultLocationId($t->businessId);
        if ($loc === null || !$this->repo->locationBelongs($t->businessId, $loc) || !$t->canAccessOutlet($loc)) {
            throw ApiException::validation(['location_id' => ['Choose an outlet you can use.']]);
        }
        return $loc;
    }

    /**
     * @param array<string,mixed> $body
     * @return array<string,mixed> for create: all fields; for update: only the fields present
     */
    private function parse(TenantContext $t, array $body, bool $create, string $currentType = 'product'): array
    {
        $v = new Validator($body);
        $v->only(['name', 'description', 'sku', 'barcode', 'category_id', 'item_type', 'selling_price', 'cost_price', 'stock_quantity', 'location_id', 'min_stock_level', 'reorder_level', 'image_url', 'is_active']);
        $d = [];
        $set = fn (string $k) => $create || $v->has($k);
        if ($set('name')) { $d['name'] = $v->string('name', 1, 200); }
        if ($set('description')) { $d['description'] = $v->string('description', 1, 1000, false); }
        if ($set('sku')) { $d['sku'] = $v->string('sku', 1, 80, false); }
        if ($set('barcode')) {
            $b = $v->string('barcode', 1, 80, false);
            if ($b !== null && !preg_match('/^[\x21-\x7E]{1,80}$/', $b)) { $v->addError('barcode', 'Use letters, digits and symbols without spaces.'); }
            $d['barcode'] = $b;
        }
        if ($set('category_id')) { $d['category_id'] = $v->uuid('category_id', false); }
        if ($set('item_type')) { $d['item_type'] = $v->enum('item_type', ['product', 'service'], false, 'product'); }
        if ($set('selling_price')) { $d['selling_price'] = $v->money('selling_price', true)?->toString(); }
        if ($set('cost_price')) { $d['cost_price'] = $v->money('cost_price', false, \LeenTrack\Core\Money::zero())?->toString(); }
        if ($set('min_stock_level')) { $d['min_stock_level'] = $v->int('min_stock_level', 0, self::MAX_QTY, false, 0); }
        if ($set('reorder_level')) { $d['reorder_level'] = $v->int('reorder_level', 0, self::MAX_QTY, false); }
        if ($set('image_url')) { $d['image_url'] = $v->url('image_url'); }
        if ($set('is_active')) { $d['is_active'] = $v->bool('is_active') ?? true; }
        $opening = 0;
        $locationId = null;
        if ($create) {
            $opening = $v->int('stock_quantity', 0, self::MAX_QTY, false, 0) ?? 0;
            $locationId = $v->uuid('location_id', false);
        } elseif ($v->has('location_id')) {
            $v->addError('location_id', 'Not applicable when editing.');
        }
        $v->done();

        $type = $d['item_type'] ?? ($create ? 'product' : $currentType);
        if ($create) {
            // same defaulting as the source form/CSV: reorder = given || min || 5; services carry no stock settings
            $d['reorder_level'] ??= null;
            if ($d['reorder_level'] === null || $d['reorder_level'] === 0) { $d['reorder_level'] = ($d['min_stock_level'] ?? 0) ?: 5; }
            $d['is_active'] ??= true;
        }
        if ($type === 'service') {
            if (array_key_exists('barcode', $d)) { $d['barcode'] = null; }
            if ($create) { $d['barcode'] = null; $d['min_stock_level'] = 0; $d['reorder_level'] = 0; $opening = 0; }
        }
        if ($create) {
            $d['opening'] = $opening;
            $d['location_id'] = $locationId;
            $d += ['description' => null, 'sku' => null, 'barcode' => null, 'category_id' => null, 'image_url' => null];
        }
        return $d;
    }

    /** @param array<string,mixed> $p @return array<string,mixed> */
    private function view(TenantContext $t, array $p): array
    {
        $service = $p['item_type'] === 'service';
        $stock = (int) $p['visible_stock'];
        $status = null;
        if (!$service) { $status = $stock <= 0 ? 'out' : ($stock <= (int) $p['reorder_level'] ? 'low' : 'ok'); }
        $out = [
            'id' => $p['id'], 'name' => $p['name'], 'description' => $p['description'], 'sku' => $p['sku'], 'barcode' => $p['barcode'],
            'category_id' => $p['category_id'], 'item_type' => $p['item_type'], 'selling_price' => $p['selling_price'],
            'stock_quantity' => $service ? 0 : $stock, 'stock_status' => $status, 'min_stock_level' => (int) $p['min_stock_level'], 'reorder_level' => (int) $p['reorder_level'],
            'image_url' => $p['image_url'], 'is_active' => (bool) $p['is_active'], 'archived' => $p['archived_at'] !== null,
            'created_at' => $p['created_at'], 'updated_at' => $p['updated_at'],
            'details' => $this->detailsView($t->businessId, (string) $p['id']),
        ];
        if ($t->can('products.cost.read')) { $out['cost_price'] = $p['cost_price']; }     // cashiers never see what goods cost
        return $out;
    }

    /** @param array<string,mixed> $q */
    private function str(array $q, string $k, int $max): ?string
    {
        if (!isset($q[$k])) { return null; }
        if (!is_string($q[$k]) || mb_strlen($q[$k]) > $max || $q[$k] === '') { throw ApiException::validation([$k => ["Must be text up to $max characters."]]); }
        return $q[$k];
    }

    /** @param array<string,mixed> $q */
    private function uuid(array $q, string $k): ?string
    {
        if (!isset($q[$k])) { return null; }
        if (!is_string($q[$k]) || !Uuid::isValid($q[$k])) { throw ApiException::validation([$k => ['Must be a valid id.']]); }
        return $q[$k];
    }

    /** @param array<string,mixed> $q @param list<string> $allowed */
    private function oneOf(array $q, string $k, array $allowed): ?string
    {
        if (!isset($q[$k])) { return null; }
        if (!is_string($q[$k]) || !in_array($q[$k], $allowed, true)) { throw ApiException::validation([$k => ['Must be one of: ' . implode(', ', $allowed) . '.']]); }
        return $q[$k];
    }

    /** @param array<string,mixed> $q */
    private function bool(array $q, string $k): bool
    {
        if (!in_array($q[$k] ?? null, ['0', '1', 'true', 'false'], true)) { throw ApiException::validation([$k => ['Must be true or false.']]); }
        return in_array($q[$k], ['1', 'true'], true);
    }

    // ============================================================================================ trade details (expiry, batch, duration, rate)
    private const DETAIL_KEYS = ['expiry_date', 'batch_no', 'duration_minutes', 'rate_unit'];

    /** @param array<string,mixed> $body @return array{0:array<string,mixed>,1:mixed} body without `details`, and the raw details (null = not sent) */
    private function splitDetails(array $body): array
    {
        $raw = $body['details'] ?? null;
        $sent = array_key_exists('details', $body);
        unset($body['details']);
        return [$body, $sent ? ($raw ?? []) : null];
    }

    /**
     * Validates the details that were sent. Returns the provided keys only (null value = clear it), or null when none were sent.
     * Expiry and batch belong to products; duration and rate belong to services.
     * @return array<string,mixed>|null
     */
    private function checkDetails(mixed $raw, string $type): ?array
    {
        if ($raw === null) { return null; }
        if (!is_array($raw) || ($raw !== [] && array_is_list($raw))) { throw ApiException::validation(['details' => ['Send details as an object such as {"expiry_date":"2027-03-01"}.']]); }
        $v = new Validator($raw);
        $v->only(self::DETAIL_KEYS);
        $out = [];
        foreach (self::DETAIL_KEYS as $k) {
            if (!array_key_exists($k, $raw)) { continue; }
            $val = $raw[$k];
            if ($val === null || $val === '') { $out[$k] = null; continue; }
            $out[$k] = match ($k) {
                'expiry_date' => $this->detailDate($v, $val),
                'batch_no' => $v->string('batch_no', 1, 60, false),
                'duration_minutes' => $v->int('duration_minutes', 5, 1440, false),
                'rate_unit' => $v->enum('rate_unit', ['fixed', 'hour', 'day'], false),
            };
            if ($type === 'service' && in_array($k, ['expiry_date', 'batch_no'], true)) { $v->addError($k, 'Expiry and batch apply to products, not services.'); }
            if ($type === 'product' && in_array($k, ['duration_minutes', 'rate_unit'], true)) { $v->addError($k, 'Duration and rate apply to services, not products.'); }
        }
        try {
            $v->done();
        } catch (ApiException $e) {
            throw ApiException::validation(array_combine(array_map(fn ($k) => "details.$k", array_keys($e->fields ?? [])), array_values($e->fields ?? [])) ?: ['details' => ['Invalid details.']]);
        }
        return $out;
    }

    private function detailDate(Validator $v, mixed $val): ?string
    {
        if (!is_string($val) || !preg_match('/^(\d{4})-(\d{2})-(\d{2})$/', $val, $m) || !checkdate((int) $m[2], (int) $m[3], (int) $m[1]) || (int) $m[1] < 2000 || (int) $m[1] > 2100) {
            $v->addError('expiry_date', 'Must be a date as YYYY-MM-DD.');
            return null;
        }
        return $val;
    }

    /** @param array<string,mixed> $provided */
    private function saveDetails(string $bid, string $productId, array $provided): void
    {
        $st = $this->pdo->prepare('SELECT expiry_date, batch_no, duration_minutes, rate_unit FROM product_details WHERE business_id = ? AND product_id = ? FOR UPDATE');
        $st->execute([$bid, $productId]);
        $now = array_merge(array_fill_keys(self::DETAIL_KEYS, null), $st->fetch() ?: []);
        $merged = array_merge($now, $provided);
        unset($this->detailsCache[$productId]);
        if (array_filter($merged, fn ($x) => $x !== null) === []) {
            $this->pdo->prepare('DELETE FROM product_details WHERE business_id = ? AND product_id = ?')->execute([$bid, $productId]);
            return;
        }
        $this->pdo->prepare('INSERT INTO product_details (product_id, business_id, expiry_date, batch_no, duration_minutes, rate_unit) VALUES (?,?,?,?,?,?)
            ON DUPLICATE KEY UPDATE expiry_date = VALUES(expiry_date), batch_no = VALUES(batch_no), duration_minutes = VALUES(duration_minutes), rate_unit = VALUES(rate_unit)')
            ->execute([$productId, $bid, $merged['expiry_date'], $merged['batch_no'], $merged['duration_minutes'], $merged['rate_unit']]);
    }

    /** @param list<string> $ids */
    private function loadDetails(string $bid, array $ids): void
    {
        $ids = array_values(array_filter($ids, fn ($i) => !array_key_exists($i, $this->detailsCache)));
        if ($ids === []) { return; }
        $st = $this->pdo->prepare('SELECT product_id, expiry_date, batch_no, duration_minutes, rate_unit FROM product_details WHERE business_id = ? AND product_id IN (' . implode(',', array_fill(0, count($ids), '?')) . ')');
        $st->execute([$bid, ...$ids]);
        foreach ($ids as $i) { $this->detailsCache[$i] = []; }
        foreach ($st->fetchAll() as $r) { $this->detailsCache[(string) $r['product_id']] = $r; }
    }

    /** @return array<string,mixed> */
    private function detailsView(string $bid, string $id): array
    {
        $this->loadDetails($bid, [$id]);
        $r = $this->detailsCache[$id] ?? [];
        return ['expiry_date' => $r['expiry_date'] ?? null, 'batch_no' => $r['batch_no'] ?? null,
            'duration_minutes' => isset($r['duration_minutes']) ? (int) $r['duration_minutes'] : null, 'rate_unit' => $r['rate_unit'] ?? null];
    }

    /**
     * Items in stock that have expired or expire within [days] days (pharmacy). Items with nothing left are not a worry, archived ones are gone.
     * @param array<string,mixed> $q @return array{rows:list<array<string,mixed>>,meta:array<string,int>}
     */
    public function expiring(TenantContext $t, array $q): array
    {
        $t->require('products.read');
        if ($extra = array_diff(array_keys($q), ['days'])) { throw ApiException::validation([(string) reset($extra) => ['Unknown filter.']]); }
        $days = 90;
        if (isset($q['days'])) {
            if (!is_string($q['days']) || !ctype_digit($q['days']) || (int) $q['days'] < 1 || (int) $q['days'] > 730) { throw ApiException::validation(['days' => ['Use a whole number of days from 1 to 730.']]); }
            $days = (int) $q['days'];
        }
        $tzq = $this->pdo->prepare('SELECT timezone FROM locations WHERE business_id = ? AND is_default = 1 LIMIT 1');
        $tzq->execute([$t->businessId]);
        $today = \LeenTrack\Core\Clock::now()->setTimezone(new \DateTimeZone((string) ($tzq->fetchColumn() ?: 'Africa/Lagos')))->format('Y-m-d');
        $limit = (new \DateTimeImmutable($today))->modify("+$days days")->format('Y-m-d');
        $st = $this->pdo->prepare("SELECT p.id, p.name, p.stock_quantity, d.batch_no, d.expiry_date FROM product_details d JOIN products p ON p.id = d.product_id
            WHERE d.business_id = ? AND d.expiry_date IS NOT NULL AND d.expiry_date <= ? AND p.archived_at IS NULL AND p.is_active = 1 AND p.item_type = 'product' AND p.stock_quantity > 0
            ORDER BY d.expiry_date, p.name LIMIT 200");
        $st->execute([$t->businessId, $limit]);
        $rows = [];
        $expired = 0;
        foreach ($st->fetchAll() as $r) {
            $left = (int) (new \DateTimeImmutable($today))->diff(new \DateTimeImmutable((string) $r['expiry_date']))->format('%r%a');
            if ($left < 0) { $expired++; }
            $rows[] = ['id' => $r['id'], 'name' => $r['name'], 'batch_no' => $r['batch_no'], 'expiry_date' => $r['expiry_date'], 'days_left' => $left, 'stock_quantity' => (int) $r['stock_quantity'], 'status' => $left < 0 ? 'expired' : 'soon'];
        }
        return ['rows' => $rows, 'meta' => ['days' => $days, 'expired' => $expired, 'soon' => count($rows) - $expired]];
    }
}
