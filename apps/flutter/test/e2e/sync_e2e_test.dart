@Tags(['e2e'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:leentrack/auth/auth_service.dart';
import 'package:leentrack/auth/authenticated_client.dart';
import 'package:leentrack/auth/token_store.dart';
import 'package:leentrack/core/money.dart';
import 'package:leentrack/data/local_db.dart';
import 'package:leentrack/features/pos/cart.dart';
import 'package:leentrack/features/pos/pos_service.dart';
import 'package:leentrack/network/api_client.dart';
import 'package:leentrack/network/api_exception.dart';
import 'package:leentrack/sync/sync_api.dart';
import 'package:leentrack/sync/sync_engine.dart';
import 'package:uuid/uuid.dart';

/// Runs the REAL Dart client code against the REAL PHP API + MySQL started by tools/e2e/run.sh.
/// Skipped unless LT_E2E_URL is set, so a normal `flutter test` never needs a server.
void main() {
  final url = Platform.environment['LT_E2E_URL'];
  if (url == null) {
    test('e2e skipped (set LT_E2E_URL, or run tools/e2e/run.sh)', () {}, skip: 'needs a running API');
    return;
  }

  const uuid = Uuid();
  late AuthenticatedClient owner;
  late AuthService auth;
  late LocalDb db;
  late SyncEngine engine;
  late PosService pos;
  var now = DateTime.now().toUtc();
  late String bid, locationId, pA, pB;

  Future<Map<String, dynamic>> data(Future<ApiResult> f) async => ((await f).data as Map).cast<String, dynamic>();

  setUpAll(() async {
    final api = ApiClient(baseUrl: url);
    final email = 'e2e-${uuid.v4().substring(0, 8)}@example.test';
    await api.post('/auth/register', body: {'email': email, 'password': 'Correct-Horse-9', 'full_name': 'E2E Owner', 'business_name': 'E2E Shop', 'business_type': 'retail', 'currency': 'NGN'});
    final store = MemoryTokenStore();
    owner = AuthenticatedClient(api: api, store: store);
    auth = AuthService(client: owner, store: store, deviceId: 'e2e-device-1');
    final s = await auth.login(email, 'Correct-Horse-9');
    bid = s.memberships.first.businessId;
    await auth.selectBusiness(bid);
    pA = (await data(owner.post('/products', body: {'name': 'Soap', 'selling_price': '100.00', 'cost_price': '60.00', 'stock_quantity': 5})))['id'] as String;
    pB = (await data(owner.post('/products', body: {'name': 'Rice', 'selling_price': '250.50', 'cost_price': '200.00', 'stock_quantity': 1})))['id'] as String;
    db = LocalDb.memory();
    final sync = HttpSyncApi(owner);
    engine = SyncEngine(db: db, api: sync, deviceId: 'e2e-device-1', clock: () => now);
    pos = PosService(db: db, newId: () => uuid.v4(), clock: () => now);
  });

  Cart cartFor(Map<String, Object?> p, int q) {
    final settings = CartSettings.fromSettings(db.metaJson('settings'));
    final c = Cart(settings);
    expect(c.add(productId: p['id'] as String, name: p['name'] as String, unitPrice: p['selling_price'] as int, tracksStock: p['item_type'] == 'product', available: db.available(p['id'] as String, locationId), quantity: q), isNull);
    return c;
  }

  Future<List<Map<String, dynamic>>> serverSales() async {
    final r = await owner.get('/sales', query: {'per_page': 100});
    return (r.data as List).cast<Map<String, dynamic>>();
  }

  test('first sync downloads the catalogue, locations, stock and settings', () async {
    final r = await engine.run();
    expect(r.failure, isNull);
    expect(db.products().map((p) => p['name']), containsAll(['Soap', 'Rice']));
    expect(db.product(pA)!['selling_price'], 10000);
    expect(db.product(pB)!['selling_price'], 25050);
    locationId = db.locations().firstWhere((l) => l['is_default'] == 1)['id'] as String;
    expect(db.available(pA, locationId), 5);
    expect(db.available(pB, locationId), 1);
    expect(db.metaJson('settings')['currency'], 'NGN');
    expect(db.product(pA)!['cost_price'], 6000, reason: 'the owner may read costs');
  });

  test('an offline sale and a new customer reach the server once, with the total the till quoted', () async {
    final cust = pos.createCustomer(name: 'Ada Obi', phone: '08031234567');
    final c = cartFor(db.product(pA)!, 2)..customerId = cust;
    final sale = pos.checkout(c, locationId: locationId, credit: false, method: 'cash', amount: 20000);
    expect(sale.total, 20000);
    expect(db.available(pA, locationId), 3, reason: 'promised locally before the server knows');
    final r = await engine.run();
    expect(r.applied, 2);
    expect(r.failure, isNull);
    expect(db.outbox(), isEmpty);
    expect(db.available(pA, locationId), 3, reason: 'after the pull the server number says the same');
    expect(db.customers().single['local_only'], 0);
    final sales = await serverSales();
    expect(sales.length, 1);
    expect('${sales.single['total_amount'] ?? sales.single['total']}', startsWith('200'));
  });


  test('replaying the same operation id after a crash is answered as a duplicate and does not sell twice', () async {
    final c = cartFor(db.product(pA)!, 1);
    final sale = pos.checkout(c, locationId: locationId, credit: false, method: 'cash', amount: 10000);
    final op = Map<String, Object?>.from(db.outbox().single);
    await engine.run();
    final before = (await serverSales()).length;
    db.raw.execute('INSERT OR REPLACE INTO outbox (id, type, payload, summary, client_created_at) VALUES (?,?,?,?,?)', [op['id'], op['type'], op['payload'], op['summary'], op['client_created_at']]);
    expect(sale.operationId, op['id']);
    final r = await engine.run();
    expect(r.applied, 1, reason: 'the server says applied (duplicate)');
    expect((await serverSales()).length, before);
  });

  test('two tills sell the last unit: the offline sale is still recorded (owner decision G-78), stock goes to -1, nothing waits for a manager', () async {
    await engine.run(); // device sees Rice = 1
    final other = await data(owner.post('/sales', body: {
      'client_operation_id': uuid.v4(),
      'outlet_id': locationId,
      'items': [{'product_id': pB, 'quantity': 1}],
      'payment': {'mode': 'full', 'method': 'cash', 'amount': '250.50'},
    }));
    expect(other['id'], isNotNull);
    final before = (await serverSales()).length;
    final c = cartFor(db.product(pB)!, 1); // this device still believes there is one
    pos.checkout(c, locationId: locationId, credit: false, method: 'cash', amount: 25050);
    final r = await engine.run();
    expect(r.applied, 1);
    expect(r.conflicts, 0);
    expect(db.outbox(), isEmpty);
    expect((await serverSales()).length, before + 1);
    expect(db.available(pB, locationId), -1, reason: 'the pull shows the real, negative shelf count');
    // a manager counts the shelf and corrects it
    await owner.post('/stock/adjustments', body: {'product_id': pB, 'location_id': locationId, 'delta': 1, 'reason': 'correction'});
    await engine.run();
    expect(db.available(pB, locationId), 0);
  });

  test('price rose after the quote and the cash no longer covers it: held, accept-prices refuses without destroying it, a manager discards, the device drops it', () async {
    await engine.run();
    final c = cartFor(db.product(pA)!, 1);
    pos.checkout(c, locationId: locationId, credit: false, method: 'cash', amount: 10000); // exactly the quoted 100.00
    final before = (await serverSales()).length;
    await owner.send('PATCH', '/products/$pA', body: {'selling_price': '120.00'});
    final r = await engine.run();
    expect(r.conflicts, 1);
    final op = db.outbox().single;
    expect(op['code'], 'price_changed');
    expect((await serverSales()).length, before);
    final inbox = await owner.get('/sync/operations', query: {'status': 'conflict'});
    expect((inbox.data as List).cast<Map<String, dynamic>>().where((o) => o['id'] == op['id']), isNotEmpty, reason: 'the manager sees it in the server inbox');
    await expectLater(owner.post('/sync/operations/${op['id']}/accept-prices'), throwsA(predicate((e) => e.toString().contains('payment_short'))));
    final still = await owner.get('/sync/operations', query: {'status': 'conflict'});
    expect((still.data as List).cast<Map<String, dynamic>>().where((o) => o['id'] == op['id']), isNotEmpty, reason: 'still held, not turned into a rejection');
    await owner.post('/sync/operations/${op['id']}/discard', body: {'reason': 'Customer paid the old price'});
    now = now.add(const Duration(minutes: 2));
    await engine.run();
    expect(db.outbox(), isEmpty, reason: 'a discarded operation is removed from the device');
    expect((await serverSales()).length, before);
  });

  test('price rose but the customer handed over enough: a manager accepts the new price and the sale is recorded once', () async {
    await engine.run();
    final c = cartFor(db.product(pA)!, 1);
    pos.checkout(c, locationId: locationId, credit: false, method: 'cash', amount: 20000);
    final before = (await serverSales()).length;
    await owner.send('PATCH', '/products/$pA', body: {'selling_price': '130.00'});
    final r = await engine.run();
    expect(r.conflicts, 1);
    final op = db.outbox().single;
    await owner.post('/sync/operations/${op['id']}/accept-prices');
    expect((await serverSales()).length, before + 1);
    now = now.add(const Duration(minutes: 2));
    await engine.run();
    expect(db.outbox(), isEmpty);
    expect((await serverSales()).length, before + 1, reason: 'the device retry did not sell it a second time');
    expect(db.product(pA)!['selling_price'], 13000);
  });

  test('credit, repayment (retry-safe), expenses, reports and dashboard work end to end with the fields the screens read', () async {
    final cust = await data(owner.post('/customers', body: {'name': 'Debtor One'}));
    final sale = await data(owner.post('/sales', body: {
      'client_operation_id': uuid.v4(),
      'outlet_id': locationId,
      'customer_id': cust['id'],
      'items': [{'product_id': pA, 'quantity': 1}],   // earlier tests used up most of the stock; the online till refuses to oversell
      'payment': {'mode': 'credit', 'method': 'cash', 'amount': '10'},
    }));
    final credit = await owner.get('/credit', query: {'per_page': 100});
    final debtor = (credit.data as List).cast<Map<String, dynamic>>().firstWhere((c) => c['id'] == cust['id']);
    final debt = (debtor['sales'] as List).cast<Map<String, dynamic>>().single;
    expect(debt['id'], sale['id']);
    for (final k in ['receipt_number', 'total_amount', 'balance_due', 'days_old']) {
      expect(debt.containsKey(k), isTrue, reason: 'the credit screen reads $k');
    }
    expect(credit.meta['summary'], contains('total_owed'));
    final before = Cents.parse('${debt['balance_due']}');

    final opId = uuid.v4();
    final body = {'amount': '50.00', 'method': 'cash', 'client_operation_id': opId};
    await owner.post('/sales/${sale['id']}/repayments', body: body);
    await owner.post('/sales/${sale['id']}/repayments', body: body); // the same press sent twice
    final after = ((await owner.get('/credit')).data as List).cast<Map<String, dynamic>>().firstWhere((c) => c['id'] == cust['id']);
    expect(Cents.parse('${(after['sales'] as List).single['balance_due']}'), before - 5000, reason: 'one repayment, not two');

    final exp = await data(owner.post('/expenses', body: {'description': 'Diesel', 'amount': '1500.50', 'expense_date': DateTime.now().toIso8601String().substring(0, 10)}));
    final list = await owner.get('/expenses', query: {'per_page': 100});
    expect((list.data as List).cast<Map<String, dynamic>>().where((e) => e['id'] == exp['id']), isNotEmpty);
    expect(list.meta['summary'], allOf(contains('total'), contains('count')));
    await owner.send('DELETE', '/expenses/${exp['id']}');
    expect(((await owner.get('/expenses')).data as List).cast<Map<String, dynamic>>().where((e) => e['id'] == exp['id']), isEmpty);

    final reports = ((await owner.get('/reports')).data as List).cast<Map<String, dynamic>>();
    expect(reports.map((r) => r['key']), containsAll(['sales', 'credit', 'expenses']));
    for (final r in reports.where((r) => r['allowed'] == true)) {
      final res = await owner.get('/reports/${r['key']}', query: {'per_page': 100, if (r['timed'] == true) 'period': 'month'});
      expect(res.data, isA<List>(), reason: '${r['key']} returns rows');
      expect(res.meta['columns'], isA<List>(), reason: '${r['key']} names its columns');
    }

    final dash = (await owner.get('/dashboard')).data as Map;
    expect((dash['metrics'] as Map).keys, containsAll(['revenue_billed', 'revenue_collected', 'expenses', 'gross_profit', 'net_profit', 'transactions']));
  });

  test('purchasing: supplier, order, place, receive (stock arrives once even if sent twice), pay, and the device sees the new stock', () async {
    final sup = await data(owner.post('/suppliers', body: {'name': 'Acme Ltd', 'phone': '0803'}));
    final po = await data(owner.post('/purchase-orders', body: {
      'supplier_id': sup['id'],
      'items': [{'product_id': pA, 'quantity': 10, 'unit_cost': '55.00'}],
    }));
    expect(po['status'], 'draft');
    await owner.post('/purchase-orders/${po['id']}/order');
    final detail = await data(owner.get('/purchase-orders/${po['id']}'));
    final item = (detail['items'] as List).cast<Map<String, dynamic>>().single;
    for (final k in ['id', 'product_name', 'quantity_ordered', 'quantity_received', 'outstanding', 'line_total']) {
      expect(item.containsKey(k), isTrue, reason: 'the order screen reads $k');
    }
    for (final k in ['order_number', 'status', 'supplier_name', 'outlet_name', 'total_cost', 'received_value', 'paid', 'balance_due']) {
      expect(detail.containsKey(k), isTrue, reason: 'the order screen reads $k');
    }
    await engine.run();
    final before = db.available(pA, locationId);
    final body = {'client_operation_id': uuid.v4(), 'items': [{'item_id': item['id'], 'quantity': 4}]};
    await owner.post('/purchase-orders/${po['id']}/receive', body: body);
    await owner.post('/purchase-orders/${po['id']}/receive', body: body); // the same press sent twice
    await engine.run();
    expect(db.available(pA, locationId), before + 4, reason: 'four units arrived once, not eight');
    final after = await data(owner.get('/purchase-orders/${po['id']}'));
    expect(after['status'], 'partially_received');
    expect(Cents.parse('${after['balance_due']}'), 22000, reason: '4 x 55.00 received, nothing paid yet');
    final payOp = uuid.v4();
    final pay = {'amount': '100.00', 'method': 'cash', 'client_operation_id': payOp};
    await owner.post('/purchase-orders/${po['id']}/payments', body: pay);
    await owner.post('/purchase-orders/${po['id']}/payments', body: pay);
    expect(Cents.parse('${(await data(owner.get('/purchase-orders/${po['id']}')))['balance_due']}'), 12000, reason: 'one payment of 100.00');
    final sups = ((await owner.get('/suppliers')).data as List).cast<Map<String, dynamic>>().firstWhere((s) => s['id'] == sup['id']);
    expect(Cents.parse('${sups['balance_owed']}'), 12000);
  });

  test('voiding a sale restores the stock the device sees, refuses a second void, and a plan without staff explains itself', () async {
    await engine.run();
    final before = db.available(pB, locationId);
    await owner.post('/stock/adjustments', body: {'product_id': pB, 'location_id': locationId, 'delta': 3, 'reason': 'found'});
    final sale = await data(owner.post('/sales', body: {
      'client_operation_id': uuid.v4(),
      'outlet_id': locationId,
      'items': [{'product_id': pB, 'quantity': 2}],
      'payment': {'mode': 'full', 'method': 'cash', 'amount': '501.00'},
    }));
    final detail = await data(owner.get('/sales/${sale['id']}'));
    for (final k in ['receipt_number', 'status', 'cashier_name', 'outlet_name', 'items', 'subtotal', 'total_amount', 'paid_so_far', 'balance_due', 'voided_at', 'void_reason']) {
      expect(detail.containsKey(k), isTrue, reason: 'the sale page reads $k');
    }
    expect((detail['items'] as List).first, allOf(contains('name'), contains('quantity'), contains('unit_price'), contains('total_price')));
    await engine.run();
    expect(db.available(pB, locationId), before + 3 - 2);
    final v = await data(owner.post('/sales/${sale['id']}/void', body: {'reason': 'Customer returned goods'}));
    expect(Cents.parse('${v['refund_due']}'), 50100);
    await engine.run();
    expect(db.available(pB, locationId), before + 3, reason: 'the two units are back on the shelf');
    await expectLater(owner.post('/sales/${sale['id']}/void', body: {'reason': 'again'}), throwsA(isA<ApiException>().having((e) => e.status, 'status', 409)));
    expect(db.available(pB, locationId), before + 3, reason: 'a second void changed nothing');
    // free plan: the server's own message is what the Staff screen shows
    await expectLater(owner.post('/staff', body: {'name': 'Cashier One', 'email': 'c1@example.test', 'role': 'cashier'}), throwsA(isA<ApiException>().having((e) => e.code, 'code', 'feature_not_in_plan').having((e) => e.message, 'message', isNotEmpty)));
    expect(((await owner.get('/staff')).data as List).single['role'], 'owner', reason: 'the team list itself is readable');
  });

  test('settings: a new tax rate and loyalty settings reach the till through sync and change its totals; alerts, password and sessions behave', () async {
    await engine.run();
    expect(CartSettings.fromSettings(db.metaJson('settings')).taxRateBp, 0);
    final biz = await data(owner.get('/businesses/$bid'));
    for (final k in ['id', 'name', 'currency', 'tax_rate', 'effective_plan']) {
      expect(biz.containsKey(k), isTrue, reason: 'the settings screen reads $k');
    }
    await owner.send('PATCH', '/businesses/$bid', body: {'name': '${biz['name']}', 'tax_rate': '7.5'});
    final loy = await data(owner.get('/businesses/$bid/loyalty-settings'));
    expect(loy.keys, containsAll(['enabled', 'spend_per_point', 'point_value']));
    await owner.send('PUT', '/businesses/$bid/loyalty-settings', body: {'enabled': true, 'spend_per_point': '100.00', 'point_value': '1.00'});
    await engine.run();
    final cs = CartSettings.fromSettings(db.metaJson('settings'));
    expect(cs.taxRateBp, 750, reason: 'the pull delivered the new tax rate');
    expect((cs.loyaltyEnabled, cs.pointValue), (true, 100));
    final cart = Cart(cs)..add(productId: pA, name: 'Soap', unitPrice: 10000, tracksStock: false, available: 0);
    expect(cart.total, 10750, reason: '100.00 + 7.5% tax');

    final alert = await data(owner.get('/businesses/$bid/alert-settings'));
    expect(alert.keys, containsAll(['enabled', 'email', 'default_email', 'frequency']));
    await owner.send('PUT', '/businesses/$bid/alert-settings', body: {'enabled': true, 'frequency': 'hourly', 'email': alert['default_email']});
    await expectLater(owner.send('PUT', '/businesses/$bid/alert-settings', body: {'enabled': true, 'frequency': 'hourly', 'email': null}), throwsA(isA<ApiException>().having((e) => e.status, 'status', 422)), reason: 'enabling alerts needs a spelled-out address (the screen pre-fills it)');
    expect((await data(owner.get('/businesses/$bid/alert-settings')))['frequency'], 'hourly');

    final sessions = ((await owner.get('/me/sessions')).data as List).cast<Map<String, dynamic>>();
    expect(sessions.where((x) => x['current'] == true), hasLength(1), reason: 'exactly one session is marked as this device');
    await expectLater(owner.post('/me/change-password', body: {'current_password': 'definitely-wrong', 'new_password': 'Another-Good-Pass-88'}), throwsA(isA<ApiException>().having((e) => e.message, 'message', isNotEmpty)));
  });

  test('paid plan: a second outlet, a transfer with a shortfall, per-outlet stock on the device, selling from the branch, and staff', () async {
    final cmd = Platform.environment['LT_E2E_MYSQL'];
    if (cmd == null) {
      markTestSkipped('LT_E2E_MYSQL not set (run through tools/e2e/run.sh)');
      return;
    }
    final parts = cmd.split(' ').where((x) => x.isNotEmpty).toList();
    final r = await Process.run(parts.first, [...parts.skip(1), '-e', "UPDATE businesses SET plan='growth', plan_status='active', plan_expiry='2035-01-01' WHERE id='$bid'"]);
    expect(r.exitCode, 0, reason: '${r.stderr}');

    final branch = await data(owner.post('/locations', body: {'name': 'Lekki'}));
    await owner.post('/stock/adjustments', body: {'product_id': pB, 'location_id': locationId, 'delta': 6, 'reason': 'found'});
    await engine.run();
    expect(db.locations().map((l) => l['name']), containsAll(['Main', 'Lekki']));
    final mainBefore = db.available(pB, locationId);
    expect(db.available(pB, branch['id'] as String), 0);

    final tr = await data(owner.post('/transfers', body: {
      'from_location_id': locationId,
      'to_location_id': branch['id'],
      'items': [{'product_id': pB, 'quantity': 3}],
    }));
    for (final k in ['transfer_number', 'status', 'from_name', 'to_name', 'items', 'variance_units']) {
      expect(tr.containsKey(k), isTrue, reason: 'the transfer page reads $k');
    }
    final item = (tr['items'] as List).cast<Map<String, dynamic>>().single;
    final dOp = {'client_operation_id': uuid.v4()};
    await owner.post('/transfers/${tr['id']}/dispatch', body: dOp);
    await owner.post('/transfers/${tr['id']}/dispatch', body: dOp); // pressed twice
    await engine.run();
    expect(db.available(pB, locationId), mainBefore - 3, reason: 'three units left the main outlet once');
    expect(db.available(pB, branch['id'] as String), 0, reason: 'nothing has arrived yet');

    final rOp = {'client_operation_id': uuid.v4(), 'items': [{'item_id': item['id'], 'quantity': 2}]};
    await owner.post('/transfers/${tr['id']}/receive', body: rOp);
    await owner.post('/transfers/${tr['id']}/receive', body: rOp);
    final done = await data(owner.get('/transfers/${tr['id']}'));
    expect(done['status'], 'completed');
    expect(done['variance_units'], isNot(0), reason: 'one unit went missing and that is recorded, not hidden');
    await engine.run();
    expect(db.available(pB, branch['id'] as String), 2, reason: 'two arrived, once');

    // sell from the branch on this device: the server takes it from the branch, not the main outlet
    final c = Cart(CartSettings.fromSettings(db.metaJson('settings')));
    final p = db.product(pB)!;
    expect(c.add(productId: pB, name: p['name'] as String, unitPrice: p['selling_price'] as int, tracksStock: true, available: db.available(pB, branch['id'] as String)), isNull);
    pos.checkout(c, locationId: branch['id'] as String, credit: false, method: 'cash', amount: c.total);
    final rr = await engine.run();
    expect(rr.applied, 1, reason: '${rr.failure}');
    expect(db.available(pB, branch['id'] as String), 1);
    expect(db.available(pB, locationId), mainBefore - 3, reason: 'the main outlet was not touched by the branch sale');

    // staff, now that the plan allows it: the same requests the Staff screen sends
    final inv = await data(owner.post('/staff', body: {'name': 'Cashier One', 'email': 'c1-${uuid.v4().substring(0, 6)}@example.test', 'role': 'cashier'}));
    expect(inv['status'], 'invited');
    final up = await data(owner.send('PATCH', '/staff/${inv['id']}', body: {'role': 'manager'}));
    expect(up['role'], 'manager');
    await owner.post('/staff/${inv['id']}/resend-invite');
    await owner.send('DELETE', '/staff/${inv['id']}');
    expect(((await owner.get('/staff')).data as List).cast<Map<String, dynamic>>().where((s) => s['id'] == inv['id'] && s['status'] != 'removed'), isEmpty);
  });

  test('product form: the exact bodies the app sends are accepted; stock changes only by adjustment; archive and business type work', () async {
    await engine.run();
    final cat = await data(owner.post('/categories', body: {'name': 'Fabrics'}));
    final created = await data(owner.post('/products', body: {'name': 'Ankara fabric', 'item_type': 'product', 'selling_price': '4500.00', 'cost_price': '3000.50', 'category_id': cat['id'], 'reorder_level': 5, 'stock_quantity': 12}));
    final id = created['id'] as String;
    await engine.run();
    expect(db.product(id)!['selling_price'], 450000);
    expect(db.product(id)!['cost_price'], 300050);
    expect(db.available(id, locationId), 12, reason: 'opening stock arrives as stock, once');

    // an edit the way the form sends it: cleared optional fields are explicit nulls, stock is not part of it
    await owner.send('PATCH', '/products/$id', body: {'name': 'Ankara fabric (blue)', 'item_type': 'product', 'selling_price': '4800.00', 'cost_price': '3000.50', 'category_id': null, 'sku': null, 'description': null, 'barcode': null, 'reorder_level': 3});
    await engine.run();
    expect(db.product(id)!['name'], 'Ankara fabric (blue)');
    expect(db.product(id)!['selling_price'], 480000);
    expect(db.available(id, locationId), 12, reason: 'editing never touches stock');

    // typing over stock is refused by the server; the adjustment is the only way and records a reason
    await expectLater(owner.send('PATCH', '/products/$id', body: {'stock_quantity': 99}), throwsA(isA<ApiException>().having((e) => e.status, 'status', 422)));
    await owner.post('/stock/adjustments', body: {'product_id': id, 'location_id': locationId, 'new_quantity': 9, 'reason': 'count'});
    await engine.run();
    expect(db.available(id, locationId), 9);

    // a service has no stock and no barcode
    final svc = await data(owner.post('/products', body: {'name': 'Hemming', 'item_type': 'service', 'selling_price': '2000.00'}));
    await engine.run();
    expect(db.product(svc['id'] as String)!['item_type'], 'service');

    // archive hides it from the device
    await owner.send('DELETE', '/products/$id');
    await engine.run();
    expect(db.products().map((p) => p['name']), isNot(contains('Ankara fabric (blue)')));

    // the business type is stored and comes back with the person's memberships
    await owner.send('PATCH', '/businesses/$bid', body: {'business_type': 'tailoring'});
    final me = await data(owner.get('/me', query: null));
    expect((me['memberships'] as List).cast<Map<String, dynamic>>().firstWhere((m) => m['business_id'] == bid)['business_type'], 'tailoring');
  });

  test('tailoring: measurements, an order with a deposit, retry-safe payments, stages, collect only when paid, and the summary', () async {
    final salesBefore = ((await owner.get('/dashboard')).data as Map)['metrics']['transactions'];
    final cid = (await data(owner.post('/customers', body: {'name': 'Ada Obi', 'phone': '08030000000'})))['id'] as String;
    final m = await data(owner.post('/measurements', body: {'customer_id': cid, 'label': "Men's", 'unit': 'in', 'fields': {'Neck': '15.5', 'Chest': '40', 'Agbada length': '58'}}));
    expect((m['fields'] as Map).keys.toList(), ['Neck', 'Chest', 'Agbada length'], reason: 'the order the tailor entered them in is kept');

    // exactly the body the new-order form sends
    final op = uuid.v4();
    final body = {'customer_id': cid, 'title': 'Agbada, 2 pieces', 'total_amount': '40000.00', 'due_date': '2031-01-15', 'measurement_id': m['id'], 'deposit_amount': '15000.00', 'deposit_method': 'cash', 'client_operation_id': op};
    final first = await owner.post('/orders', body: body);
    final order = (first.data as Map).cast<String, dynamic>();
    expect([order['paid'], order['balance'], order['stage']], ['15000.00', '25000.00', 'received']);
    final id = order['id'] as String;
    final replay = await owner.post('/orders', body: body);
    expect([replay.meta['replayed'], (replay.data as Map)['id']], [true, id], reason: 'the same Save pressed twice opens one order');

    // a payment sent twice (dropped connection) is taken once
    final payOp = uuid.v4();
    final pay = {'amount': '5000.00', 'method': 'cash', 'client_operation_id': payOp};
    expect(((await owner.post('/orders/$id/payments', body: pay)).data as Map)['paid'], '20000.00');
    final again = await owner.post('/orders/$id/payments', body: pay);
    expect([again.meta['replayed'], (again.data as Map)['paid']], [true, '20000.00']);
    await expectLater(owner.post('/orders/$id/payments', body: {...pay, 'amount': '5001.00'}), throwsA(isA<ApiException>().having((e) => e.code, 'code', 'idempotency_conflict')));
    await expectLater(owner.post('/orders/$id/payments', body: {'amount': '20000.01', 'method': 'cash', 'client_operation_id': uuid.v4()}), throwsA(isA<ApiException>().having((e) => e.status, 'status', 422)));

    // the stages, and collecting only when nothing is owed
    for (final st in ['cutting', 'sewing', 'fitting', 'ready']) {
      expect(((await owner.post('/orders/$id/stage', body: {'stage': st})).data as Map)['stage'], st);
    }
    await expectLater(owner.post('/orders/$id/stage', body: {'stage': 'collected'}), throwsA(isA<ApiException>().having((e) => e.code, 'code', 'balance_due')));
    final sum = (await owner.get('/orders/summary')).data as Map;
    expect([sum['open'], sum['owed'], sum['received_this_month']], [1, '20000.00', '20000.00']);
    await owner.post('/orders/$id/payments', body: {'amount': '20000.00', 'method': 'bank_transfer', 'client_operation_id': uuid.v4()});
    final done = (await owner.post('/orders/$id/stage', body: {'stage': 'collected'})).data as Map;
    expect([done['closed'], done['balance']], [true, '0.00']);
    expect(((await owner.get('/orders', query: {'status': 'open'})).data as List), isEmpty);
    expect(((await owner.get('/orders', query: {'status': 'closed'})).data as List).length, 1);
    // an order never touches sales or stock: the dashboard's sales are unchanged by it
    expect(((await owner.get('/dashboard')).data as Map)['metrics']['transactions'], salesBefore, reason: 'orders are not sales');
  });

  test('pharmacy and services details, and the business details screen, work against the real server with the exact bodies the app sends', () async {
    String day(int n) => DateTime.now().toUtc().add(Duration(days: n)).toIso8601String().substring(0, 10);
    // pharmacy: expiry + batch on a medicine
    final med = await data(owner.post('/products', body: {'name': 'Amoxicillin 500mg', 'item_type': 'product', 'selling_price': '500.00', 'stock_quantity': 20, 'reorder_level': 5, 'details': {'expiry_date': day(40), 'batch_no': 'B-2041'}}));
    expect((med['details'] as Map)['batch_no'], 'B-2041');
    final expired = await data(owner.post('/products', body: {'name': 'Old syrup', 'item_type': 'product', 'selling_price': '300.00', 'stock_quantity': 3, 'details': {'expiry_date': day(-30)}}));
    final r = await owner.get('/products/expiring', query: {'days': 90});
    final rows = (r.data as List).cast<Map<String, dynamic>>();
    expect(rows.map((e) => e['name']), ['Old syrup', 'Amoxicillin 500mg'], reason: 'expired first, then soonest');
    expect([r.meta['expired'], r.meta['soon']], [1, 1]);
    // clearing the date the way the form does (explicit nulls) removes it from the list
    await owner.send('PATCH', '/products/${expired['id']}', body: {'name': 'Old syrup', 'details': {'expiry_date': null, 'batch_no': null}});
    expect(((await owner.get('/products/expiring', query: {'days': 90})).data as List).length, 1);
    // services: duration and how it is charged (and the server refuses expiry on a service)
    final svc = await data(owner.post('/products', body: {'name': 'Website audit', 'item_type': 'service', 'selling_price': '25000.00', 'details': {'duration_minutes': 90, 'rate_unit': 'hour'}}));
    expect((svc['details'] as Map)['rate_unit'], 'hour');
    await expectLater(owner.post('/products', body: {'name': 'Bad', 'item_type': 'service', 'selling_price': '1.00', 'details': {'expiry_date': day(5)}}), throwsA(isA<ApiException>().having((e) => e.status, 'status', 422)));
    // the business details screen: the whole record is sent, empty boxes as nulls
    final put = {'logo_data': 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==', 'phone': '08031234567', 'email': null, 'address': '12 Market Road, Lagos', 'payment_details': 'GTBank · 0123456789 · Ada Stores', 'footer_note': null};
    final saved = await data(owner.send('PUT', '/businesses/$bid/branding', body: put));
    expect([saved['phone'], saved['payment_details'], saved['email']], ['08031234567', 'GTBank · 0123456789 · Ada Stores', null]);
    expect((await data(owner.get('/businesses/$bid/branding')))['logo_data'], put['logo_data']);
    await expectLater(owner.send('PUT', '/businesses/$bid/branding', body: {...put, 'logo_data': 'data:text/html;base64,PGI+'}), throwsA(isA<ApiException>().having((e) => e.status, 'status', 422)));
  });
}
