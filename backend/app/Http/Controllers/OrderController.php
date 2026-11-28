<?php
declare(strict_types=1);

namespace LeenTrack\Http\Controllers;

use LeenTrack\Core\Request;
use LeenTrack\Core\Response;
use LeenTrack\Services\OrderService;

/** Tailoring pack: measurements and work orders (docs/05 §tailoring). Thin: every rule lives in OrderService. */
final class OrderController
{
    public function __construct(private readonly OrderService $orders)
    {
    }

    public function measurementIndex(Request $r): Response { $x = $this->orders->measurements($r->tenant(), $r->query); return Response::ok($x['rows'], $x['meta']); }
    public function measurementCreate(Request $r): Response { return Response::ok($this->orders->createMeasurement($r->tenant(), $r->json(), $r), [], 201); }
    public function measurementUpdate(Request $r): Response { return Response::ok($this->orders->updateMeasurement($r->tenant(), (string) $r->params['id'], $r->json(), $r)); }
    public function measurementDelete(Request $r): Response { $this->orders->deleteMeasurement($r->tenant(), (string) $r->params['id'], $r); return Response::ok(['deleted' => true]); }

    public function index(Request $r): Response { $x = $this->orders->orders($r->tenant(), $r->query); return Response::ok($x['rows'], $x['meta']); }
    public function summary(Request $r): Response { return Response::ok($this->orders->summary($r->tenant())); }
    public function show(Request $r): Response { return Response::ok($this->orders->order($r->tenant(), (string) $r->params['id'])); }
    public function create(Request $r): Response
    {
        $x = $this->orders->createOrder($r->tenant(), $r->json(), $r->header('idempotency-key'), $r);
        return Response::ok($x['order'], ['replayed' => $x['replayed']], $x['replayed'] ? 200 : 201);
    }
    public function update(Request $r): Response { return Response::ok($this->orders->updateOrder($r->tenant(), (string) $r->params['id'], $r->json(), $r)); }
    public function stage(Request $r): Response { return Response::ok($this->orders->setStage($r->tenant(), (string) $r->params['id'], $r->json(), $r)); }
    public function pay(Request $r): Response
    {
        $x = $this->orders->pay($r->tenant(), (string) $r->params['id'], $r->json(), $r->header('idempotency-key'), $r);
        return Response::ok($x['order'], ['replayed' => $x['replayed']], $x['replayed'] ? 200 : 201);
    }
    public function cancel(Request $r): Response { return Response::ok($this->orders->cancel($r->tenant(), (string) $r->params['id'], $r->json(), $r)); }
}
