import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/business_type.dart';
import '../../app/providers.dart';
import '../../core/money.dart';
import '../common/online.dart';

typedef _FormData = ({Map<String, dynamic>? product, List<Map<String, dynamic>> categories});

/// Add or edit one product or service. Online: the server checks the prices, the barcode and the plan limit.
/// Stock is never typed over here after creation: use "Adjust stock", which records who changed it and why.
class ProductFormPage extends ConsumerStatefulWidget {
  const ProductFormPage({super.key, this.productId, this.initialType});
  final String? productId;

  /// 'product' or 'service' when the screen that opened this form already knows (e.g. "Add service"). Defaults to the business's usual.
  final String? initialType;
  @override
  ConsumerState<ProductFormPage> createState() => _ProductFormPageState();
}

class _ProductFormPageState extends ConsumerState<ProductFormPage> {
  final _name = TextEditingController();
  final _price = TextEditingController();
  final _cost = TextEditingController();
  final _sku = TextEditingController();
  final _code = TextEditingController();
  final _desc = TextEditingController();
  final _opening = TextEditingController();
  final _reorder = TextEditingController(text: '5');
  String _type = 'product';
  String? _expiry;
  final _batch = TextEditingController();
  final _duration = TextEditingController();
  String? _rateUnit;
  String? _categoryId;
  bool _seeded = false;
  bool _saving = false;
  late List<Map<String, dynamic>> _categories;

  bool get _editing => widget.productId != null;

  Future<_FormData> _load() async {
    final c = ref.read(sessionProvider).work!.client;
    final cats = (await c.get('/categories')).data as List;
    Map<String, dynamic>? product;
    if (_editing) product = Map<String, dynamic>.from((await c.get('/products/${widget.productId}')).data as Map);
    return (product: product, categories: cats.cast<Map<String, dynamic>>());
  }

  void _seed(_FormData d) {
    if (_seeded) return;
    _seeded = true;
    _categories = [...d.categories];
    final p = d.product;
    if (p == null) {
      _type = widget.initialType ?? ref.read(businessProfileProvider).defaultItemType;
      return;
    }
    _name.text = '${p['name']}';
    _type = '${p['item_type']}';
    _price.text = '${p['selling_price']}';
    _cost.text = p['cost_price'] == null ? '' : '${p['cost_price']}';
    _sku.text = '${p['sku'] ?? ''}';
    _code.text = '${p['barcode'] ?? ''}';
    _desc.text = '${p['description'] ?? ''}';
    _reorder.text = '${p['reorder_level'] ?? 5}';
    _categoryId = p['category_id'] as String?;
    final det = Map<String, dynamic>.from(p['details'] as Map? ?? {});
    _expiry = det['expiry_date'] as String?;
    _batch.text = '${det['batch_no'] ?? ''}';
    _duration.text = det['duration_minutes'] == null ? '' : '${det['duration_minutes']}';
    _rateUnit = det['rate_unit'] as String?;
  }

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(businessProfileProvider);
    return Scaffold(
      appBar: AppBar(title: Text(_editing ? 'Edit ${profile.itemSingular.toLowerCase()}' : 'Add ${profile.itemSingular.toLowerCase()}')),
      body: OnlineData<_FormData>(
        load: _load,
        builder: (context, d, _) {
          _seed(d);
          final isProduct = _type == 'product';
          return ListView(padding: const EdgeInsets.all(16), children: [
            SegmentedButton<String>(
              key: const Key('pf-type'),
              segments: const [ButtonSegment(value: 'product', label: Text('Product'), icon: Icon(Icons.inventory_2_outlined)), ButtonSegment(value: 'service', label: Text('Service'), icon: Icon(Icons.handyman_outlined))],
              selected: {_type},
              onSelectionChanged: (s) => setState(() => _type = s.first),
            ),
            const SizedBox(height: 12),
            TextField(key: const Key('pf-name'), controller: _name, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'Name', border: OutlineInputBorder())),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: TextField(key: const Key('pf-price'), controller: _price, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Selling price', border: OutlineInputBorder()))),
              const SizedBox(width: 12),
              Expanded(child: TextField(key: const Key('pf-cost'), controller: _cost, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Cost price (for profit)', border: OutlineInputBorder()))),
            ]),
            const SizedBox(height: 12),
            DropdownButtonFormField<String?>(
              key: const Key('pf-category'),
              initialValue: _categories.any((c) => c['id'] == _categoryId) ? _categoryId : null,
              decoration: const InputDecoration(labelText: 'Category (optional)', border: OutlineInputBorder()),
              items: [
                const DropdownMenuItem<String?>(value: null, child: Text('No category')),
                for (final c in _categories) DropdownMenuItem<String?>(value: '${c['id']}', child: Text('${c['name']}')),
                const DropdownMenuItem<String?>(value: '__new__', child: Text('+ New category…')),
              ],
              onChanged: (v) async {
                if (v == '__new__') {
                  await _newCategory();
                } else {
                  setState(() => _categoryId = v);
                }
              },
            ),
            if (isProduct) ...[
              const SizedBox(height: 12),
              TextField(key: const Key('pf-code'), controller: _code, decoration: InputDecoration(labelText: '${profile.codeLabel} (optional)', border: const OutlineInputBorder())),
            ],
            const SizedBox(height: 12),
            TextField(controller: _sku, decoration: InputDecoration(labelText: profile.skuLabel, border: const OutlineInputBorder())),
            const SizedBox(height: 12),
            TextField(controller: _desc, maxLines: 2, decoration: InputDecoration(labelText: profile.descriptionHint, border: const OutlineInputBorder())),
            if (isProduct && profile.hasExpiry) ...[
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: OutlinedButton.icon(key: const Key('pf-expiry'), onPressed: _pickExpiry, icon: const Icon(Icons.event_outlined), label: Text(_expiry == null ? 'Expiry date' : 'Expires $_expiry'), style: OutlinedButton.styleFrom(alignment: Alignment.centerLeft))),
                if (_expiry != null) IconButton(key: const Key('pf-expiry-clear'), tooltip: 'Clear', icon: const Icon(Icons.close), onPressed: () => setState(() => _expiry = null)),
              ]),
              const SizedBox(height: 12),
              TextField(key: const Key('pf-batch'), controller: _batch, decoration: const InputDecoration(labelText: 'Batch number (optional)', border: OutlineInputBorder())),
            ],
            if (!isProduct && profile.hasDuration) ...[
              const SizedBox(height: 12),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: TextField(key: const Key('pf-duration'), controller: _duration, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Takes (minutes)', border: OutlineInputBorder()))),
                const SizedBox(width: 12),
                Expanded(
                  child: DropdownButtonFormField<String?>(
                    key: const Key('pf-rate'),
                    initialValue: _rateUnit,
                    decoration: const InputDecoration(labelText: 'Charged', border: OutlineInputBorder()),
                    items: const [DropdownMenuItem<String?>(value: null, child: Text('Not set')), DropdownMenuItem<String?>(value: 'fixed', child: Text('Fixed price')), DropdownMenuItem<String?>(value: 'hour', child: Text('Per hour')), DropdownMenuItem<String?>(value: 'day', child: Text('Per day'))],
                    onChanged: (v) => setState(() => _rateUnit = v),
                  ),
                ),
              ]),
            ],
            if (isProduct && profile.tracksStock || isProduct && _editing) ...[
              const SizedBox(height: 12),
              if (!_editing)
                TextField(key: const Key('pf-opening'), controller: _opening, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: 'Quantity in stock now', helperText: profile.stockNote, helperMaxLines: 3, border: const OutlineInputBorder())),
              if (!_editing) const SizedBox(height: 12),
              TextField(key: const Key('pf-reorder'), controller: _reorder, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Warn me when stock falls to', border: OutlineInputBorder())),
            ],
            const SizedBox(height: 20),
            FilledButton(key: const Key('pf-save'), onPressed: _saving ? null : _save, child: Text(_saving ? 'Saving…' : (_editing ? 'Save changes' : 'Add'))),
            if (_editing && isProduct) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(key: const Key('pf-adjust'), onPressed: _adjust, icon: const Icon(Icons.tune), label: const Text('Adjust stock')),
            ],
            if (_editing) ...[
              const SizedBox(height: 8),
              TextButton.icon(key: const Key('pf-archive'), onPressed: _archive, icon: const Icon(Icons.archive_outlined), label: const Text('Archive (hide from sales)')),
            ],
          ]);
        },
      ),
    );
  }

  Future<void> _pickExpiry() async {
    final now = DateTime.now();
    final d = await showDatePicker(context: context, initialDate: _expiry == null ? now.add(const Duration(days: 365)) : (DateTime.tryParse(_expiry!) ?? now), firstDate: DateTime(now.year - 2), lastDate: DateTime(now.year + 15));
    if (d != null) setState(() => _expiry = '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}');
  }

  Future<void> _newCategory() async {
    final name = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('New category'),
        content: TextField(key: const Key('pf-newcat'), controller: name, autofocus: true, decoration: const InputDecoration(labelText: 'Name')),
        actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), FilledButton(key: const Key('pf-newcat-save'), onPressed: () => Navigator.pop(context, true), child: const Text('Add'))],
      ),
    );
    if (ok != true || name.text.trim().isEmpty || !mounted) return;
    try {
      final r = await ref.read(sessionProvider).work!.client.post('/categories', body: {'name': name.text.trim()});
      final c = Map<String, dynamic>.from(r.data as Map);
      setState(() {
        _categories.add(c);
        _categoryId = '${c['id']}';
      });
    } catch (e) {
      if (mounted) snack(context, explain(e));
    }
  }

  String? _money(String text, String label, {bool required = false}) {
    final t = text.trim();
    if (t.isEmpty) {
      if (required) throw FormatException('Enter the $label.');
      return null;
    }
    try {
      return Cents.format(Cents.parse(t));
    } on FormatException {
      throw FormatException('$label must be a number such as 1500 or 1500.50.');
    }
  }

  Future<void> _save() async {
    final w = ref.read(sessionProvider).work!;
    final isProduct = _type == 'product';
    final Map<String, Object?> body;
    try {
      if (_name.text.trim().isEmpty) throw const FormatException('Enter a name.');
      String? orNull(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();
      body = {
        'name': _name.text.trim(),
        'item_type': _type,
        'selling_price': _money(_price.text, 'Selling price', required: true),
        'cost_price': _money(_cost.text, 'Cost price'),
        'category_id': _categoryId,
        'sku': orNull(_sku),
        'description': orNull(_desc),
        if (isProduct) 'barcode': orNull(_code),
        if (isProduct) 'reorder_level': int.tryParse(_reorder.text.trim()) ?? 5,
        if (isProduct && !_editing && int.tryParse(_opening.text.trim()) != null) 'stock_quantity': int.parse(_opening.text.trim()),
      };
      final profile = ref.read(businessProfileProvider);
      final details = <String, Object?>{};
      if (isProduct && profile.hasExpiry) {
        details['expiry_date'] = _expiry;
        details['batch_no'] = _batch.text.trim().isEmpty ? null : _batch.text.trim();
      }
      if (!isProduct && profile.hasDuration) {
        final mins = _duration.text.trim();
        if (mins.isNotEmpty && ((int.tryParse(mins) ?? 0) < 5 || int.parse(mins) > 1440)) throw const FormatException('How long it takes must be between 5 and 1440 minutes.');
        details['duration_minutes'] = mins.isEmpty ? null : int.parse(mins);
        details['rate_unit'] = _rateUnit;
      }
      // when editing, null clears a value; when adding there is nothing to clear, so only send what was filled in
      if (_editing ? details.isNotEmpty : details.values.any((v) => v != null)) body['details'] = _editing ? details : {...details}..removeWhere((k, v) => v == null);
      if (!_editing) body.removeWhere((k, v) => v == null);
    } on FormatException catch (e) {
      snack(context, e.message);
      return;
    }
    setState(() => _saving = true);
    try {
      if (_editing) {
        await w.client.send('PATCH', '/products/${widget.productId}', body: body);
      } else {
        await w.client.post('/products', body: body);
      }
      await ref.read(syncProvider.notifier).trigger();
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) snack(context, explain(e));
    }
    if (mounted) setState(() => _saving = false);
  }

  static const _reasons = {'count': 'Stock count', 'correction': 'Correction', 'found': 'Found more', 'return': 'Customer return', 'damaged': 'Damaged', 'expired': 'Expired', 'write_off': 'Write-off', 'theft': 'Theft / loss'};

  Future<void> _adjust() async {
    final w = ref.read(sessionProvider).work!;
    final locs = w.db.locations();
    if (locs.isEmpty) {
      snack(context, 'Nothing downloaded yet. Wait for the first sync.');
      return;
    }
    final qty = TextEditingController(text: '${w.db.available(widget.productId!, locs.first['id'] as String)}');
    var reason = 'count';
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, set) => AlertDialog(
          title: const Text('Adjust stock'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(key: const Key('adj-qty'), controller: qty, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: 'Quantity now at ${locs.first['name']}')),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(initialValue: reason, decoration: const InputDecoration(labelText: 'Why'), items: [for (final e in _reasons.entries) DropdownMenuItem(value: e.key, child: Text(e.value))], onChanged: (v) => set(() => reason = v ?? 'count')),
          ]),
          actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), FilledButton(key: const Key('adj-save'), onPressed: () => Navigator.pop(context, true), child: const Text('Save'))],
        ),
      ),
    );
    final n = int.tryParse(qty.text.trim());
    if (ok != true || !mounted) return;
    if (n == null || n < 0) {
      snack(context, 'Enter a whole number, 0 or more.');
      return;
    }
    try {
      await w.client.post('/stock/adjustments', body: {'product_id': widget.productId, 'location_id': locs.first['id'], 'new_quantity': n, 'reason': reason});
      await ref.read(syncProvider.notifier).trigger();
      if (mounted) {
        snack(context, 'Stock updated.');
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) snack(context, explain(e));
    }
  }

  Future<void> _archive() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Archive this item?'),
        content: const Text('It disappears from the till and the stock list. Past sales keep it. An owner can restore it.'),
        actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep')), FilledButton(key: const Key('pf-archive-confirm'), onPressed: () => Navigator.pop(context, true), child: const Text('Archive'))],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ref.read(sessionProvider).work!.client.send('DELETE', '/products/${widget.productId}');
      await ref.read(syncProvider.notifier).trigger();
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) snack(context, explain(e));
    }
  }
}
