import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/business_type.dart';
import '../../app/providers.dart';
import '../../core/business_profile.dart';
import '../../core/money.dart';
import 'product_form.dart';

/// Products and services from the local copy (quantities already include sales queued on this device).
/// Adding and editing go to the server (it validates prices, barcodes and plan limits), then the list refreshes.
class InventoryScreen extends ConsumerStatefulWidget {
  const InventoryScreen({super.key});
  @override
  ConsumerState<InventoryScreen> createState() => _InventoryScreenState();
}

class _InventoryScreenState extends ConsumerState<InventoryScreen> {
  String _q = '';
  String? _kind; // beauty / services: show services or products (null = the business's usual)

  Future<void> _open(String? id, {String? type}) async {
    await Navigator.of(context).push(MaterialPageRoute<bool>(builder: (_) => ProductFormPage(productId: id, initialType: type)));
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final w = ref.watch(sessionProvider).work!;
    final profile = ref.watch(businessProfileProvider);
    ref.watch(syncProvider);
    final locs = w.db.locations();
    final loc = locs.isEmpty ? null : locs.first['id'] as String;
    final kind = _kind ?? profile.defaultItemType;
    final rows = w.db.products(search: _q, limit: 1000).where((p) => !profile.hasDuration || profile.family == Family.services || p['item_type'] == kind).toList();
    final plural = profile.itemPlural.toLowerCase();
    return Scaffold(
      floatingActionButton: w.isManager ? FloatingActionButton.extended(key: const Key('add-product'), onPressed: () => _open(null, type: profile.hasDuration && profile.family != Family.services ? kind : null), icon: const Icon(Icons.add), label: Text(profile.hasDuration && profile.family != Family.services ? (kind == 'service' ? 'Add service' : 'Add product') : 'Add ${profile.itemSingular.toLowerCase()}')) : null,
      body: Column(children: [
        Padding(padding: const EdgeInsets.all(8), child: TextField(decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: 'Search $plural', border: const OutlineInputBorder()), onChanged: (v) => setState(() => _q = v))),
        if (profile.hasDuration && profile.family != Family.services)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: SegmentedButton<String>(
              key: const Key('inv-kind'),
              segments: const [ButtonSegment(value: 'service', label: Text('Services'), icon: Icon(Icons.content_cut)), ButtonSegment(value: 'product', label: Text('Products'), icon: Icon(Icons.inventory_2_outlined))],
              selected: {kind},
              onSelectionChanged: (s) => setState(() => _kind = s.first),
            ),
          ),
        if (locs.length > 1) Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Text('Showing ${locs.first['name']}')),
        Expanded(
          child: loc == null
              ? const Center(child: Text('Nothing downloaded yet'))
              : rows.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(_q.isEmpty ? 'No $plural yet.${w.isManager ? ' Tap “Add ${profile.itemSingular.toLowerCase()}” to create the first one.' : ''}' : 'Nothing matches “$_q”.', key: const Key('inventory-empty'), textAlign: TextAlign.center),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.only(bottom: 88),
                      itemCount: rows.length,
                      itemBuilder: (_, i) {
                        final p = rows[i];
                        final service = p['item_type'] == 'service';
                        final q = service ? 0 : w.db.available(p['id'] as String, loc);
                        final low = !service && q <= (p['reorder_level'] as int);
                        final price = p['cost_price'] == null ? Cents.pretty(p['selling_price'] as int) : '${Cents.pretty(p['selling_price'] as int)} · cost ${Cents.pretty(p['cost_price'] as int)}';
                        return ListTile(
                          key: Key('stock-${p['id']}'),
                          title: Text(p['name'] as String),
                          subtitle: Text(service ? '$price · service' : price),
                          trailing: service || !profile.tracksStock && q == 0 ? null : Text('$q', style: TextStyle(fontWeight: FontWeight.bold, color: low ? Theme.of(context).colorScheme.error : null)),
                          onTap: w.isManager ? () => _open(p['id'] as String) : null,
                        );
                      },
                    ),
        ),
      ]),
    );
  }
}
