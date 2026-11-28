import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/money.dart';
import '../common/online.dart';
import '../common/retry_key.dart';
import 'measurements.dart';

const paymentMethods = {'cash': 'Cash', 'bank_transfer': 'Bank transfer', 'card': 'Card', 'mobile_money': 'Mobile money', 'other': 'Other'};

/// Opens a new order: who it is for, what is being made, the price agreed, an optional deposit and a due date.
/// Retry-safe: if the connection drops while saving, pressing Save again cannot create a second order or take the deposit twice.
class OrderFormPage extends ConsumerStatefulWidget {
  const OrderFormPage({super.key, this.customerId, this.customerName});
  final String? customerId;
  final String? customerName;
  @override
  ConsumerState<OrderFormPage> createState() => _OrderFormPageState();
}

class _OrderFormPageState extends ConsumerState<OrderFormPage> {
  final _title = TextEditingController();
  final _details = TextEditingController();
  final _price = TextEditingController();
  final _deposit = TextEditingController();
  final _retry = RetryKey();
  String? _customerId;
  String? _customerName;
  String _method = 'cash';
  String? _due;
  String? _measurementId;
  List<Map<String, dynamic>> _sets = const [];
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _customerId = widget.customerId;
    _customerName = widget.customerName;
    if (_customerId != null) _loadSets();
  }

  Future<void> _loadSets() async {
    final id = _customerId;
    if (id == null) return;
    try {
      final r = await ref.read(sessionProvider).work!.client.get('/measurements', query: {'customer_id': id});
      if (mounted && id == _customerId) setState(() => _sets = (r.data as List).cast<Map<String, dynamic>>());
    } catch (_) {
      // measurements are optional here; the order can still be opened
    }
  }

  String _ymd(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final today = DateTime.now();
    Widget dueChip(String key, String label, String? value) => ChoiceChip(key: Key('due-$key'), label: Text(label), selected: _due == value, onSelected: (_) => setState(() => _due = value));
    return Scaffold(
      appBar: AppBar(title: const Text('New order')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
        Card(
          child: ListTile(
            key: const Key('of-customer'),
            leading: CircleAvatar(backgroundColor: scheme.primaryContainer, child: Icon(Icons.person_outline, color: scheme.onPrimaryContainer)),
            title: Text(_customerName ?? 'Choose a customer'),
            subtitle: _customerName == null ? const Text('Who is this order for?') : null,
            trailing: const Icon(Icons.chevron_right),
            onTap: _pickCustomer,
          ),
        ),
        const SizedBox(height: 12),
        TextField(key: const Key('of-title'), controller: _title, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'What is being made?', hintText: 'e.g. Agbada, 2 pieces')),
        const SizedBox(height: 12),
        TextField(key: const Key('of-details'), controller: _details, maxLines: 2, textCapitalization: TextCapitalization.sentences, decoration: const InputDecoration(labelText: 'Details (fabric, colour, style…)')),
        const SizedBox(height: 12),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: TextField(key: const Key('of-price'), controller: _price, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Price agreed'))),
          const SizedBox(width: 12),
          Expanded(child: TextField(key: const Key('of-deposit'), controller: _deposit, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Deposit paid now'))),
        ]),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          key: const Key('of-method'),
          initialValue: _method,
          decoration: const InputDecoration(labelText: 'Deposit paid by'),
          items: [for (final e in paymentMethods.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
          onChanged: (v) => setState(() => _method = v ?? 'cash'),
        ),
        const SizedBox(height: 16),
        Text('Due', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 4, children: [
          dueChip('none', 'No date', null),
          dueChip('tomorrow', 'Tomorrow', _ymd(today.add(const Duration(days: 1)))),
          dueChip('3', 'In 3 days', _ymd(today.add(const Duration(days: 3)))),
          dueChip('week', 'In a week', _ymd(today.add(const Duration(days: 7)))),
          ActionChip(key: const Key('due-pick'), avatar: const Icon(Icons.calendar_month, size: 18), label: Text(_due == null || ['none'].contains(_due) ? 'Pick a date' : _due!), onPressed: _pickDate),
        ]),
        if (_customerId != null) ...[
          const SizedBox(height: 16),
          DropdownButtonFormField<String?>(
            key: const Key('of-measurement'),
            initialValue: _sets.any((m) => m['id'] == _measurementId) ? _measurementId : null,
            decoration: const InputDecoration(labelText: 'Measurements'),
            items: [
              const DropdownMenuItem<String?>(value: null, child: Text('None yet')),
              for (final m in _sets) DropdownMenuItem<String?>(value: '${m['id']}', child: Text('${m['label']} · ${'${m['created_at']}'.split('T').first}')),
              const DropdownMenuItem<String?>(value: '__new__', child: Text('+ Take new measurements…')),
            ],
            onChanged: (v) async {
              if (v == '__new__') {
                final made = await Navigator.of(context).push(MaterialPageRoute<Map<String, dynamic>>(builder: (_) => MeasurementFormPage(customerId: _customerId!)));
                if (made != null) {
                  await _loadSets();
                  setState(() => _measurementId = '${made['id']}');
                }
              } else {
                setState(() => _measurementId = v);
              }
            },
          ),
        ],
        const SizedBox(height: 24),
        FilledButton(key: const Key('of-save'), onPressed: _saving ? null : _save, child: Text(_saving ? 'Saving…' : 'Open order')),
      ]),
    );
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final d = await showDatePicker(context: context, initialDate: now.add(const Duration(days: 3)), firstDate: now, lastDate: now.add(const Duration(days: 730)));
    if (d != null) setState(() => _due = _ymd(d));
  }

  Future<void> _pickCustomer() async {
    final w = ref.read(sessionProvider).work!;
    final picked = await showModalBottomSheet<Map<String, Object?>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) {
        var q = '';
        return StatefulBuilder(
          builder: (sheet, set) {
            final rows = w.db.customers(search: q);
            return SizedBox(
              height: MediaQuery.sizeOf(sheet).height * 0.7,
              child: Column(children: [
                Padding(padding: const EdgeInsets.all(12), child: TextField(key: const Key('cp-search'), autofocus: true, decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search name or phone'), onChanged: (v) => set(() => q = v))),
                Expanded(
                  child: rows.isEmpty
                      ? const Center(child: Text('No customers match. Add them under Customers first.'))
                      : ListView(children: [for (final c in rows) ListTile(key: Key('cp-${c['id']}'), leading: const CircleAvatar(child: Icon(Icons.person_outline)), title: Text(c['name'] as String), subtitle: Text('${c['phone'] ?? ''}'), onTap: () => Navigator.pop(sheet, c))]),
                ),
              ]),
            );
          },
        );
      },
    );
    if (picked == null) return;
    setState(() {
      _customerId = picked['id'] as String;
      _customerName = picked['name'] as String;
      _measurementId = null;
      _sets = const [];
    });
    await _loadSets();
  }

  Future<void> _save() async {
    final Map<String, Object?> body;
    try {
      if (_customerId == null) throw const FormatException('Choose a customer.');
      if (_title.text.trim().isEmpty) throw const FormatException('Say what is being made.');
      final price = _money(_price.text, 'Price agreed', required: true)!;
      final dep = _money(_deposit.text, 'Deposit');
      if (dep != null && Cents.parse(dep) > Cents.parse(price)) throw const FormatException('The deposit cannot be more than the price.');
      body = {
        'customer_id': _customerId,
        'title': _title.text.trim(),
        if (_details.text.trim().isNotEmpty) 'details': _details.text.trim(),
        'total_amount': price,
        if (_due != null) 'due_date': _due,
        if (_measurementId != null) 'measurement_id': _measurementId,
        if (dep != null && Cents.parse(dep) > 0) ...{'deposit_amount': dep, 'deposit_method': _method},
      };
    } on FormatException catch (e) {
      snack(context, e.message);
      return;
    }
    setState(() => _saving = true);
    try {
      final r = await ref.read(sessionProvider).work!.client.post('/orders', body: {...body, 'client_operation_id': _retry.idFor(jsonEncode(body))});
      _retry.done();
      if (mounted) Navigator.of(context).pop(Map<String, dynamic>.from(r.data as Map));
    } catch (e) {
      if (mounted) snack(context, explain(e));
    }
    if (mounted) setState(() => _saving = false);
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
      throw FormatException('$label must be a number such as 15000 or 15000.50.');
    }
  }
}
