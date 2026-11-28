import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../common/online.dart';
import 'order_stages.dart';

/// A customer's saved measurements (newest first). Take a new set with the button; an order can point at one of them.
class MeasurementsPage extends ConsumerWidget {
  const MeasurementsPage({super.key, required this.customerId, required this.customerName});
  final String customerId;
  final String customerName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final client = ref.watch(sessionProvider).work!.client;
    return Scaffold(
      appBar: AppBar(title: Text("$customerName's measurements")),
      body: OnlineData<List<Map<String, dynamic>>>(
        load: () async => ((await client.get('/measurements', query: {'customer_id': customerId})).data as List).cast<Map<String, dynamic>>(),
        builder: (context, rows, reload) => Scaffold(
          floatingActionButton: FloatingActionButton.extended(
            key: const Key('add-measurement'),
            heroTag: null,
            icon: const Icon(Icons.straighten),
            label: const Text('Take measurements'),
            onPressed: () async {
              final made = await Navigator.of(context).push(MaterialPageRoute<Map<String, dynamic>>(builder: (_) => MeasurementFormPage(customerId: customerId)));
              if (made != null) await reload();
            },
          ),
          body: rows.isEmpty
              ? const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('No measurements yet.\nTap “Take measurements” to add the first set.', key: Key('measurements-empty'), textAlign: TextAlign.center)))
              : ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 100), children: [for (final m in rows) _SetCard(m, onDelete: () => _delete(context, client, m, reload))]),
        ),
      ),
    );
  }

  Future<void> _delete(BuildContext context, dynamic client, Map<String, dynamic> m, Future<void> Function() reload) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('Remove “${m['label']}”?'),
        content: const Text('Orders that already use it keep showing it.'),
        actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep')), FilledButton(key: const Key('measurement-delete-confirm'), onPressed: () => Navigator.pop(context, true), child: const Text('Remove'))],
      ),
    );
    if (ok != true || !context.mounted) return;
    try {
      await client.send('DELETE', '/measurements/${m['id']}');
      await reload();
    } catch (e) {
      if (context.mounted) snack(context, explain(e));
    }
  }
}

class _SetCard extends StatelessWidget {
  const _SetCard(this.m, {required this.onDelete});
  final Map<String, dynamic> m;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final fields = Map<String, dynamic>.from(m['fields'] as Map? ?? {});
    final unit = m['unit'] == 'cm' ? 'cm' : 'in';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        key: Key('measurement-${m['id']}'),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text('${m['label']}', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700))),
              Text('${m['created_at']}'.split('T').first, style: Theme.of(context).textTheme.labelMedium),
              IconButton(tooltip: 'Remove', icon: const Icon(Icons.delete_outline), onPressed: onDelete),
            ]),
            const SizedBox(height: 4),
            Wrap(spacing: 8, runSpacing: 8, children: [for (final e in fields.entries) Chip(label: Text('${e.key}  ${_trim('${e.value}')} $unit'))]),
            if ((m['notes'] ?? '').toString().isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text('${m['notes']}', style: Theme.of(context).textTheme.bodySmall)),
          ]),
        ),
      ),
    );
  }

  static String _trim(String v) => v.endsWith('.00') ? v.substring(0, v.length - 3) : v;
}

/// Take a set of measurements: pick the garment type, fill the boxes you need, add your own if something is missing.
class MeasurementFormPage extends ConsumerStatefulWidget {
  const MeasurementFormPage({super.key, required this.customerId});
  final String customerId;
  @override
  ConsumerState<MeasurementFormPage> createState() => _MeasurementFormPageState();
}

class _MeasurementFormPageState extends ConsumerState<MeasurementFormPage> {
  String _template = measurementTemplates.keys.first;
  String _unit = 'in';
  final Map<String, TextEditingController> _boxes = {};
  final List<(TextEditingController, TextEditingController)> _custom = [];
  final _notes = TextEditingController();
  bool _saving = false;

  TextEditingController _box(String k) => _boxes.putIfAbsent(k, () => TextEditingController());

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Take measurements')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
        Wrap(spacing: 8, children: [
          for (final t in measurementTemplates.keys) ChoiceChip(key: Key('tpl-$t'), label: Text(t), selected: _template == t, onSelected: (_) => setState(() => _template = t)),
        ]),
        const SizedBox(height: 12),
        SegmentedButton<String>(
          key: const Key('mf-unit'),
          segments: const [ButtonSegment(value: 'in', label: Text('Inches')), ButtonSegment(value: 'cm', label: Text('Centimetres'))],
          selected: {_unit},
          onSelectionChanged: (s) => setState(() => _unit = s.first),
        ),
        const SizedBox(height: 16),
        for (final f in measurementTemplates[_template]!)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: TextField(key: Key('mf-$f'), controller: _box('$_template|$f'), keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: f, suffixText: _unit)),
          ),
        for (var i = 0; i < _custom.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(children: [
              Expanded(flex: 3, child: TextField(key: Key('mf-custom-name-$i'), controller: _custom[i].$1, decoration: const InputDecoration(labelText: 'Measurement name'))),
              const SizedBox(width: 8),
              Expanded(flex: 2, child: TextField(key: Key('mf-custom-value-$i'), controller: _custom[i].$2, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: InputDecoration(labelText: 'Value', suffixText: _unit))),
            ]),
          ),
        TextButton.icon(key: const Key('mf-add-custom'), onPressed: () => setState(() => _custom.add((TextEditingController(), TextEditingController()))), icon: const Icon(Icons.add), label: const Text('Add another measurement')),
        const SizedBox(height: 8),
        TextField(key: const Key('mf-notes'), controller: _notes, maxLines: 2, decoration: const InputDecoration(labelText: 'Notes (e.g. prefers loose fit)')),
        const SizedBox(height: 20),
        FilledButton(key: const Key('mf-save'), onPressed: _saving ? null : _save, child: Text(_saving ? 'Saving…' : 'Save measurements')),
      ]),
    );
  }

  Future<void> _save() async {
    final fields = <String, String>{};
    for (final f in measurementTemplates[_template]!) {
      final v = _box('$_template|$f').text.trim();
      if (v.isNotEmpty) fields[f] = v;
    }
    for (final c in _custom) {
      final n = c.$1.text.trim();
      final v = c.$2.text.trim();
      if (n.isNotEmpty && v.isNotEmpty) fields[n] = v;
    }
    if (fields.isEmpty) {
      snack(context, 'Fill in at least one measurement.');
      return;
    }
    setState(() => _saving = true);
    try {
      final r = await ref.read(sessionProvider).work!.client.post('/measurements', body: {
        'customer_id': widget.customerId,
        'label': _template,
        'unit': _unit,
        'fields': fields,
        if (_notes.text.trim().isNotEmpty) 'notes': _notes.text.trim(),
      });
      if (mounted) Navigator.of(context).pop(Map<String, dynamic>.from(r.data as Map));
    } catch (e) {
      if (mounted) snack(context, explain(e));
    }
    if (mounted) setState(() => _saving = false);
  }
}
