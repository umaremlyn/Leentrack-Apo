import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/business_type.dart';
import '../../app/providers.dart';
import '../../core/business_profile.dart';
import '../../core/money.dart';
import '../../core/theme.dart';
import '../common/online.dart';

/// The first screen. What it shows depends on the kind of business (see core/business_profile.dart): a pharmacy sees what is about to expire,
/// a professional-services firm sees unpaid invoices, a tailor sees orders in progress, a shop sees stock and best sellers.
/// Every number comes from the server (never recomputed here). Offline, the shortcuts and the checklist still work.
class TodayScreen extends ConsumerStatefulWidget {
  const TodayScreen({super.key, required this.onGo, required this.onAddItem, required this.onAddService, required this.onOpenDetails});

  /// Open a screen by its navigation id.
  final ValueChanged<String> onGo;
  final VoidCallback onAddItem;
  final VoidCallback onAddService;

  /// Open the "Business details" (logo, bank details, contact) screen.
  final Future<void> Function() onOpenDetails;

  @override
  ConsumerState<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends ConsumerState<TodayScreen> {
  Map<String, dynamic>? _d; // dashboard
  Map<String, dynamic>? _orders; // orders summary (tailoring)
  List<Map<String, dynamic>>? _expiring; // medicines (pharmacy)
  Map<String, dynamic> _expiryMeta = const {};
  Map<String, dynamic>? _branding; // logo / bank details / contact (setup checklist)
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final client = ref.read(sessionProvider).work!.client;
    final profile = ref.read(businessProfileProvider);
    final bid = ref.read(sessionProvider).work!.membership.businessId;
    try {
      _d = Map<String, dynamic>.from((await client.get('/dashboard')).data as Map);
      _error = null;
    } catch (e) {
      _error = explain(e);
    }
    // everything below is optional: if one call fails, only its card is missing and the rest of Home carries on
    Future<void> optional(Future<void> Function() f) async {
      try {
        await f();
      } catch (_) {}
    }

    if (_d != null) {
      await optional(() async => _branding = Map<String, dynamic>.from((await client.get('/businesses/$bid/branding')).data as Map));
      if (profile.hasOrders) await optional(() async => _orders = Map<String, dynamic>.from((await client.get('/orders/summary')).data as Map));
      if (profile.hasExpiry) {
        await optional(() async {
          final r = await client.get('/products/expiring', query: {'days': 730});
          _expiring = (r.data as List).cast<Map<String, dynamic>>();
          _expiryMeta = r.meta;
        });
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  String _hello() {
    final h = DateTime.now().hour;
    return h < 12 ? 'Good morning' : (h < 17 ? 'Good afternoon' : 'Good evening');
  }

  static double _num(Object? v) => double.tryParse('${v ?? 0}') ?? 0;

  @override
  Widget build(BuildContext context) {
    final w = ref.watch(sessionProvider).work!;
    final profile = ref.watch(businessProfileProvider);
    ref.watch(syncProvider);
    final sym = currencySymbol(w.membership.currency);
    String money(Object? v) => '$sym${Cents.pretty(Cents.parse('${v ?? '0'}'))}';
    final m = Map<String, dynamic>.from(_d?['metrics'] as Map? ?? {});
    final today = Map<String, dynamic>.from(_d?['today'] as Map? ?? {});
    final credit = Map<String, dynamic>.from(_d?['credit'] as Map? ?? {});
    final inv = Map<String, dynamic>.from(_d?['inventory'] as Map? ?? {});
    final top = ((_d?['top_products'] as List?) ?? const []).cast<Map<String, dynamic>>();
    final first = (w.user.name ?? '').trim().split(' ').first;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final ord = _orders;
    final expiredCount = (_expiryMeta['expired'] ?? 0) as int;

    // ---- what needs the owner's attention, most urgent first
    final needs = <(IconData, String, String, String)>[
      if (profile.hasExpiry && expiredCount > 0) (Icons.warning_amber_rounded, 'Expired medicines', '$expiredCount item(s) still in stock, take them off the shelf', 'expiry'),
      if (ord != null && (ord['overdue'] ?? 0) != 0) (Icons.event_busy, 'Orders overdue', '${ord['overdue']} order(s) past their due date', 'orders'),
      if (_num(credit['overdue']) > 0) (Icons.schedule, profile.family == Family.services ? 'Invoices overdue' : 'Payments overdue', '${money(credit['overdue'])} from ${credit['customers_owing'] ?? 0} ${profile.customerPlural.toLowerCase()}', 'credit'),
      if (profile.tracksStock && (inv['low_stock'] ?? 0) != 0) (Icons.inventory_2_outlined, 'Running low', '${inv['low_stock']} item(s) to reorder', 'inventory'),
      if (profile.tracksStock && (inv['out_of_stock'] ?? 0) != 0) (Icons.remove_shopping_cart_outlined, 'Out of stock', '${inv['out_of_stock']} item(s)', 'inventory'),
    ];

    // ---- cards, in the order this kind of business cares about
    Widget? card(String id) {
      switch (id) {
        case 'owed':
          if (_d == null || _num(credit['outstanding']) <= 0) return null;
          return Card(
            child: ListTile(
              key: const Key('home-owed'),
              leading: CircleAvatar(backgroundColor: scheme.tertiaryContainer, child: Icon(Icons.account_balance_wallet_outlined, color: scheme.onTertiaryContainer)),
              title: const Text('Owed to you', style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text('${credit['customers_owing'] ?? 0} ${profile.customerPlural.toLowerCase()}'),
              trailing: Text(money(credit['outstanding']), style: text.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
              onTap: () => widget.onGo('credit'),
            ),
          );
        case 'unpaid':
          if (_d == null) return null;
          final owed = _num(credit['outstanding']);
          return Card(
            key: const Key('home-unpaid'),
            child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => widget.onGo('credit'),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [Expanded(child: Text('Unpaid invoices', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700))), const Icon(Icons.chevron_right)]),
                  const SizedBox(height: 6),
                  if (owed <= 0)
                    Row(children: [Icon(Icons.check_circle, color: AppTheme.success), const SizedBox(width: 8), const Text('Everything you have invoiced is paid.')])
                  else ...[
                    Text(money(credit['outstanding']), style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800, color: AppTheme.warning)),
                    Text('${credit['open_sales'] ?? 0} invoice(s) from ${credit['customers_owing'] ?? 0} ${profile.customerPlural.toLowerCase()}${_num(credit['overdue']) > 0 ? ' · ${money(credit['overdue'])} overdue' : ''}', style: text.bodySmall),
                  ],
                ]),
              ),
            ),
          );
        case 'stock':
          if (_d == null || !profile.tracksStock || (inv['active_items'] ?? 0) == 0) return null;
          return Card(
            key: const Key('home-stock'),
            child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => widget.onGo('inventory'),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [Expanded(child: Text(profile.family == Family.pharmacy ? 'Medicines in stock' : 'Stock', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700))), const Icon(Icons.chevron_right)]),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(child: _Stat('${inv['active_items'] ?? 0}', 'items')),
                    Expanded(child: _Stat('${inv['low_stock'] ?? 0}', 'running low', color: (inv['low_stock'] ?? 0) != 0 ? AppTheme.warning : null)),
                    Expanded(child: _Stat('${inv['out_of_stock'] ?? 0}', 'out of stock', color: (inv['out_of_stock'] ?? 0) != 0 ? scheme.error : null)),
                  ]),
                  if (inv['value_at_cost'] != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text('Worth ${money(inv['value_at_cost'])} at cost · ${money(inv['value_at_retail'])} at selling price', key: const Key('home-stock-value'), style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant))),
                ]),
              ),
            ),
          );
        case 'bestsellers':
          if (_d == null || top.isEmpty) return null;
          return Card(
            key: const Key('home-best'),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(profile.family == Family.beauty ? 'Most booked & sold this month' : 'Best sellers this month', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                for (final p in top.take(3)) ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: const Icon(Icons.trending_up, size: 20), title: Text('${p['name']}'), subtitle: Text('${p['quantity']} sold'), trailing: Text(money(p['revenue']), style: const TextStyle(fontWeight: FontWeight.w700))),
              ]),
            ),
          );
        case 'orders':
          if (ord == null) return null;
          return Card(
            key: const Key('home-orders'),
            child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => widget.onGo('orders'),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [Expanded(child: Text('Orders', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700))), const Icon(Icons.chevron_right)]),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(child: _Stat('${ord['open'] ?? 0}', 'in progress')),
                    Expanded(child: _Stat('${ord['due_this_week'] ?? 0}', 'due this week')),
                    Expanded(child: _Stat(money(ord['owed']), 'owed on orders')),
                  ]),
                  const SizedBox(height: 6),
                  Text('Received on orders this month: ${money(ord['received_this_month'])}', key: const Key('home-orders-received'), style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
                ]),
              ),
            ),
          );
        case 'expiring':
          final rows = _expiring;
          if (rows == null) return null;
          final soon = rows.where((r) => r['status'] == 'soon' && (r['days_left'] as int) <= 90).toList();
          final expired = rows.where((r) => r['status'] == 'expired').toList();
          return Card(
            key: const Key('home-expiry'),
            child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => widget.onGo('expiry'),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [Expanded(child: Text('Expiry check', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700))), const Icon(Icons.chevron_right)]),
                  const SizedBox(height: 8),
                  if (rows.isEmpty)
                    const Text('No expiry dates added yet. Add them when you add or edit a medicine, and this card will warn you before stock expires.', key: Key('home-expiry-empty'))
                  else ...[
                    Row(children: [
                      Expanded(child: _Stat('${expired.length}', 'expired', color: expired.isNotEmpty ? scheme.error : null)),
                      Expanded(child: _Stat('${soon.length}', 'within 90 days', color: soon.isNotEmpty ? AppTheme.warning : null)),
                    ]),
                    for (final r in [...expired, ...soon].take(3)) Padding(padding: const EdgeInsets.only(top: 6), child: Text('${r['name']} · ${(r['days_left'] as int) < 0 ? 'expired ${-(r['days_left'] as int)} day(s) ago' : '${r['days_left']} day(s) left'}', style: text.bodySmall)),
                  ],
                ]),
              ),
            ),
          );
      }
      return null;
    }

    // ---- shortcut tiles
    final managerOnly = {'item', 'service', 'stock', 'expiry', 'buy', 'payment', 'expense', 'reports'};
    final tileDefs = <String, (IconData, String, VoidCallback)>{
      'sale': (Icons.point_of_sale, profile.navLabels['pos'] ?? 'New sale', () => widget.onGo('pos')),
      'invoice': (Icons.request_quote_outlined, 'New invoice', () => widget.onGo('pos')),
      'item': (Icons.add_box_outlined, 'Add ${profile.itemSingular.toLowerCase()}', widget.onAddItem),
      'service': (Icons.content_cut, 'Add service', widget.onAddService),
      'stock': (Icons.inventory_2_outlined, 'Stock check', () => widget.onGo('inventory')),
      'expiry': (Icons.event_busy_outlined, 'Expiry check', () => widget.onGo('expiry')),
      'buy': (Icons.local_shipping_outlined, profile.navLabels['purchases'] ?? 'Buy stock', () => widget.onGo('purchases')),
      'customer': (Icons.person_add_alt, 'New ${profile.customerSingular.toLowerCase()}', () => widget.onGo('customers')),
      'payment': (Icons.payments_outlined, 'Record payment', () => widget.onGo('credit')),
      'expense': (Icons.receipt_long_outlined, 'Log expense', () => widget.onGo('expenses')),
      'reports': (Icons.bar_chart_outlined, 'Reports', () => widget.onGo('reports')),
      'order': (Icons.checklist_rtl_outlined, 'New order', () => widget.onGo('orders')),
    };
    final tiles = [for (final id in profile.tiles) if (tileDefs.containsKey(id) && (w.isManager || !managerOnly.contains(id))) _Tile('tile-$id', tileDefs[id]!.$1, tileDefs[id]!.$2, tileDefs[id]!.$3)];

    // ---- "Get set up"
    final products = w.db.products(limit: 1000);
    final hasProduct = products.any((p) => p['item_type'] == 'product') || (profile.family == Family.tailoring && products.isNotEmpty);
    final hasService = products.any((p) => p['item_type'] == 'service');
    final realProducts = products.where((p) => p['item_type'] == 'product').toList();
    final costsDone = realProducts.isNotEmpty && realProducts.every((p) => (p['cost_price'] as int?) != null && (p['cost_price'] as int) > 0);
    final hasCustomer = w.db.customers().isNotEmpty;
    final sold = (m['transactions'] ?? 0) != 0 || ((_d?['recent_sales'] as List?)?.isNotEmpty ?? false);
    bool filled(String k) => '${_branding?[k] ?? ''}'.trim().isNotEmpty;
    Future<void> openDetails() async {
      await widget.onOpenDetails();
      if (mounted) await _load(); // the checklist ticks itself off once the details are saved
    }

    final stepDefs = <String, (String, bool, VoidCallback)>{
      'product': ('Add your first ${profile.family == Family.beauty ? 'product' : profile.itemSingular.toLowerCase()}', hasProduct, widget.onAddItem),
      'service': ('Add your first service', hasService, widget.onAddService),
      'cost': ('Add cost prices so your profit is real', costsDone, () => widget.onGo('inventory')),
      'expiry': ('Add expiry dates to your medicines', (_expiring ?? const []).isNotEmpty, () => widget.onGo('inventory')),
      'customer': ('Add your first ${profile.customerSingular.toLowerCase()}', hasCustomer, () => widget.onGo('customers')),
      'sale': (profile.family == Family.services ? 'Send your first invoice' : 'Record your first sale', sold, () => widget.onGo('pos')),
      'order': ('Open your first order', ord != null && ((ord['open'] ?? 0) != 0 || _num(ord['received_this_month']) > 0), () => widget.onGo('orders')),
      'pay': ('Add your bank details so ${profile.customerPlural.toLowerCase()} know how to pay', filled('payment_details'), openDetails),
      'logo': ('Add your logo', filled('logo_data'), openDetails),
      'contact': ('Add your phone number and address', filled('phone') && filled('address'), openDetails),
    };
    final steps = <(String, bool, VoidCallback)>[('Tell us your kind of business', true, () {}), for (final id in profile.setupSteps) if (stepDefs.containsKey(id)) stepDefs[id]!];
    final done = steps.where((s) => s.$2).length;
    final dismissed = w.db.meta('setup_dismissed') == '1';

    final cards = [for (final id in profile.homeCards) ?card(id)];

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 100), children: [
        Text(first.isEmpty ? _hello() : '${_hello()}, $first', style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
        Text(w.membership.name, style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
        const SizedBox(height: 16),
        Container(
          decoration: BoxDecoration(gradient: AppTheme.hero, borderRadius: BorderRadius.circular(20)),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(profile.earnedLabel, style: text.labelLarge?.copyWith(color: scheme.onPrimary.withValues(alpha: 0.85))),
              const SizedBox(height: 4),
              Text(_loading ? '…' : (_d == null ? '—' : money(m['revenue_collected'])), key: const Key('home-earned'), style: text.displaySmall?.copyWith(color: scheme.onPrimary, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(_d == null ? (_loading ? 'Loading…' : (_error ?? '')) : '${m['transactions'] ?? 0} ${profile.family == Family.services ? 'invoice(s)' : 'sale(s)'} · today ${money(today['revenue_collected'])}', style: text.bodyMedium?.copyWith(color: scheme.onPrimary.withValues(alpha: 0.85))),
            ]),
          ),
        ),
        if (_d == null && _error != null && !_loading)
          Padding(padding: const EdgeInsets.only(top: 12), child: Text('$_error Your shortcuts below still work.', key: const Key('home-offline'), style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant))),
        for (final c in cards) Padding(padding: const EdgeInsets.only(top: 12), child: c),
        if (needs.isNotEmpty) ...[
          const SizedBox(height: 20),
          Text('Needs you', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Card(
            child: Column(children: [
              for (var i = 0; i < needs.length; i++) ...[
                if (i > 0) const Divider(height: 1),
                ListTile(leading: Icon(needs[i].$1, color: scheme.error), title: Text(needs[i].$2), subtitle: Text(needs[i].$3), trailing: const Icon(Icons.chevron_right), onTap: () => widget.onGo(needs[i].$4)),
              ],
            ]),
          ),
        ],
        const SizedBox(height: 20),
        Text('Quick actions', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        GridView.count(crossAxisCount: 3, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(), mainAxisSpacing: 10, crossAxisSpacing: 10, childAspectRatio: 1.05, children: tiles),
        if (done < steps.length && !dismissed) ...[
          const SizedBox(height: 20),
          Card(
            key: const Key('home-setup'),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text('Get set up', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
                  Text('$done of ${steps.length} done', style: text.labelMedium),
                  TextButton(key: const Key('setup-skip'), onPressed: () => setState(() => w.db.setMeta('setup_dismissed', '1')), child: const Text('Skip for now')),
                ]),
                ClipRRect(borderRadius: BorderRadius.circular(8), child: LinearProgressIndicator(value: done / steps.length, minHeight: 8)),
                const SizedBox(height: 4),
                for (final s in steps)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: Icon(s.$2 ? Icons.check_circle : Icons.radio_button_unchecked, color: s.$2 ? AppTheme.success : scheme.outline),
                    title: Text(s.$1, style: TextStyle(decoration: s.$2 ? TextDecoration.lineThrough : null, color: s.$2 ? scheme.onSurfaceVariant : null)),
                    trailing: s.$2 ? null : const Icon(Icons.chevron_right),
                    onTap: s.$2 ? null : s.$3,
                  ),
              ]),
            ),
          ),
        ],
      ]),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat(this.value, this.label, {this.color});
  final String value;
  final String label;
  final Color? color;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(value, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, color: color)),
        Text(label, style: Theme.of(context).textTheme.labelSmall),
      ]);
}

class _Tile extends StatelessWidget {
  const _Tile(this.k, this.icon, this.label, this.onTap);
  final String k;
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      key: Key(k),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            CircleAvatar(radius: 22, backgroundColor: scheme.primaryContainer, child: Icon(icon, color: scheme.onPrimaryContainer)),
            const SizedBox(height: 8),
            Text(label, textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          ]),
        ),
      ),
    );
  }
}
