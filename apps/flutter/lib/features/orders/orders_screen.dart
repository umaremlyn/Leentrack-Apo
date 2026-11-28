import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/money.dart';
import '../../core/theme.dart';
import '../common/online.dart';
import 'order_detail.dart';
import 'order_form.dart';
import 'order_stages.dart';

/// Work in progress at a glance: filter by stage, see who is owed what and what is overdue. Online (the server owns the money).
class OrdersScreen extends ConsumerStatefulWidget {
  const OrdersScreen({super.key});
  @override
  ConsumerState<OrdersScreen> createState() => _OrdersScreenState();
}

class _OrdersScreenState extends ConsumerState<OrdersScreen> {
  String _filter = 'open'; // open | a stage id | done
  List<Map<String, dynamic>> _rows = const [];
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final q = <String, dynamic>{'per_page': 100};
    if (_filter == 'open') {
      q['status'] = 'open';
    } else if (_filter == 'done') {
      q['status'] = 'closed';
    } else {
      q['status'] = 'open';
      q['stage'] = _filter;
    }
    try {
      _rows = ((await ref.read(sessionProvider).work!.client.get('/orders', query: q)).data as List).cast<Map<String, dynamic>>();
      _error = null;
    } catch (e) {
      _error = explain(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _open(Widget page) async {
    await Navigator.of(context).push(MaterialPageRoute<Object?>(builder: (_) => page));
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final w = ref.watch(sessionProvider).work!;
    final sym = currencySymbol(w.membership.currency);
    final scheme = Theme.of(context).colorScheme;
    final chips = <(String, String)>[('open', 'All open'), for (final s in orderStages.take(5)) (s.id, s.label), ('done', 'Done')];
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(key: const Key('add-order'), heroTag: null, onPressed: () => _open(const OrderFormPage()), icon: const Icon(Icons.add), label: const Text('New order')),
      body: Column(children: [
        SizedBox(
          height: 56,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), children: [
            for (final c in chips)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  key: Key('of-chip-${c.$1}'),
                  label: Text(c.$2),
                  selected: _filter == c.$1,
                  onSelected: (_) {
                    setState(() => _filter = c.$1);
                    _load();
                  },
                ),
              ),
          ]),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [Text(_error!, key: const Key('online-error'), textAlign: TextAlign.center), TextButton(onPressed: _load, child: const Text('Retry'))])))
                  : _rows.isEmpty
                      ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_filter == 'open' ? 'No open orders.\nTap “New order” when a customer brings work.' : 'Nothing here.', key: const Key('orders-empty'), textAlign: TextAlign.center)))
                      : RefreshIndicator(
                          onRefresh: _load,
                          child: ListView.builder(
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 100),
                            itemCount: _rows.length,
                            itemBuilder: (_, i) {
                              final o = _rows[i];
                              final bal = Cents.parse('${o['balance']}');
                              final overdue = o['is_overdue'] == true;
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: Card(
                                  key: Key('order-${o['id']}'),
                                  child: ListTile(
                                    contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                                    title: Text('${o['title']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                                    subtitle: Padding(
                                      padding: const EdgeInsets.only(top: 4),
                                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                        Text('${o['order_number']} · ${(o['customer'] as Map)['name']}'),
                                        const SizedBox(height: 4),
                                        Wrap(spacing: 8, runSpacing: 0, crossAxisAlignment: WrapCrossAlignment.center, children: [
                                          Chip(visualDensity: VisualDensity.compact, label: Text(stageLabel('${o['stage']}'))),
                                          if (o['due_date'] != null) Text('${o['due_date']}', style: TextStyle(color: overdue ? scheme.error : null, fontWeight: overdue ? FontWeight.w700 : null)),
                                        ]),
                                      ]),
                                    ),
                                    trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                                      Text(bal > 0 ? '$sym${Cents.pretty(bal)}' : 'Paid', style: TextStyle(fontWeight: FontWeight.w800, color: bal > 0 ? scheme.error : AppTheme.success)),
                                      if (bal > 0) const Text('owed', style: TextStyle(fontSize: 11)),
                                    ]),
                                    onTap: () => _open(OrderDetailPage(orderId: '${o['id']}')),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
        ),
      ]),
    );
  }
}
