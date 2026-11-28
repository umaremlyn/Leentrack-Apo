import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:leentrack/app/providers.dart';
import 'package:flutter/services.dart';
import 'package:leentrack/auth/authenticated_client.dart';
import 'package:leentrack/features/sales/sales_screen.dart';
import 'package:leentrack/features/orders/order_detail.dart';
import 'package:leentrack/core/money.dart';
import 'package:leentrack/core/business_profile.dart';
import 'package:leentrack/features/setup/business_details_screen.dart';
import 'package:leentrack/auth/google_sign_in.dart';
import 'package:leentrack/auth/token_store.dart';
import 'package:leentrack/data/local_db.dart';
import 'package:leentrack/features/pos/cart_provider.dart';
import 'package:leentrack/main.dart';
import 'package:leentrack/network/api_client.dart';

/// HTTP-level stand-in for the server. Everything above it (ApiClient, auth, engine, database, screens) is the real code.
class FakeServer implements HttpClientAdapter {
  String role = 'cashier';
  bool offline = false;
  final pushed = <Map<String, dynamic>>[];
  int stockA = 5;
  final repayments = <Map<String, dynamic>>[];
  final expensesPosted = <Map<String, dynamic>>[];
  final deleted = <String>[];
  int balance = 25000;
  final poCalls = <String>[];
  Map<String, dynamic>? lastReceive;
  String poStatus = 'ordered';
  bool saleVoided = false;
  final voidReasons = <String>[];
  final staffCalls = <String>[];
  String staffRole = 'cashier';
  final settingsCalls = <String>[];
  bool otherSessionAlive = true;
  bool twoOutlets = false;
  String? businessType = 'general_store';
  // google sign-in
  bool googleEnabled = false;
  String googleResult = 'ok'; // ok | unverified
  final googleBodies = <Map<String, dynamic>>[];
  // setup + trade details
  Map<String, dynamic> branding = {'logo_data': null, 'phone': null, 'email': null, 'address': null, 'payment_details': null, 'footer_note': null};
  final brandingPuts = <Map<String, dynamic>>[];
  List<Map<String, dynamic>> expiringRows = [
    {'id': 'pa', 'name': 'Amoxicillin 500mg', 'batch_no': 'B1', 'expiry_date': '2026-11-01', 'days_left': -27, 'stock_quantity': 4, 'status': 'expired'},
    {'id': 'pb', 'name': 'Paracetamol', 'batch_no': null, 'expiry_date': '2027-01-10', 'days_left': 43, 'stock_quantity': 10, 'status': 'soon'},
  ];
  // tailoring pack
  final orderPosts = <Map<String, dynamic>>[];
  final measurementPosts = <Map<String, dynamic>>[];
  final seenOps = <String>{};
  int dropOrderCalls = 0; // the next N order calls are applied by the "server", then the connection drops before the app hears back
  int paidMinor = 1500000;
  String orderStage = 'cutting';
  bool orderCancelled = false;
  Map<String, dynamic> _order() => {
        'id': 'o1', 'order_number': 'ORD-0001', 'title': 'Agbada, 2 pieces', 'details': 'Blue and gold', 'customer': {'id': 'c1', 'name': 'Ada Obi', 'phone': '0803'},
        'measurement_id': null, 'outlet_id': null, 'total_amount': '40000.00', 'paid': Cents.format(paidMinor), 'balance': Cents.format(4000000 - paidMinor),
        'due_date': '2031-01-15', 'stage': orderCancelled ? 'cancelled' : orderStage, 'closed': orderCancelled || orderStage == 'collected', 'is_overdue': false, 'collected_at': null, 'cancelled_at': null, 'cancel_reason': null, 'created_at': '2026-11-20T10:00:00.000Z',
        'payments': [if (paidMinor > 0) {'id': 'p1', 'amount': Cents.format(paidMinor), 'method': 'cash', 'note': 'Deposit', 'created_at': '2026-11-20T10:00:00.000Z'}],
        'events': [{'stage': 'received', 'note': null, 'at': '2026-11-20T10:00:00.000Z'}],
        'measurement': null,
      };
  final bizPatches = <Map<String, dynamic>>[];
  final productPosts = <Map<String, dynamic>>[];
  String trStatus = 'pending';
  final trCalls = <String>[];
  Map<String, dynamic>? trReceive;

  final reportQueries = <Map<String, dynamic>>[];
  ResponseBody _ok(Object data, {Map<String, dynamic> meta = const {}}) => ResponseBody.fromString(jsonEncode({'ok': true, 'data': data, 'meta': meta}), 200, headers: {Headers.contentTypeHeader: ['application/json']});
  ResponseBody _err(int s, String code, String msg) => ResponseBody.fromString(jsonEncode({'ok': false, 'error': {'code': code, 'message': msg}}), s, headers: {Headers.contentTypeHeader: ['application/json']});

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? s, Future<void>? c) async {
    if (offline && o.path != '/auth/login') throw DioException(requestOptions: o, type: DioExceptionType.connectionError);
    switch (o.path) {
      case '/auth/login':
        if ((o.data as Map)['password'] != 'right') return _err(401, 'invalid_credentials', 'Wrong email or password.');
        return _ok({
          'access_token': 'a1',
          'refresh_token': 'r1',
          'user': {'id': 'u1', 'email': 'ada@x.com', 'full_name': 'Ada', 'must_change_password': false},
          'memberships': [{'business_id': 'b1', 'name': 'Shop One', 'role': role, 'currency': 'NGN', 'business_type': businessType}],
        });
      case '/sync/push':
        final ops = ((o.data as Map)['operations'] as List).cast<Map<String, dynamic>>();
        pushed.addAll(ops);
        return _ok({'results': [for (final op in ops) {'id': op['id'], 'status': 'applied', 'duplicate': false, 'result': {}}]});
      case '/sync/pull':
        return _ok({
          'changes': {
            'products': [
              {'id': 'pa', 'name': 'Soap', 'barcode': '6001234', 'sku': 'SOAP-1', 'item_type': 'product', 'selling_price': '100.00', 'is_active': true, 'reorder_level': 2},
              {'id': 'pb', 'name': 'Delivery', 'item_type': 'service', 'selling_price': '50.00', 'is_active': true},
            ],
            if (businessType == 'tailoring') 'customers': [{'id': 'c1', 'name': 'Ada Obi', 'phone': '0803', 'email': null, 'address': null, 'loyalty_points': 0, 'total_spent': '0.00', 'customer_group_id': null}],
            'locations': [{'id': 'L', 'name': 'Main', 'is_default': true}, if (twoOutlets) {'id': 'L2', 'name': 'Lekki', 'is_default': false}],
            'stock_levels': [{'product_id': 'pa', 'location_id': 'L', 'quantity': stockA}, if (twoOutlets) {'product_id': 'pa', 'location_id': 'L2', 'quantity': 1}],
            'settings': [{'id': 'b1', 'name': 'Shop One', 'currency': 'NGN', 'tax_rate': '0', 'loyalty': {'enabled': false}}],
          },
          'cursors': {'products': 'c'},
          'has_more': false,
          'reference_ids': {'categories': [], 'customer_groups': []},
        });
      case '/sync/operations':
        return _ok([]);
      case '/locations':
        if (o.method == 'POST') trCalls.add('outlet:${(o.data as Map)['name']}');
        return _ok([{'id': 'L', 'name': 'Main', 'is_default': true, 'is_active': true}, {'id': 'L2', 'name': 'Lekki', 'is_default': false, 'is_active': true}]);
      case '/transfers':
        if (o.method == 'POST') {
          trCalls.add('create:${jsonEncode(o.data)}');
          return _ok({'id': 't2'});
        }
        return _ok([{'id': 't1', 'transfer_number': 'TR-000001', 'status': trStatus, 'from_name': 'Main', 'to_name': 'Lekki', 'item_count': 1}], meta: {});
      case '/transfers/t1':
        final received = trReceive == null ? null : ((trReceive!['items'] as List).first as Map)['quantity'] as int;
        return _ok({
          'id': 't1', 'transfer_number': 'TR-000001', 'status': trStatus, 'from_name': 'Main', 'to_name': 'Lekki', 'variance_units': received == null ? 0 : 4 - received,
          'items': [{'id': 'ti1', 'product_name': 'Soap', 'quantity_requested': 4, 'quantity_shipped': trStatus == 'pending' ? null : 4, 'quantity_received': received}],
        });
      case '/transfers/t1/dispatch':
        trCalls.add('dispatch:${(o.data as Map)['client_operation_id'] != null}');
        trStatus = 'in_transit';
        return _ok({});
      case '/transfers/t1/receive':
        trReceive = o.data as Map<String, dynamic>;
        trStatus = 'completed';
        return _ok({});
      case '/businesses/b1':
        if (o.method == 'PATCH') {
          settingsCalls.add('biz:${jsonEncode(o.data)}');
          bizPatches.add(Map<String, dynamic>.from(o.data as Map));
        }
        return _ok({'id': 'b1', 'name': 'Shop One', 'currency': 'NGN', 'tax_rate': '0.00', 'effective_plan': 'free'});
      case '/auth/providers':
        return _ok({'password': true, 'google': {'enabled': googleEnabled, 'client_id': googleEnabled ? 'web-client.apps.googleusercontent.com' : null}});
      case '/auth/google':
        googleBodies.add(Map<String, dynamic>.from(o.data as Map));
        if (googleResult == 'unverified') return _err(403, 'google_email_unverified', 'Your Google account has not verified its e-mail address, so it cannot be used to sign in.');
        return _ok({
          'access_token': 'a1',
          'refresh_token': 'r1',
          'user': {'id': 'u1', 'email': 'ada@gmail.com', 'full_name': 'Ada', 'must_change_password': false},
          'memberships': [{'business_id': 'b1', 'name': 'Shop One', 'role': 'owner', 'currency': 'NGN', 'business_type': 'retail'}],
          'new_account': false,
        });
      case '/businesses/b1/branding':
        if (o.method == 'PUT') {
          brandingPuts.add(Map<String, dynamic>.from(o.data as Map));
          branding = Map<String, dynamic>.from(o.data as Map);
        }
        return _ok(branding);
      case '/products/expiring':
        return _ok(expiringRows, meta: {'days': 730, 'expired': expiringRows.where((r) => r['status'] == 'expired').length, 'soon': expiringRows.where((r) => r['status'] == 'soon').length});
      case '/orders/summary':
        return _ok({'open': 2, 'by_stage': {'received': 1, 'cutting': 1, 'sewing': 0, 'fitting': 0, 'ready': 0}, 'overdue': 1, 'due_this_week': 1, 'owed': '25000.00', 'received_this_month': '15000.00'});
      case '/orders':
        if (o.method == 'POST') {
          final d = Map<String, dynamic>.from(o.data as Map);
          orderPosts.add(d);
          final replay = !seenOps.add(d['client_operation_id'] as String);
          if (!replay && d['deposit_amount'] != null) paidMinor = Cents.parse(d['deposit_amount'] as String);
          if (dropOrderCalls > 0) {
            dropOrderCalls--;
            throw DioException(requestOptions: o, type: DioExceptionType.connectionError);
          }
          return _ok(_order(), meta: {'replayed': replay});
        }
        return _ok([_order()..remove('payments')..remove('events')]);
      case '/orders/o1':
        return _ok(_order());
      case '/orders/o1/stage':
        final st = (o.data as Map)['stage'] as String;
        if (st == 'collected' && paidMinor < 4000000) return _err(409, 'balance_due', 'Collect the remaining ${Cents.format(4000000 - paidMinor)} first: an order is handed over only when it is paid in full.');
        orderStage = st;
        return _ok(_order());
      case '/orders/o1/payments':
        final d = Map<String, dynamic>.from(o.data as Map);
        orderPosts.add({'payment': d});
        if (seenOps.add(d['client_operation_id'] as String)) paidMinor += Cents.parse(d['amount'] as String);
        if (dropOrderCalls > 0) {
          dropOrderCalls--;
          throw DioException(requestOptions: o, type: DioExceptionType.connectionError);
        }
        return _ok(_order());
      case '/orders/o1/cancel':
        orderPosts.add({'cancel': o.data});
        orderCancelled = true;
        return _ok(_order());
      case '/measurements':
        if (o.method == 'POST') {
          measurementPosts.add(Map<String, dynamic>.from(o.data as Map));
          return _ok({'id': 'm1', 'customer_id': 'c1', 'label': (o.data as Map)['label'], 'unit': (o.data as Map)['unit'], 'fields': (o.data as Map)['fields'], 'notes': null, 'created_at': '2026-11-28T09:00:00.000Z'});
        }
        return _ok([]);
      case '/categories':
        if (o.method == 'POST') return _ok({'id': 'c-new', 'name': (o.data as Map)['name']});
        return _ok([{'id': 'c1', 'name': 'Drinks'}]);
      case '/products':
        productPosts.add(Map<String, dynamic>.from(o.data as Map));
        return _ok({'id': 'p-new', ...(o.data as Map)});
      case '/products/pa':
        if (o.method == 'PATCH') productPosts.add({'patch': o.data});
        return _ok({'id': 'pa', 'name': 'Soap', 'item_type': 'product', 'selling_price': '100.00', 'cost_price': '60.00', 'sku': null, 'barcode': null, 'description': null, 'category_id': null, 'reorder_level': 5});
      case '/stock/adjustments':
        productPosts.add({'adjust': o.data});
        return _ok({'quantity_after': (o.data as Map)['new_quantity']});
      case '/businesses/b1/loyalty-settings':
        if (o.method == 'PUT') settingsCalls.add('loyalty:${jsonEncode(o.data)}');
        return _ok({'enabled': false, 'spend_per_point': '10000.00', 'point_value': '100.00', 'is_default': true});
      case '/businesses/b1/alert-settings':
        if (o.method == 'PUT') settingsCalls.add('alert:${jsonEncode(o.data)}');
        return _ok({'enabled': false, 'email': null, 'default_email': 'ada@x.com', 'frequency': 'daily'});
      case '/me/change-password':
        final b = o.data as Map;
        if (b['current_password'] != 'right') return _err(422, 'invalid_credentials', 'Your current password is wrong.');
        settingsCalls.add('pw');
        return _ok({});
      case '/me/sessions':
        return _ok([
          {'id': 'cur', 'device_name': 'LeenTrack linux', 'platform': 'linux', 'last_used_at': 'now', 'current': true},
          if (otherSessionAlive) {'id': 'old', 'device_name': 'Old phone', 'platform': 'android', 'last_used_at': 'yesterday', 'current': false},
        ]);
      case '/me/sessions/old':
        otherSessionAlive = false;
        settingsCalls.add('revoke');
        return _ok({});
      case '/sales/s1':
        return _ok({
          'id': 's1', 'receipt_number': 'R-0001', 'status': saleVoided ? 'voided' : 'completed', 'cashier_name': 'Ada', 'outlet_name': 'Main', 'customer': null,
          'items': [{'name': 'Soap', 'quantity': 2, 'unit_price': '100.00', 'total_price': '200.00'}],
          'subtotal': '200.00', 'discount_amount': '0.00', 'tax_amount': '0.00', 'total_amount': '200.00', 'paid_so_far': '200.00', 'balance_due': '0.00',
          'voided_at': saleVoided ? '2026-11-10T10:00:00Z' : null, 'void_reason': saleVoided ? voidReasons.last : null,
        });
      case '/sales/s1/void':
        voidReasons.add((o.data as Map)['reason'] as String);
        saleVoided = true;
        return _ok({'sale_id': 's1', 'status': 'voided', 'refund_due': '200.00', 'stock_restored_items': 1});
      case '/staff':
        if (o.method == 'POST') {
          staffCalls.add('invite:${(o.data as Map)['email']}:${(o.data as Map)['role']}');
          return _ok({'id': 'st2'});
        }
        return _ok([
          {'id': 'st0', 'name': 'Boss', 'email': 'b@x.com', 'role': 'owner', 'status': 'active'},
          {'id': 'st1', 'name': 'Chi', 'email': 'chi@x.com', 'role': staffRole, 'status': 'active'},
        ]);
      case '/staff/st1':
        if (o.method == 'DELETE') {
          staffCalls.add('remove');
        } else {
          staffCalls.add('patch:${jsonEncode(o.data)}');
          staffRole = ((o.data as Map)['role'] as String?) ?? staffRole;
        }
        return _ok({});
      case '/purchase-orders':
        if (o.method == 'POST') {
          poCalls.add('create');
          lastReceive = null;
          return _ok({'id': 'po2'});
        }
        return _ok([{'id': 'po1', 'order_number': 'PO-000001', 'status': poStatus, 'supplier_name': 'Acme Ltd', 'total_cost': '550.00', 'item_count': 1}], meta: {});
      case '/purchase-orders/po1':
        return _ok({
          'id': 'po1', 'order_number': 'PO-000001', 'status': poStatus, 'supplier_name': 'Acme Ltd', 'outlet_name': 'Main', 'total_cost': '550.00', 'received_value': '0.00', 'paid': '0.00', 'balance_due': '0.00',
          'items': [{'id': 'it1', 'product_name': 'Soap', 'quantity_ordered': 10, 'quantity_received': 0, 'outstanding': 10, 'line_total': '550.00'}],
        });
      case '/purchase-orders/po1/receive':
        lastReceive = o.data as Map<String, dynamic>;
        poStatus = 'partially_received';
        return _ok({'receipt_id': 'rc1'});
      case '/purchase-orders/po1/cancel':
        poCalls.add('cancel');
        poStatus = 'cancelled';
        return _ok({});
      case '/suppliers':
        if (o.method == 'POST') {
          poCalls.add('supplier:${(o.data as Map)['name']}');
          return _ok({'id': 'sp2'});
        }
        return _ok([{'id': 'sp1', 'name': 'Acme Ltd', 'phone': '0803', 'open_orders': 1, 'balance_owed': '120.00'}], meta: {});
      case '/credit':
        return _ok([
          {
            'id': 'c1', 'name': 'Ada', 'phone': null, 'total_owed': (balance / 100).toStringAsFixed(2), 'is_overdue': true,
            'sales': [{'id': 's9', 'receipt_number': 'SALE-9', 'total_amount': '300.00', 'balance_due': (balance / 100).toStringAsFixed(2), 'days_old': 12, 'repayments': []}],
          }
        ], meta: {'summary': {'total_owed': (balance / 100).toStringAsFixed(2), 'overdue_owed': (balance / 100).toStringAsFixed(2), 'customers': 1, 'open_sales': 1}});
      case '/sales/s9/repayments':
        final b = o.data as Map<String, dynamic>;
        if (repayments.any((r) => r['client_operation_id'] == b['client_operation_id'])) return _ok({'replayed': true});
        repayments.add(b);
        balance -= (double.parse('${b['amount']}') * 100).round();
        return _ok({'repayment': {'id': 'r1'}});
      case '/expenses':
        if (o.method == 'POST') {
          expensesPosted.add(o.data as Map<String, dynamic>);
          return _ok({'id': 'e2'});
        }
        return _ok([
          {'id': 'e1', 'description': 'Rent', 'amount': '5000.00', 'category_name': null, 'expense_date': '2026-11-01', 'payment_status': 'paid'}
        ], meta: {'summary': {'count': 1, 'total': '5000.00'}});
      case '/expenses/e1':
        deleted.add(o.method);
        return _ok({});
      case '/expense-categories':
        return _ok([{'id': 'k1', 'name': 'Rent & utilities'}]);
      case '/reports':
        return _ok([{'key': 'sales', 'allowed': true, 'timed': true}, {'key': 'credit', 'allowed': true, 'timed': false}, {'key': 'profit', 'allowed': false, 'timed': true}]);
      case '/reports/sales':
        reportQueries.add(Map.of(o.queryParameters));
        return _ok([{'receipt': 'SALE-1', 'total': '300.00', 'status': 'pending'}], meta: {'columns': ['receipt', 'total', 'status'], 'total': 1, 'summary': {'sales': 1, 'billed': '300.00'}});
      case '/reports/credit':
        return _ok([{'customer': 'Ada', 'total_owed': '230.00'}], meta: {'columns': ['customer', 'total_owed'], 'total': 1, 'summary': {'total_owed': '230.00'}});
      case '/dashboard':
        return _ok({'period': {'from': '2026-11-01', 'to': '2026-11-05'}, 'metrics': {'revenue_billed': '300.00', 'revenue_collected': '70.00', 'expenses': '5000.00', 'gross_profit': '120.00', 'net_profit': '-4880.00', 'transactions': 1, 'items_missing_cost': 2}, 'today': {'revenue_collected': '20.00'}, 'credit': {'outstanding': '250.00', 'overdue': '100.00', 'customers_owing': 2, 'open_sales': 2}, 'inventory': {'active_items': 12, 'low_stock': 3, 'out_of_stock': 1, 'value_at_cost': '5000.00', 'value_at_retail': '8000.00'}, 'top_products': [{'name': 'Soap', 'quantity': 4, 'revenue': '400.00'}, {'name': 'Rice', 'quantity': 2, 'revenue': '500.00'}], 'recent_sales': []});
      case '/sales':
        return _ok([
          {'id': 's1', 'receipt_number': 'R-0001', 'created_at': '2026-03-01T10:00:00.000Z', 'customer_name': null, 'total_amount': '200.00', 'payment_status': 'completed'},
        ]);
      case '/sales/s1/document':
        return ResponseBody.fromBytes(utf8.encode('%PDF-fake'), 200, headers: {Headers.contentTypeHeader: ['application/pdf']});
      case '/health':
        return _ok({'status': 'ok', 'db': 'ok', 'version': 't'});
    }
    return _err(404, 'not_found', o.path);
  }

  @override
  void close({bool force = false}) {}
}

Future<(FakeServer, ProviderContainer)> boot(WidgetTester t, {String role = 'cashier', List<Override> extra = const [], bool twoOutlets = false, String? businessType = 'general_store', bool googleEnabled = false, String googleResult = 'ok'}) async {
  final server = FakeServer()
    ..role = role
    ..businessType = businessType
    ..googleEnabled = googleEnabled
    ..googleResult = googleResult
    ..twoOutlets = twoOutlets;
  final dio = Dio(BaseOptions(baseUrl: 'http://x', responseType: ResponseType.plain, validateStatus: (_) => true))..httpClientAdapter = server;
  final store = MemoryTokenStore();
  late ProviderContainer container;
  t.view.physicalSize = const Size(1200, 900);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final app = ProviderScope(
    overrides: [
      tokenStoreProvider.overrideWithValue(store),
      authClientProvider.overrideWith((ref) => AuthenticatedClient(api: ApiClient(baseUrl: 'http://x', dio: dio), store: store)),
      dbFactoryProvider.overrideWithValue((u, b) async => LocalDb.memory()),
      ...extra,
    ],
    child: Consumer(builder: (c, ref, _) {
      container = ProviderScope.containerOf(c);
      return const LeenTrackApp(configured: true);
    }),
  );
  await t.pumpWidget(app);
  await t.pumpAndSettle();
  return (server, container);
}

Future<void> signIn(WidgetTester t, {String pw = 'right'}) async {
  await t.enterText(find.byKey(const Key('login-email')), 'ada@x.com');
  await t.enterText(find.byKey(const Key('login-password')), pw);
  await t.tap(find.byKey(const Key('login-submit')));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('wrong password shows the server message and stays on the login screen', (t) async {
    await boot(t);
    await signIn(t, pw: 'nope');
    expect(find.text('Wrong email or password.'), findsOneWidget);
    expect(find.byKey(const Key('login-submit')), findsOneWidget);
  });

  testWidgets('sign in, first sync fills the till, a sale is saved with a provisional receipt and sent to the server', (t) async {
    final (server, _) = await boot(t);
    await signIn(t);
    expect(find.text('Shop One · cashier'), findsOneWidget);
    expect(find.text('Soap'), findsOneWidget);
    expect(find.text('5 in stock'), findsOneWidget);

    await t.tap(find.byKey(const Key('product-pa')));
    await t.tap(find.byKey(const Key('product-pa')));
    await t.pump();
    await t.tap(find.byKey(const Key('checkout')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('pay-amount')), '300');
    await t.tap(find.byKey(const Key('pay-confirm')));
    await t.pumpAndSettle();
    expect(find.textContaining('PROVISIONAL'), findsOneWidget);
    expect(find.byKey(const Key('change')), findsOneWidget);
    expect(find.text('Change 100.00'), findsOneWidget);
    await t.tap(find.byKey(const Key('receipt-ok')));
    await t.pumpAndSettle();

    expect(server.pushed.single['type'], 'sale.checkout');
    final p = server.pushed.single['payload'] as Map;
    expect(p['expected_total'], '200.00');
    expect(p['items'], [{'product_id': 'pa', 'quantity': 2}]);
    expect(find.text('All synced'), findsOneWidget);
  });

  testWidgets('offline: the sale is still completed, stays queued, and the bar says so; stock on screen drops immediately', (t) async {
    final (server, _) = await boot(t);
    await signIn(t);
    server.offline = true;
    await t.tap(find.byKey(const Key('product-pa')));
    await t.pump();
    await t.tap(find.byKey(const Key('checkout')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('pay-confirm')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('receipt-ok')));
    await t.pumpAndSettle();
    expect(server.pushed, isEmpty);
    expect(find.textContaining('Offline'), findsOneWidget);
    expect(find.textContaining('1 waiting'), findsOneWidget);
    expect(find.text('4 in stock'), findsOneWidget);
  });

  testWidgets('a cashier sees only POS, Sales and Customers; no manager inbox on the sync screen', (t) async {
    await boot(t);
    await signIn(t);
    expect(find.byKey(const Key('nav-inventory')), findsNothing);
    expect(find.byKey(const Key('nav-customers')), findsOneWidget);
    await t.tap(find.byKey(const Key('sync-bar')));
    await t.pumpAndSettle();
    expect(find.text('Needs a manager (all devices)'), findsNothing);
  });

  testWidgets('an owner reaches Inventory and the manager inbox', (t) async {
    await boot(t, role: 'owner');
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-inventory')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('stock-pa')), findsOneWidget);
    await t.tap(find.byKey(const Key('sync-bar')));
    await t.pumpAndSettle();
    expect(find.text('Needs a manager (all devices)'), findsOneWidget);
    expect(find.text('Nothing needs attention'), findsOneWidget);
  });

  testWidgets('a customer created at the till is saved locally, flagged, and queued', (t) async {
    final (server, c) = await boot(t);
    await signIn(t);
    server.offline = true;
    await t.tap(find.byKey(const Key('nav-customers')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('add-customer')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('customer-name')), 'Ada Obi');
    await t.tap(find.byKey(const Key('customer-save')));
    await t.pumpAndSettle();
    expect(find.text('Ada Obi'), findsOneWidget);
    expect(find.text('Not synced yet'), findsOneWidget);
    expect(c.read(sessionProvider).work!.db.outbox().single['type'], 'customer.create');
  });

  testWidgets('keyboard-first: a scanner (barcode + Enter) adds the item, F9 opens payment, F4 clears the cart', (t) async {
    final (server, c) = await boot(t);
    await signIn(t);
    await t.enterText(find.byKey(const Key('pos-search')), '6001234');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pump();
    expect(c.read(cartProvider).cart.quantityOf('pa'), 1);
    await t.enterText(find.byKey(const Key('pos-search')), 'SOAP-1'); // SKU works too
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pump();
    expect(c.read(cartProvider).cart.quantityOf('pa'), 2);
    await t.enterText(find.byKey(const Key('pos-search')), 'zzz');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pump();
    expect(find.textContaining('No product matches'), findsOneWidget);
    expect(c.read(cartProvider).cart.quantityOf('pa'), 2, reason: 'an unknown code changes nothing');

    await t.sendKeyEvent(LogicalKeyboardKey.f9);
    await t.pumpAndSettle();
    expect(find.byKey(const Key('pay-confirm')), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.f4);
    await t.pump();
    expect(c.read(cartProvider).cart.isEmpty, isTrue);
    expect(server.pushed, isEmpty);
  });

  testWidgets('sales history lists the server sales and saves the PDF receipt; offline it explains instead of failing', (t) async {
    final saved = <String, List<int>>{};
    final (server, _) = await boot(t, extra: [receiptSaverProvider.overrideWithValue((name, bytes) async { saved[name] = bytes; return '/docs/$name'; })]);
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-sales')));
    await t.pumpAndSettle();
    expect(find.textContaining('R-0001'), findsOneWidget);
    await t.tap(find.byKey(const Key('receipt-s1')));
    await t.pumpAndSettle();
    expect(saved.keys.single, 'receipt-R-0001.pdf');
    expect(utf8.decode(saved.values.single), '%PDF-fake');
    expect(find.textContaining('Receipt saved'), findsOneWidget);

    server.offline = true;
    await t.tap(find.byKey(const Key('nav-pos')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('nav-sales')));
    await t.pumpAndSettle();
    expect(find.textContaining('Offline'), findsWidgets);
  });

  testWidgets('credit: the owner sees who owes what and records a repayment once, with a retry-safe id; the balance then drops', (t) async {
    final (server, _) = await boot(t, role: 'owner');
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-credit')));
    await t.pumpAndSettle();
    expect(find.text('Owed in total: 250.00'), findsOneWidget);
    await t.tap(find.byKey(const Key('debtor-c1')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('repay-s9')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('repay-amount')), '999'); // more than owed
    await t.tap(find.byKey(const Key('repay-confirm')));
    await t.pumpAndSettle();
    expect(find.textContaining('Between 0.01'), findsOneWidget);
    expect(server.repayments, isEmpty);
    await t.enterText(find.byKey(const Key('repay-amount')), '100');
    await t.tap(find.byKey(const Key('repay-confirm')));
    await t.pumpAndSettle();
    expect(server.repayments.single['amount'], '100.00');
    expect(server.repayments.single['client_operation_id'], isNotEmpty);
    expect(find.text('Owed in total: 150.00'), findsOneWidget);
  });

  testWidgets('expenses: list, add with a category, delete on long-press with confirmation', (t) async {
    final (server, _) = await boot(t, role: 'owner');
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-expenses')));
    await t.pumpAndSettle();
    expect(find.text('Total: 5,000.00'), findsOneWidget);
    await t.tap(find.byKey(const Key('add-expense')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('expense-save')));
    await t.pumpAndSettle();
    expect(find.textContaining('Enter a description'), findsOneWidget);
    expect(server.expensesPosted, isEmpty);
    await t.enterText(find.byKey(const Key('expense-desc')), 'Diesel');
    await t.enterText(find.byKey(const Key('expense-amount')), '1500.50');
    await t.tap(find.byKey(const Key('expense-save')));
    await t.pumpAndSettle();
    expect(server.expensesPosted.single['description'], 'Diesel');
    expect(server.expensesPosted.single['amount'], '1500.50');
    expect(server.expensesPosted.single.containsKey('category_id'), isFalse);
    await t.longPress(find.byKey(const Key('expense-e1')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('expense-delete-confirm')));
    await t.pumpAndSettle();
    expect(server.deleted, ['DELETE']);
  });

  testWidgets('reports: only allowed reports are offered; the period is sent for timed ones; columns and totals come from the server', (t) async {
    final (server, _) = await boot(t, role: 'owner');
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-reports')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('report-table')), findsOneWidget);
    expect(find.text('SALE-1'), findsOneWidget);
    expect(find.text('Billed: 300.00'), findsOneWidget);
    expect(server.reportQueries.last['period'], 'month');
    await t.tap(find.byKey(const Key('report-pick')));
    await t.pumpAndSettle();
    expect(find.text('Profit'), findsNothing, reason: 'a report the plan/role may not use is not offered');
    await t.tap(find.text('Credit').last);
    await t.pumpAndSettle();
    expect(find.text('230.00'), findsOneWidget);
    expect(find.byKey(const Key('report-period')), findsNothing, reason: 'credit is not a timed report');
  });

  testWidgets('dashboard shows the server numbers and warns about items with no cost price', (t) async {
    await boot(t, role: 'owner');
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-dashboard')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('tile-Net profit')), findsOneWidget);
    expect(find.text('-4,880.00'), findsOneWidget);
    expect(find.textContaining('2 sold item(s) have no cost price'), findsOneWidget);
  });

  testWidgets('offline, the online screens explain themselves and offer retry instead of failing', (t) async {
    final (server, _) = await boot(t, role: 'owner');
    await signIn(t);
    server.offline = true;
    await t.tap(find.byKey(const Key('nav-credit')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('online-error')), findsOneWidget);
    expect(find.textContaining('Offline'), findsWidgets);
    server.offline = false;
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    expect(find.text('Owed in total: 250.00'), findsOneWidget);
  });

  testWidgets('purchases: orders and suppliers are listed; receiving checks quantities and sends one retry-safe receipt', (t) async {
    final (server, _) = await boot(t, role: 'owner');
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-purchases')));
    await t.pumpAndSettle();
    expect(find.textContaining('PO-000001 · Acme Ltd'), findsOneWidget);
    await t.tap(find.byKey(const Key('po-po1')));
    await t.pumpAndSettle();
    expect(find.text('Ordered · into Main'), findsOneWidget);
    await t.tap(find.byKey(const Key('po-receive')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('recv-it1')), '11'); // more than outstanding
    await t.tap(find.byKey(const Key('recv-confirm')));
    await t.pumpAndSettle();
    expect(find.textContaining('between 0 and what is outstanding'), findsOneWidget);
    expect(server.lastReceive, isNull);
    await t.enterText(find.byKey(const Key('recv-it1')), '4');
    await t.tap(find.byKey(const Key('recv-confirm')));
    await t.pumpAndSettle();
    expect(server.lastReceive!['items'], [{'item_id': 'it1', 'quantity': 4}]);
    expect(server.lastReceive!['client_operation_id'], isNotEmpty);
    expect(find.text('Partly received · into Main'), findsOneWidget);
    // back to the list, then the suppliers tab
    await t.pageBack();
    await t.pumpAndSettle();
    await t.tap(find.text('Suppliers'));
    await t.pump(const Duration(seconds: 7)); // let the "Stock received" message go away; it covers the button
    await t.pumpAndSettle();
    expect(find.text('Owed 120.00'), findsOneWidget);
    await t.tap(find.byKey(const Key('new-supplier')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('supplier-name')), 'Fresh Foods');
    await t.tap(find.byKey(const Key('supplier-save')));
    await t.pumpAndSettle();
    expect(server.poCalls, contains('supplier:Fresh Foods'));
  });

  testWidgets('purchases: cancelling asks first and a cashier cannot reach the screen', (t) async {
    final (server, _) = await boot(t, role: 'owner');
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-purchases')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('po-po1')));
    await t.pumpAndSettle();
    await t.tap(find.text('Cancel order'));
    await t.pumpAndSettle();
    expect(server.poCalls, isNot(contains('cancel')), reason: 'nothing happens until the owner confirms');
    await t.tap(find.byKey(const Key('confirm-yes')));
    await t.pumpAndSettle();
    expect(server.poCalls, contains('cancel'));
    expect(find.text('Cancelled · into Main'), findsOneWidget);
  });

  testWidgets('a cashier has no Purchases entry', (t) async {
    await boot(t, role: 'cashier');
    await signIn(t);
    expect(find.byKey(const Key('nav-purchases')), findsNothing);
  });

  testWidgets('a manager voids a sale: reason required, stock/refund explained, the sale then shows as voided', (t) async {
    final (server, _) = await boot(t, role: 'owner');
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-sales')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('sale-s1')));
    await t.pumpAndSettle();
    expect(find.text('completed · Walk-in · Ada · Main'), findsOneWidget);
    await t.tap(find.byKey(const Key('void-sale')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('void-reason')), 'x');
    await t.tap(find.byKey(const Key('void-confirm')));
    await t.pumpAndSettle();
    expect(find.textContaining('at least 3'), findsOneWidget);
    expect(server.voidReasons, isEmpty);
    await t.enterText(find.byKey(const Key('void-reason')), 'Customer returned goods');
    await t.tap(find.byKey(const Key('void-confirm')));
    await t.pumpAndSettle();
    expect(find.text('Hand back 200.00 to the customer if they already paid. The app does not move money.'), findsOneWidget);
    await t.tap(find.byKey(const Key('void-ok')));
    await t.pumpAndSettle();
    expect(server.voidReasons, ['Customer returned goods']);
    expect(find.textContaining('VOIDED'), findsOneWidget);
    expect(find.byKey(const Key('void-sale')), findsNothing, reason: 'a voided sale cannot be voided again');
  });

  testWidgets('a cashier can open a sale but is not offered Void', (t) async {
    await boot(t, role: 'cashier');
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-sales')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('sale-s1')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('sale-status')), findsOneWidget);
    expect(find.byKey(const Key('void-sale')), findsNothing);
  });

  testWidgets('staff: the owner invites, changes a role, and removes only after confirming; the owner row has no menu', (t) async {
    final (server, _) = await boot(t, role: 'owner');
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-staff')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('staff-menu-st0')), findsNothing);
    await t.tap(find.byKey(const Key('invite-staff')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('staff-name')), 'New Person');
    await t.enterText(find.byKey(const Key('staff-email')), 'new@x.com');
    await t.tap(find.byKey(const Key('staff-send')));
    await t.pumpAndSettle();
    expect(server.staffCalls, ['invite:new@x.com:cashier']);
    await t.pump(const Duration(seconds: 7));
    await t.tap(find.byKey(const Key('staff-menu-st1')));
    await t.pumpAndSettle();
    await t.tap(find.text('Make manager'));
    await t.pumpAndSettle();
    expect(server.staffCalls.last, 'patch:{"role":"manager"}');
    await t.pump(const Duration(seconds: 7));
    await t.tap(find.byKey(const Key('staff-menu-st1')));
    await t.pumpAndSettle();
    await t.tap(find.text('Remove'));
    await t.pumpAndSettle();
    expect(server.staffCalls.where((c) => c == 'remove'), isEmpty, reason: 'nothing happens until confirmed');
    await t.tap(find.byKey(const Key('staff-remove-confirm')));
    await t.pumpAndSettle();
    expect(server.staffCalls.last, 'remove');
  });

  testWidgets('a manager (not owner) has no Staff entry', (t) async {
    await boot(t, role: 'manager');
    await signIn(t);
    expect(find.byKey(const Key('nav-staff')), findsNothing);
  });

  testWidgets('settings: the owner changes the tax rate (validated first), loyalty and alerts; a cashier only sees the business read-only', (t) async {
    final (server, _) = await boot(t, role: 'owner');
    await signIn(t);
    await t.tap(find.byKey(const Key('open-settings')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('biz-tax')), '150');
    await t.tap(find.byKey(const Key('biz-save')));
    await t.pumpAndSettle();
    expect(find.textContaining('between 0 and 100'), findsOneWidget);
    expect(server.settingsCalls, isEmpty);
    await t.pump(const Duration(seconds: 7));
    await t.enterText(find.byKey(const Key('biz-tax')), '7.5');
    await t.tap(find.byKey(const Key('biz-save')));
    await t.pumpAndSettle();
    expect(server.settingsCalls.single, 'biz:{"name":"Shop One","tax_rate":"7.5"}');
    await t.pump(const Duration(seconds: 7));
    await t.ensureVisible(find.byKey(const Key('loyalty-save')));
    await t.tap(find.byKey(const Key('loyalty-on')));
    await t.tap(find.byKey(const Key('loyalty-save')));
    await t.pumpAndSettle();
    expect(server.settingsCalls.last, 'loyalty:{"enabled":true,"spend_per_point":"10000.00","point_value":"100.00"}');
    await t.pump(const Duration(seconds: 7));
    await t.ensureVisible(find.byKey(const Key('alert-email')));
    expect(find.widgetWithText(TextField, 'ada@x.com'), findsOneWidget, reason: 'the address alerts will go to is shown, not hidden');
    await t.ensureVisible(find.byKey(const Key('alert-on')));
    await t.tap(find.byKey(const Key('alert-on')));
    await t.enterText(find.byKey(const Key('alert-email')), 'not-an-address');
    await t.ensureVisible(find.byKey(const Key('alert-save')));
    await t.tap(find.byKey(const Key('alert-save')));
    await t.pumpAndSettle();
    expect(find.textContaining('address the alerts should go to'), findsOneWidget);
    expect(server.settingsCalls.last.startsWith('alert:'), isFalse, reason: 'nothing is sent with a bad address');
    await t.pump(const Duration(seconds: 7));
    await t.enterText(find.byKey(const Key('alert-email')), 'owner@x.com');
    await t.tap(find.byKey(const Key('alert-save')));
    await t.pumpAndSettle();
    expect(server.settingsCalls.last, 'alert:{"enabled":true,"frequency":"daily","email":"owner@x.com"}');
  });

  testWidgets('settings: a cashier sees the business read-only and no loyalty or alert cards', (t) async {
    await boot(t, role: 'cashier');
    await signIn(t);
    await t.tap(find.byKey(const Key('open-settings')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('biz-save')), findsNothing);
    expect(find.byKey(const Key('loyalty-save')), findsNothing);
    expect(find.byKey(const Key('alert-save')), findsNothing);
    expect(find.byKey(const Key('change-password')), findsOneWidget);
  });

  testWidgets('account: a wrong current password shows the server message; a right one succeeds; another device can be signed out, this one cannot', (t) async {
    final (server, _) = await boot(t, role: 'cashier');
    await signIn(t);
    await t.tap(find.byKey(const Key('open-settings')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('revoke-cur')), findsNothing);
    await t.ensureVisible(find.byKey(const Key('change-password')));
    await t.tap(find.byKey(const Key('change-password')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('pw-current')), 'nope');
    await t.enterText(find.byKey(const Key('pw-new')), 'Brand-New-Pass-77');
    await t.tap(find.byKey(const Key('pw-save')));
    await t.pumpAndSettle();
    expect(find.text('Your current password is wrong.'), findsOneWidget);
    expect(server.settingsCalls, isEmpty);
    await t.pump(const Duration(seconds: 7));
    await t.tap(find.byKey(const Key('change-password')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('pw-current')), 'right');
    await t.enterText(find.byKey(const Key('pw-new')), 'Brand-New-Pass-77');
    await t.tap(find.byKey(const Key('pw-save')));
    await t.pumpAndSettle();
    expect(server.settingsCalls, ['pw']);
    await t.pump(const Duration(seconds: 7));
    await t.ensureVisible(find.byKey(const Key('revoke-old')));
    await t.tap(find.byKey(const Key('revoke-old')));
    await t.pumpAndSettle();
    expect(server.settingsCalls.last, 'revoke');
    expect(find.byKey(const Key('session-old')), findsNothing);
  });

  testWidgets('transfers: send, then count what arrived (bounded), and a shortfall is shown, not hidden', (t) async {
    final (server, _) = await boot(t, role: 'owner', twoOutlets: true);
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-locations')));
    await t.pumpAndSettle();
    expect(find.text('Lekki'), findsOneWidget);
    await t.tap(find.text('Transfers'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('transfer-t1')));
    await t.pumpAndSettle();
    expect(find.text('Not sent yet'), findsOneWidget);
    await t.tap(find.byKey(const Key('tr-dispatch')));
    await t.pumpAndSettle();
    expect(server.trCalls, ['dispatch:true'], reason: 'sent with an operation id');
    expect(find.text('On the way'), findsOneWidget);
    await t.pump(const Duration(seconds: 7));
    await t.tap(find.byKey(const Key('tr-receive')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('tr-recv-ti1')), '9');
    await t.tap(find.byKey(const Key('tr-recv-confirm')));
    await t.pumpAndSettle();
    expect(find.textContaining('between 0 and what was sent'), findsOneWidget);
    expect(server.trReceive, isNull);
    await t.enterText(find.byKey(const Key('tr-recv-ti1')), '3');
    await t.tap(find.byKey(const Key('tr-recv-confirm')));
    await t.pumpAndSettle();
    expect(server.trReceive!['items'], [{'item_id': 'ti1', 'quantity': 3}]);
    expect(find.text('1 unit(s) did not arrive.'), findsOneWidget);
    expect(find.byKey(const Key('tr-receive')), findsNothing);
  });

  testWidgets('a new transfer needs two different outlets and a product; the request names both outlets', (t) async {
    final (server, _) = await boot(t, role: 'owner', twoOutlets: true);
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-locations')));
    await t.pumpAndSettle();
    await t.tap(find.text('Transfers'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('new-transfer')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('tr-save')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('tr-error')), findsOneWidget);
    await t.tap(find.byKey(const Key('tr-add-product')));
    await t.pumpAndSettle();
    await t.tap(find.text('Soap').last);
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('tr-qty-pa')), '2');
    await t.tap(find.byKey(const Key('tr-save')));
    await t.pumpAndSettle();
    expect(server.trCalls.single, 'create:{"from_location_id":"L","to_location_id":"L2","items":[{"product_id":"pa","quantity":2}]}');
  });

  testWidgets('with two outlets the till lets you choose where you sell from; stock and the queued sale follow that outlet', (t) async {
    final (server, c) = await boot(t, role: 'owner', twoOutlets: true);
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-pos')));
    await t.pumpAndSettle();
    expect(find.text('5 in stock'), findsOneWidget);
    await t.tap(find.byKey(const Key('product-pa')));
    await t.pump();
    await t.tap(find.byKey(const Key('pos-outlet')));
    await t.pumpAndSettle();
    await t.tap(find.text('Lekki').last);
    await t.pumpAndSettle();
    expect(c.read(cartProvider).cart.isEmpty, isTrue, reason: 'a cart built against another shelf is not carried over');
    expect(find.text('1 in stock'), findsOneWidget);
    await t.tap(find.byKey(const Key('product-pa')));
    await t.pump();
    await t.tap(find.byKey(const Key('product-pa')));
    await t.pump();
    expect(c.read(cartProvider).cart.quantityOf('pa'), 1, reason: 'only one unit at Lekki');
    await t.tap(find.byKey(const Key('checkout')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('pay-confirm')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('receipt-ok')));
    await t.pumpAndSettle();
    expect((server.pushed.single['payload'] as Map)['outlet_id'], 'L2');
  });

  testWidgets('with one outlet there is no outlet chooser', (t) async {
    await boot(t, role: 'owner');
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-pos')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('pos-outlet')), findsNothing);
  });

  testWidgets('a new owner chooses the kind of business once; the menus then speak that business\'s language', (t) async {
    final (server, _) = await boot(t, role: 'owner', businessType: null);
    await signIn(t);
    expect(find.text('What kind of business do you run?'), findsOneWidget);
    expect(find.byKey(const Key('nav-pos')), findsNothing, reason: 'nothing else until the choice is made');
    await t.tap(find.byKey(const Key('type-save')), warnIfMissed: false);
    expect(server.bizPatches, isEmpty, reason: 'Continue is disabled until something is picked');
    await t.scrollUntilVisible(find.byKey(const Key('type-tailoring')), 200, scrollable: find.byType(Scrollable).first);
    await t.tap(find.byKey(const Key('type-tailoring')));
    await t.pump();
    await t.tap(find.byKey(const Key('type-save')));
    await t.pumpAndSettle();
    expect(server.bizPatches, [{'business_type': 'tailoring'}]);
    expect(find.byKey(const Key('nav-pos')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('nav-inventory')), matching: find.text('Fabrics')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('nav-purchases')), matching: find.text('Buying fabric')), findsOneWidget);
  });

  testWidgets('a service business does not see stock buying or outlets, and its add form starts as a service', (t) async {
    await boot(t, role: 'owner', businessType: 'services');
    await signIn(t);
    expect(find.byKey(const Key('nav-purchases')), findsNothing);
    expect(find.byKey(const Key('nav-locations')), findsNothing);
    await t.tap(find.byKey(const Key('nav-inventory')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('add-product')));
    await t.pumpAndSettle();
    expect(find.text('Quantity in stock now'), findsNothing);
    expect(find.text('Add service'), findsOneWidget);
  });

  testWidgets('an owner whose business has an old, unrecognised type is asked too', (t) async {
    await boot(t, role: 'owner', businessType: 'old_free_text');
    await signIn(t);
    expect(find.text('What kind of business do you run?'), findsOneWidget);
  });

  testWidgets('only an owner is asked; a cashier or manager on an untyped business just works', (t) async {
    await boot(t, role: 'manager', businessType: null);
    await signIn(t);
    expect(find.text('What kind of business do you run?'), findsNothing);
    expect(find.byKey(const Key('nav-pos')), findsOneWidget);
  });

  testWidgets('on a phone the owner starts at Home and reaches every screen through Records, Money and More', (t) async {
    await boot(t, role: 'owner');
    t.view.physicalSize = const Size(400, 900);
    await signIn(t);
    expect(find.byKey(const Key('home-earned')), findsOneWidget, reason: 'owners land on Home');
    await t.tap(find.byKey(const Key('tab-records')));
    await t.pumpAndSettle();
    for (final id in ['pos', 'customers', 'sales', 'inventory', 'purchases']) {
      expect(find.byKey(Key('more-$id')), findsOneWidget, reason: 'records: $id');
    }
    await t.tap(find.byKey(const Key('tab-money')));
    await t.pumpAndSettle();
    for (final id in ['credit', 'expenses', 'profit', 'reports', 'dashboard']) {
      expect(find.byKey(Key('more-$id')), findsOneWidget, reason: 'money: $id');
    }
    await t.tap(find.byKey(const Key('tab-more')));
    await t.pumpAndSettle();
    for (final id in ['staff', 'locations', 'settings', 'sync', 'signout']) {
      expect(find.byKey(Key('more-$id')), findsOneWidget, reason: 'more: $id');
    }
    await t.tap(find.byKey(const Key('tab-records')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('more-customers')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('add-customer')), findsOneWidget);
  });

  testWidgets('the big + offers the everyday actions and opens the right screen', (t) async {
    await boot(t, role: 'owner');
    t.view.physicalSize = const Size(400, 900);
    await signIn(t);
    await t.tap(find.byKey(const Key('quick-add')));
    await t.pumpAndSettle();
    for (final k in ['sale', 'item', 'customer', 'expense']) {
      expect(find.byKey(Key('qa-$k')), findsOneWidget, reason: k);
    }
    expect(find.byKey(const Key('qa-payment')), findsNothing, reason: 'a shop gets its own list; recording payments lives under Money');
    await t.tap(find.byKey(const Key('qa-customer')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('add-customer')), findsOneWidget);
  });

  testWidgets('Home: the server numbers, what is owed, what needs attention; offline it says so and the shortcuts still work', (t) async {
    final (server, _) = await boot(t, role: 'owner');
    t.view.physicalSize = const Size(400, 2600);
    await signIn(t);
    expect(t.widget<Text>(find.byKey(const Key('home-earned'))).data, '₦70.00', reason: 'earned = what the server says was collected, in the business currency');
    expect(find.textContaining('250.00'), findsOneWidget, reason: 'owed to you');
    expect(find.text('Payments overdue'), findsOneWidget);
    expect(find.text('Running low'), findsOneWidget);
    expect(find.text('Out of stock'), findsOneWidget);
    expect(find.byKey(const Key('home-setup')), findsOneWidget, reason: 'a new business gets the checklist');
    expect(find.byKey(const Key('tile-sale')), findsOneWidget);
    server.offline = true;
    await t.tap(find.byKey(const Key('tab-records')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('tab-home')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('tile-sale')), findsOneWidget);
  });

  testWidgets('a receipt can be sent from the sales list: the server PDF is saved, then handed to the share sheet with a plain message', (t) async {
    final saved = <String, List<int>>{};
    final shared = <(String, String)>[];
    final (_, _) = await boot(t, extra: [
      receiptSaverProvider.overrideWithValue((name, bytes) async {
        saved[name] = bytes;
        return '/docs/$name';
      }),
      receiptSharerProvider.overrideWithValue((path, msg) async => shared.add((path, msg))),
    ]);
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-sales')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('share-s1')));
    await t.pumpAndSettle();
    expect(saved.keys.single, 'receipt-R-0001.pdf');
    expect(shared.single, ('/docs/receipt-R-0001.pdf', 'Receipt R-0001 from Shop One'));
  });

  testWidgets('a cashier on a phone has three screens and no More', (t) async {
    await boot(t, role: 'cashier');
    t.view.physicalSize = const Size(400, 800);
    await signIn(t);
    expect(find.byKey(const Key('nav-more')), findsNothing);
  });

  testWidgets('adding a product sends exactly what was typed, prices as 2-decimal money, then returns to the list', (t) async {
    final (server, _) = await boot(t, role: 'owner');
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-inventory')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('add-product')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('pf-name')), 'Ankara fabric');
    await t.enterText(find.byKey(const Key('pf-price')), '4500');
    await t.enterText(find.byKey(const Key('pf-cost')), '3000.5');
    await t.enterText(find.byKey(const Key('pf-opening')), '12');
    await t.ensureVisible(find.byKey(const Key('pf-save')));
    await t.tap(find.byKey(const Key('pf-save')));
    await t.pumpAndSettle();
    expect(server.productPosts.single, {'name': 'Ankara fabric', 'item_type': 'product', 'selling_price': '4500.00', 'cost_price': '3000.50', 'reorder_level': 5, 'stock_quantity': 12});
    expect(find.byKey(const Key('add-product')), findsOneWidget, reason: 'back on the list');
  });

  testWidgets('a price that is not a number is refused on the phone, nothing is sent', (t) async {
    final (server, _) = await boot(t, role: 'owner');
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-inventory')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('add-product')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('pf-name')), 'Thing');
    await t.enterText(find.byKey(const Key('pf-price')), '12abc');
    await t.ensureVisible(find.byKey(const Key('pf-save')));
    await t.tap(find.byKey(const Key('pf-save')));
    await t.pumpAndSettle();
    expect(find.textContaining('must be a number'), findsOneWidget);
    expect(server.productPosts, isEmpty);
  });

  testWidgets('stock is changed only through "Adjust stock" with a reason, never by typing over it', (t) async {
    final (server, _) = await boot(t, role: 'owner');
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-inventory')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('stock-pa')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('pf-opening')), findsNothing, reason: 'no free stock field when editing');
    await t.tap(find.byKey(const Key('pf-adjust')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('adj-qty')), '9');
    await t.tap(find.byKey(const Key('adj-save')));
    await t.pumpAndSettle();
    final adj = server.productPosts.single['adjust'] as Map;
    expect([adj['product_id'], adj['location_id'], adj['new_quantity'], adj['reason']], ['pa', 'L', 9, 'count']);
  });

  // ================================================================= tailoring pack
  String? balanceOf(WidgetTester t) => t.widget<Text>(find.descendant(of: find.byKey(const Key('od-balance')), matching: find.byType(Text)).last).data;

  Future<void> openOrder(WidgetTester t) async {
    await t.tap(find.byKey(const Key('nav-orders')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('order-o1')));
    await t.pumpAndSettle();
  }

  testWidgets('tailoring: Orders is there for a tailor (first under Records on a phone) and not for other kinds of business', (t) async {
    await boot(t, role: 'owner', businessType: 'tailoring');
    t.view.physicalSize = const Size(400, 900);
    await signIn(t);
    await t.tap(find.byKey(const Key('tab-records')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('more-orders')), findsOneWidget);
    await t.tap(find.byKey(const Key('quick-add')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('qa-order')), findsOneWidget);
  });

  testWidgets('a phone shop has no Orders anywhere', (t) async {
    await boot(t, role: 'owner', businessType: 'electronics');
    await signIn(t);
    expect(find.byKey(const Key('nav-orders')), findsNothing);
  });

  testWidgets('order detail: the money comes from the server, a stage can change, collecting with a balance is refused in plain words, and an order with money on it cannot be cancelled', (t) async {
    final (server, _) = await boot(t, role: 'owner', businessType: 'tailoring');
    await signIn(t);
    await openOrder(t);
    expect(find.text('Agbada, 2 pieces'), findsOneWidget);
    expect(balanceOf(t), '₦25,000.00');
    expect(find.byKey(const Key('od-cancel')), findsNothing, reason: 'money has been received');
    await t.tap(find.byKey(const Key('stage-sewing')));
    await t.pumpAndSettle();
    expect(server.orderStage, 'sewing');
    await t.tap(find.byKey(const Key('stage-collected')));
    await t.pumpAndSettle();
    expect(find.textContaining('Collect the remaining 25000.00 first'), findsOneWidget);
    expect(server.orderStage, 'sewing', reason: 'the refused change did not happen');
  });

  testWidgets('a payment retried after the connection dropped uses the SAME operation id, so it is taken once; a different amount is a different payment', (t) async {
    final (server, _) = await boot(t, role: 'owner', businessType: 'tailoring');
    await signIn(t);
    await openOrder(t);
    Future<void> pay(String amount) async {
      await t.tap(find.byKey(const Key('od-pay')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('pay-amount')), amount);
      await t.tap(find.byKey(const Key('pay-save')));
      await t.pumpAndSettle();
    }

    server.dropOrderCalls = 1; // the server records it, then the connection drops before the app hears
    await pay('5000');
    expect(find.textContaining('Offline'), findsOneWidget);
    expect(balanceOf(t), '₦25,000.00', reason: 'the app did not pretend it worked');
    await pay('5000');
    final calls = server.orderPosts.where((p) => p.containsKey('payment')).map((p) => p['payment'] as Map).toList();
    expect(calls.length, 2);
    expect(calls[0]['client_operation_id'], calls[1]['client_operation_id'], reason: 'same intention, same id');
    expect(calls[0], {'amount': '5000.00', 'method': 'cash', 'client_operation_id': calls[0]['client_operation_id']});
    expect(server.paidMinor, 2000000, reason: 'taken once, not twice');
    expect(balanceOf(t), '₦20,000.00');
    await pay('1000');
    final third = server.orderPosts.last['payment'] as Map;
    expect(third['client_operation_id'], isNot(calls[0]['client_operation_id']));
    expect(server.paidMinor, 2100000);
  });

  testWidgets('a bad payment amount is refused on the phone and nothing is sent', (t) async {
    final (server, _) = await boot(t, role: 'owner', businessType: 'tailoring');
    await signIn(t);
    await openOrder(t);
    await t.tap(find.byKey(const Key('od-pay')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('pay-amount')), '12abc');
    await t.tap(find.byKey(const Key('pay-save')));
    await t.pumpAndSettle();
    expect(find.textContaining('Enter the amount as a number'), findsOneWidget);
    expect(server.orderPosts, isEmpty);
  });

  Future<void> fillNewOrder(WidgetTester t, {String price = '40000'}) async {
    await t.tap(find.byKey(const Key('nav-orders')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('add-order')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('of-customer')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('cp-c1')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('of-title')), 'Agbada, 2 pieces');
    await t.enterText(find.byKey(const Key('of-price')), price);
    await t.enterText(find.byKey(const Key('of-deposit')), '15000');
    await t.tap(find.byKey(const Key('due-week')));
    await t.pump();
    await t.ensureVisible(find.byKey(const Key('of-save')));
  }

  testWidgets('a new order sends exactly what was typed with one operation id; a dropped connection then a second Save cannot make a second order', (t) async {
    final (server, _) = await boot(t, role: 'owner', businessType: 'tailoring');
    await signIn(t);
    await fillNewOrder(t);
    server.dropOrderCalls = 1;
    await t.tap(find.byKey(const Key('of-save')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('of-save')), findsOneWidget, reason: 'still on the form after the failure');
    await t.tap(find.byKey(const Key('of-save')));
    await t.pumpAndSettle();
    expect(server.orderPosts.length, 2);
    final a = server.orderPosts[0], b = server.orderPosts[1];
    expect(a['client_operation_id'], b['client_operation_id']);
    expect(server.seenOps.length, 1, reason: 'the server saw one operation');
    expect({...a}..remove('client_operation_id')..remove('due_date'), {'customer_id': 'c1', 'title': 'Agbada, 2 pieces', 'total_amount': '40000.00', 'deposit_amount': '15000.00', 'deposit_method': 'cash'});
    expect(a['due_date'], matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
    expect(find.byKey(const Key('add-order')), findsOneWidget, reason: 'back on the list after success');
  });

  testWidgets('changing the price after a failed attempt is a different request, so it gets a new operation id', (t) async {
    final (server, _) = await boot(t, role: 'owner', businessType: 'tailoring');
    await signIn(t);
    await fillNewOrder(t);
    server.dropOrderCalls = 1;
    await t.tap(find.byKey(const Key('of-save')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('of-price')), '42000');
    await t.ensureVisible(find.byKey(const Key('of-save')));
    await t.tap(find.byKey(const Key('of-save')));
    await t.pumpAndSettle();
    expect(server.orderPosts[0]['client_operation_id'], isNot(server.orderPosts[1]['client_operation_id']));
    expect(server.orderPosts[1]['total_amount'], '42000.00');
  });

  testWidgets('a deposit bigger than the price is refused before anything is sent', (t) async {
    final (server, _) = await boot(t, role: 'owner', businessType: 'tailoring');
    await signIn(t);
    await fillNewOrder(t, price: '10000');
    await t.tap(find.byKey(const Key('of-save')));
    await t.pumpAndSettle();
    expect(find.textContaining('deposit cannot be more than the price'), findsOneWidget);
    expect(server.orderPosts, isEmpty);
  });

  testWidgets('measurements: pick a garment, fill only some boxes, add your own; the server gets clean fields', (t) async {
    final (server, _) = await boot(t, role: 'owner', businessType: 'tailoring');
    t.view.physicalSize = const Size(1200, 3000);
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-customers')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('customer-c1')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('cust-measure')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('measurements-empty')), findsOneWidget);
    await t.tap(find.byKey(const Key('add-measurement')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('mf-Neck')), '15.5');
    await t.enterText(find.byKey(const Key('mf-Chest')), '40');
    await t.tap(find.byKey(const Key('mf-add-custom')));
    await t.pump();
    await t.enterText(find.byKey(const Key('mf-custom-name-0')), 'Agbada length');
    await t.enterText(find.byKey(const Key('mf-custom-value-0')), '58');
    await t.ensureVisible(find.byKey(const Key('mf-save')));
    await t.tap(find.byKey(const Key('mf-save')));
    await t.pumpAndSettle();
    expect(server.measurementPosts.single, {'customer_id': 'c1', 'label': "Men's", 'unit': 'in', 'fields': {'Neck': '15.5', 'Chest': '40', 'Agbada length': '58'}});
  });

  testWidgets('measurements: an empty form is refused without calling the server', (t) async {
    final (server, _) = await boot(t, role: 'owner', businessType: 'tailoring');
    t.view.physicalSize = const Size(1200, 3000);
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-customers')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('customer-c1')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('cust-measure')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('add-measurement')));
    await t.pumpAndSettle();
    await t.ensureVisible(find.byKey(const Key('mf-save')));
    await t.tap(find.byKey(const Key('mf-save')));
    await t.pumpAndSettle();
    expect(find.text('Fill in at least one measurement.'), findsOneWidget);
    expect(server.measurementPosts, isEmpty);
  });

  testWidgets('Home for a tailor shows the orders picture from the server, flags overdue work and shares an order as text', (t) async {
    final shared = <String>[];
    final (_, _) = await boot(t, role: 'owner', businessType: 'tailoring', extra: [textSharerProvider.overrideWithValue((text) async => shared.add(text))]);
    t.view.physicalSize = const Size(400, 1400);
    await signIn(t);
    expect(find.byKey(const Key('home-orders')), findsOneWidget);
    expect(find.text('Orders overdue'), findsOneWidget);
    expect(t.widget<Text>(find.byKey(const Key('home-orders-received'))).data, contains('₦15,000.00'));
    expect(find.textContaining('₦25,000.00'), findsWidgets);
    await t.tap(find.byKey(const Key('home-orders')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('order-o1')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('od-share')));
    await t.pumpAndSettle();
    expect(shared.single, contains('ORD-0001'));
    expect(shared.single, contains('still owed ₦25,000.00'));
  });

  // ================================================================= each kind of business gets its own experience
  /// A finished checklist step stays on the card, struck through.
  bool stepDone(WidgetTester t, String label) => t.widget<Text>(find.text(label)).style?.decoration == TextDecoration.lineThrough;

  testWidgets('every family of business has its own Home: cards, shortcuts and checklist are all different', (t) async {
    final fam = <String, (List<String>, List<String>, List<String>)>{};
    for (final k in ['retail', 'pharmacy', 'beauty', 'services', 'tailoring']) {
      final p = BusinessProfile.of(k);
      fam[k] = (p.homeCards, p.tiles, p.setupSteps);
    }
    for (final a in fam.keys) {
      for (final b in fam.keys) {
        if (a.compareTo(b) < 0) expect(fam[a], isNot(fam[b]), reason: '$a and $b would look the same');
      }
    }
    expect(BusinessProfile.of('pharmacy').homeCards.first, 'expiring');
    expect(BusinessProfile.of('services').homeCards, ['unpaid']);
    expect(BusinessProfile.of('tailoring').homeCards.first, 'orders');
    expect(BusinessProfile.of('retail').homeCards, contains('bestsellers'));
    for (final k in ['supermarket', 'electronics', 'clothing', 'hardware', 'bookstore', 'automotive', 'general_store']) {
      expect(BusinessProfile.of(k).family, Family.retail, reason: k);
    }
  });

  Future<void> homeFor(WidgetTester t, String type, {double height = 2200}) async {
    await boot(t, role: 'owner', businessType: type);
    t.view.physicalSize = Size(420, height);
    await signIn(t);
  }

  testWidgets('RETAIL Home: stock with its value, best sellers, owed; shop shortcuts; cost-price and bank-details steps', (t) async {
    await homeFor(t, 'retail');
    expect(find.byKey(const Key('home-stock')), findsOneWidget);
    expect(find.textContaining('₦5,000.00 at cost'), findsOneWidget);
    expect(find.byKey(const Key('home-best')), findsOneWidget);
    expect(find.text('Soap'), findsWidgets);
    expect(find.byKey(const Key('home-owed')), findsOneWidget);
    for (final k in ['sale', 'item', 'stock', 'customer', 'expense', 'reports']) {
      expect(find.byKey(Key('tile-$k')), findsOneWidget, reason: k);
    }
    expect(find.byKey(const Key('home-expiry')), findsNothing);
    expect(find.byKey(const Key('home-unpaid')), findsNothing);
    expect(find.text('Add cost prices so your profit is real'), findsOneWidget);
    expect(find.text('Add your logo'), findsOneWidget);
  });

  testWidgets('PHARMACY Home: the expiry check comes first, expired stock is flagged, medicines are called medicines', (t) async {
    await homeFor(t, 'pharmacy');
    expect(find.byKey(const Key('home-expiry')), findsOneWidget);
    expect(find.text('Expired medicines'), findsOneWidget);
    expect(find.textContaining('Amoxicillin 500mg · expired 27 day(s) ago'), findsOneWidget);
    expect(find.textContaining('Paracetamol · 43 day(s) left'), findsOneWidget);
    expect(find.byKey(const Key('tile-expiry')), findsOneWidget);
    expect(find.text('Add medicine'), findsOneWidget);
    expect(find.text('Receive stock'), findsOneWidget);
    expect(stepDone(t, 'Add expiry dates to your medicines'), isTrue, reason: 'there are expiry dates already, so that step is done');
    expect(find.byKey(const Key('home-best')), findsNothing);
  });

  testWidgets('PHARMACY with no expiry dates yet explains what to do instead of showing an empty card', (t) async {
    final (server, _) = await boot(t, role: 'owner', businessType: 'pharmacy');
    server.expiringRows = [];
    t.view.physicalSize = const Size(420, 2200);
    await signIn(t);
    expect(find.byKey(const Key('home-expiry-empty')), findsOneWidget);
    expect(find.text('Add expiry dates to your medicines'), findsOneWidget);
  });

  testWidgets('PROFESSIONAL SERVICES Home: unpaid invoices lead, "Collected", clients and invoices, no stock anywhere', (t) async {
    await homeFor(t, 'services');
    expect(find.byKey(const Key('home-unpaid')), findsOneWidget);
    expect(find.textContaining('₦250.00'), findsWidgets);
    expect(find.text('Collected this month'), findsOneWidget);
    expect(find.text('Invoices overdue'), findsOneWidget);
    expect(find.byKey(const Key('home-stock')), findsNothing);
    expect(find.text('Running low'), findsNothing);
    for (final k in ['invoice', 'payment', 'customer', 'service']) {
      expect(find.byKey(Key('tile-$k')), findsOneWidget, reason: k);
    }
    expect(find.text('New client'), findsOneWidget);
    expect(stepDone(t, 'Send your first invoice'), isTrue, reason: 'there are sales on record already');
    expect(stepDone(t, 'Add your first service'), isTrue, reason: 'the sample catalogue already has a service');
    expect(stepDone(t, 'Add your first client'), isFalse, reason: 'no clients yet, and the step is worded for this trade');
  });

  testWidgets('BEAUTY Home: most booked & sold, clients, add a service or a product; Services and Products are separate lists', (t) async {
    await homeFor(t, 'beauty');
    expect(find.text('Most booked & sold this month'), findsOneWidget);
    expect(find.byKey(const Key('tile-service')), findsOneWidget);
    expect(find.text('New client'), findsOneWidget);
    await t.tap(find.byKey(const Key('tab-records')));
    await t.pumpAndSettle();
    expect(find.text('Clients'), findsOneWidget);
    await t.tap(find.byKey(const Key('more-inventory')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('inv-kind')), findsOneWidget);
    expect(find.text('Delivery'), findsOneWidget, reason: 'opens on Services');
    expect(find.text('Soap'), findsNothing);
    await t.tap(find.text('Products'));
    await t.pumpAndSettle();
    expect(find.text('Soap'), findsOneWidget);
    expect(find.text('Delivery'), findsNothing);
  });

  testWidgets('TAILORING Home still leads with orders and has its own checklist', (t) async {
    await homeFor(t, 'tailoring');
    expect(find.byKey(const Key('home-orders')), findsOneWidget);
    expect(find.byKey(const Key('tile-order')), findsOneWidget);
    expect(stepDone(t, 'Open your first order'), isTrue, reason: 'there are open orders already');
  });

  testWidgets('"Skip for now" hides the checklist and it stays hidden', (t) async {
    await homeFor(t, 'retail');
    await t.tap(find.byKey(const Key('setup-skip')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('home-setup')), findsNothing);
  });

  // ---- setup: business details (logo, bank details, contact)
  testWidgets('Business details: the owner adds logo, phone, address and bank details; ALL fields are sent back; the checklist then ticks itself', (t) async {
    final (server, _) = await boot(t, role: 'owner', businessType: 'retail', extra: [logoPickerProvider.overrideWithValue(() async => 'data:image/png;base64,iVBORw0KGgo=')]);
    t.view.physicalSize = const Size(420, 2400);
    await signIn(t);
    expect(find.text('Add your bank details so customers know how to pay'), findsOneWidget);
    await t.tap(find.text('Add your bank details so customers know how to pay'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('bd-logo')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('bd-phone')), '08031234567');
    await t.enterText(find.byKey(const Key('bd-address')), '12 Market Road, Lagos');
    await t.enterText(find.byKey(const Key('bd-pay')), 'GTBank · 0123456789 · Ada Stores');
    await t.ensureVisible(find.byKey(const Key('bd-save')));
    await t.tap(find.byKey(const Key('bd-save')));
    await t.pumpAndSettle();
    expect(server.brandingPuts.single, {'logo_data': 'data:image/png;base64,iVBORw0KGgo=', 'phone': '08031234567', 'email': null, 'address': '12 Market Road, Lagos', 'payment_details': 'GTBank · 0123456789 · Ada Stores', 'footer_note': null});
    expect(stepDone(t, 'Add your bank details so customers know how to pay'), isTrue, reason: 'ticked off after saving');
    expect(stepDone(t, 'Add your logo'), isTrue);
    expect(stepDone(t, 'Add your first customer'), isFalse, reason: 'steps that are not done stay open');
  });

  testWidgets('Business details: a manager can read them but cannot change them', (t) async {
    final (server, _) = await boot(t, role: 'manager', businessType: 'retail');
    server.branding = {...server.branding, 'phone': '0803'};
    t.view.physicalSize = const Size(420, 2000);
    await signIn(t);
    await t.tap(find.byKey(const Key('tab-more')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('more-details')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('bd-readonly')), findsOneWidget);
    expect(find.byKey(const Key('bd-save')), findsNothing);
  });

  // ---- trade details on the item form
  testWidgets('PHARMACY product form: expiry date and batch are sent as details', (t) async {
    final (server, _) = await boot(t, role: 'owner', businessType: 'pharmacy');
    t.view.physicalSize = const Size(1200, 3000);
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-inventory')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('add-product')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('pf-name')), 'Amoxicillin 500mg');
    await t.enterText(find.byKey(const Key('pf-price')), '500');
    await t.enterText(find.byKey(const Key('pf-opening')), '20');
    await t.enterText(find.byKey(const Key('pf-batch')), 'B-2041');
    await t.tap(find.byKey(const Key('pf-expiry')));
    await t.pumpAndSettle();
    await t.tap(find.text('OK'));
    await t.pumpAndSettle();
    await t.ensureVisible(find.byKey(const Key('pf-save')));
    await t.tap(find.byKey(const Key('pf-save')));
    await t.pumpAndSettle();
    final d = server.productPosts.single['details'] as Map;
    expect(d['batch_no'], 'B-2041');
    expect(d['expiry_date'], matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
    expect(d.containsKey('duration_minutes'), isFalse, reason: 'duration belongs to services');
  });

  testWidgets('SERVICES product form: duration and how it is charged are sent; a silly duration is refused first', (t) async {
    final (server, _) = await boot(t, role: 'owner', businessType: 'services');
    t.view.physicalSize = const Size(1200, 3000);
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-inventory')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('add-product')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('pf-opening')), findsNothing, reason: 'a service has no stock');
    await t.enterText(find.byKey(const Key('pf-name')), 'Website audit');
    await t.enterText(find.byKey(const Key('pf-price')), '25000');
    await t.enterText(find.byKey(const Key('pf-duration')), '3');
    await t.ensureVisible(find.byKey(const Key('pf-save')));
    await t.tap(find.byKey(const Key('pf-save')));
    await t.pumpAndSettle();
    expect(find.textContaining('between 5 and 1440 minutes'), findsOneWidget);
    expect(server.productPosts, isEmpty);
    await t.enterText(find.byKey(const Key('pf-duration')), '90');
    await t.tap(find.byKey(const Key('pf-rate')));
    await t.pumpAndSettle();
    await t.tap(find.text('Per hour').last);
    await t.pumpAndSettle();
    await t.ensureVisible(find.byKey(const Key('pf-save')));
    await t.tap(find.byKey(const Key('pf-save')));
    await t.pumpAndSettle();
    expect(server.productPosts.single['details'], {'duration_minutes': 90, 'rate_unit': 'hour'});
  });

  testWidgets('The pharmacy has an Expiry check screen; other businesses do not', (t) async {
    await boot(t, role: 'owner', businessType: 'pharmacy');
    await signIn(t);
    await t.tap(find.byKey(const Key('nav-expiry')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('expiry-pa')), findsOneWidget);
    expect(find.text('Expired'), findsOneWidget);
  });

  testWidgets('a shop has no Expiry check', (t) async {
    await boot(t, role: 'owner', businessType: 'retail');
    await signIn(t);
    expect(find.byKey(const Key('nav-expiry')), findsNothing);
  });

  // ================================================================= sign in with Google
  Future<(FakeServer, _FakeGoogle)> googleBoot(WidgetTester t, {bool enabled = true, Object token = 'google-id-token-1234567890', String result = 'ok'}) async {
    final fake = _FakeGoogle(token);
    final (server, _) = await boot(t, role: 'owner', extra: [googleTokenSourceProvider.overrideWithValue(fake)], googleEnabled: enabled, googleResult: result);
    return (server, fake);
  }

  testWidgets('the Google button is hidden while the server has Google switched off', (t) async {
    await googleBoot(t, enabled: false);
    expect(find.byKey(const Key('login-submit')), findsOneWidget);
    expect(find.byKey(const Key('login-google')), findsNothing);
  });

  testWidgets('with Google on, the button signs in: the phone asks Google with the server\'s client id, and sends only the token to the server', (t) async {
    final (server, fake) = await googleBoot(t);
    await t.tap(find.byKey(const Key('login-google')));
    await t.pumpAndSettle();
    expect(fake.asked, ['web-client.apps.googleusercontent.com']);
    expect(server.googleBodies.single['id_token'], 'google-id-token-1234567890');
    expect(Set<String>.from(server.googleBodies.single.keys), {'id_token', 'device'}, reason: 'no e-mail or name is sent from the phone: the server reads them from the verified token');
    expect(find.byKey(const Key('login-google')), findsNothing, reason: 'signed in, past the login screen');
    expect(find.byKey(const Key('nav-pos')), findsOneWidget);
  });

  testWidgets('cancelling Google is not an error: back to the login screen with no message', (t) async {
    final (server, _) = await googleBoot(t, token: GoogleSignInProblem('Sign-in was cancelled.', cancelled: true));
    await t.tap(find.byKey(const Key('login-google')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('login-message')), findsNothing);
    expect(find.byKey(const Key('login-google')), findsOneWidget);
    expect(server.googleBodies, isEmpty);
  });

  testWidgets('if Google fails on the phone, the message says so and e-mail sign-in is still offered', (t) async {
    await googleBoot(t, token: GoogleSignInProblem('Google sign-in did not work on this phone. You can still sign in with your e-mail and password.'));
    await t.tap(find.byKey(const Key('login-google')));
    await t.pumpAndSettle();
    expect(find.textContaining('You can still sign in with your e-mail'), findsOneWidget);
    expect(find.byKey(const Key('login-submit')), findsOneWidget);
  });

  testWidgets('a refusal from the server (e.g. Google e-mail not verified) is shown in its own words', (t) async {
    await googleBoot(t, result: 'unverified');
    await t.tap(find.byKey(const Key('login-google')));
    await t.pumpAndSettle();
    expect(find.textContaining('has not verified its e-mail address'), findsOneWidget);
    expect(find.byKey(const Key('login-google')), findsOneWidget);
  });
}

class _FakeGoogle implements GoogleIdTokenSource {
  _FakeGoogle(this.result);
  final Object result; // a token (String) or a GoogleSignInProblem to throw
  final asked = <String>[];
  @override
  Future<String> idToken(String serverClientId) async {
    asked.add(serverClientId);
    if (result is GoogleSignInProblem) throw result as GoogleSignInProblem;
    return result as String;
  }
}
