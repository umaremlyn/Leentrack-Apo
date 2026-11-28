import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/business_type.dart';
import '../../app/providers.dart';
import '../../core/money.dart';
import '../../core/theme.dart';
import '../common/online.dart';

/// The first screen: how the business is doing, what needs attention, and the things done most often.
/// Every number comes from the server's dashboard (never recomputed here). Offline, the shortcuts and checklist still work.
class TodayScreen extends ConsumerStatefulWidget {
  const TodayScreen({super.key, required this.onGo, required this.onAddItem});

  /// Open a screen by its navigation id.
  final ValueChanged<String> onGo;
  final VoidCallback onAddItem;

  @override
  ConsumerState<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends ConsumerState<TodayScreen> {
  Map<String, dynamic>? _d;
  Map<String, dynamic>? _orders;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final client = ref.read(sessionProvider).work!.client;
    try {
      final r = await client.get('/dashboard');
      _d = Map<String, dynamic>.from(r.data as Map);
      _error = null;
      if (ref.read(businessProfileProvider).hasOrders) {
        try {
          _orders = Map<String, dynamic>.from((await client.get('/orders/summary')).data as Map);
        } catch (_) {
          // the orders card just stays hidden; the rest of Home is unaffected
        }
      }
    } catch (e) {
      _error = explain(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  String _hello() {
    final h = DateTime.now().hour;
    return h < 12 ? 'Good morning' : (h < 17 ? 'Good afternoon' : 'Good evening');
  }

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
    final first = (w.user.name ?? '').trim().split(' ').first;
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    final ord = _orders;
    final needs = <(IconData, String, String, String)>[
      if (ord != null && (ord['overdue'] ?? 0) != 0) (Icons.event_busy, 'Orders overdue', '${ord['overdue']} order(s) past their due date', 'orders'),
      if (_num(credit['overdue']) > 0) (Icons.schedule, 'Payments overdue', '${money(credit['overdue'])} from ${credit['customers_owing'] ?? 0} customer(s)', 'credit'),
      if (profile.tracksStock && (inv['low_stock'] ?? 0) != 0) (Icons.inventory_2_outlined, 'Running low', '${inv['low_stock']} item(s) to reorder', 'inventory'),
      if (profile.tracksStock && (inv['out_of_stock'] ?? 0) != 0) (Icons.remove_shopping_cart_outlined, 'Out of stock', '${inv['out_of_stock']} item(s)', 'inventory'),
    ];

    final products = w.db.products(limit: 1).isNotEmpty;
    final customers = w.db.customers().isNotEmpty;
    final sold = (m['transactions'] ?? 0) != 0 || ((_d?['recent_sales'] as List?)?.isNotEmpty ?? false);
    final steps = <(String, bool, VoidCallback)>[
      ('Tell us your kind of business', true, () {}),
      if (profile.hasOrders) ('Open your first order', ord != null && ((ord['open'] ?? 0) != 0 || _num(ord['received_this_month']) > 0), () => widget.onGo('orders')),
      ('Add your first ${profile.itemSingular.toLowerCase()}', products, widget.onAddItem),
      ('Add a customer', customers, () => widget.onGo('customers')),
      ('Record your first sale', sold, () => widget.onGo('pos')),
    ];
    final done = steps.where((s) => s.$2).length;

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
              Text('Earned this month', style: text.labelLarge?.copyWith(color: scheme.onPrimary.withValues(alpha: 0.85))),
              const SizedBox(height: 4),
              Text(_loading ? '…' : (_d == null ? '—' : money(m['revenue_collected'])), key: const Key('home-earned'), style: text.displaySmall?.copyWith(color: scheme.onPrimary, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(_d == null ? (_loading ? 'Loading…' : (_error ?? '')) : '${m['transactions'] ?? 0} sale(s) · today ${money(today['revenue_collected'])}', style: text.bodyMedium?.copyWith(color: scheme.onPrimary.withValues(alpha: 0.85))),
            ]),
          ),
        ),
        if (_d != null && _num(credit['outstanding']) > 0) ...[
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              key: const Key('home-owed'),
              leading: CircleAvatar(backgroundColor: scheme.tertiaryContainer, child: Icon(Icons.account_balance_wallet_outlined, color: scheme.onTertiaryContainer)),
              title: const Text('Owed to you', style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text('${credit['customers_owing'] ?? 0} customer(s)'),
              trailing: Text(money(credit['outstanding']), style: text.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
              onTap: () => widget.onGo('credit'),
            ),
          ),
        ],
        if (ord != null) ...[
          const SizedBox(height: 12),
          Card(
            key: const Key('home-orders'),
            child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => widget.onGo('orders'),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text('Orders', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
                    const Icon(Icons.chevron_right),
                  ]),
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
          ),
        ],
        if (_d == null && _error != null && !_loading)
          Padding(padding: const EdgeInsets.only(top: 12), child: Text('$_error Your shortcuts below still work.', key: const Key('home-offline'), style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant))),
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
        GridView.count(
          crossAxisCount: 3,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.05,
          children: [
            if (profile.hasOrders) _Tile('tile-order', Icons.checklist_rtl_outlined, 'New order', () => widget.onGo('orders')),
            _Tile('tile-sale', Icons.point_of_sale, profile.navLabels['pos'] ?? 'New sale', () => widget.onGo('pos')),
            if (w.isManager) _Tile('tile-item', Icons.add_box_outlined, 'Add ${profile.itemSingular.toLowerCase()}', widget.onAddItem),
            _Tile('tile-customer', Icons.person_add_alt, 'New customer', () => widget.onGo('customers')),
            if (w.isManager) _Tile('tile-payment', Icons.payments_outlined, 'Record payment', () => widget.onGo('credit')),
            if (w.isManager) _Tile('tile-expense', Icons.receipt_long_outlined, 'Log expense', () => widget.onGo('expenses')),
            if (w.isManager) _Tile('tile-reports', Icons.bar_chart_outlined, 'Reports', () => widget.onGo('reports')),
          ],
        ),
        if (done < steps.length) ...[
          const SizedBox(height: 20),
          Card(
            key: const Key('home-setup'),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(child: Text('Get set up', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
                  Text('$done of ${steps.length} done', style: text.labelMedium),
                ]),
                const SizedBox(height: 8),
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

  static double _num(Object? v) => double.tryParse('${v ?? 0}') ?? 0;
}

class _Stat extends StatelessWidget {
  const _Stat(this.value, this.label);
  final String value;
  final String label;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(value, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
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
