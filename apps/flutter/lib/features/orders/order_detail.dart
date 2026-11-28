import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';

import '../../app/providers.dart';
import '../../core/money.dart';
import '../../core/theme.dart';
import '../common/online.dart';
import '../common/retry_key.dart';
import 'order_form.dart' show paymentMethods;
import 'order_stages.dart';

/// Hands plain text (an order summary) to the phone's share sheet. Replaced in tests.
final textSharerProvider = Provider<Future<void> Function(String text)>((ref) => (text) async {
      await SharePlus.instance.share(ShareParams(text: text));
    });

/// One order: where it is, the money (price, paid, balance), payments, measurements and history.
class OrderDetailPage extends ConsumerStatefulWidget {
  const OrderDetailPage({super.key, required this.orderId});
  final String orderId;
  @override
  ConsumerState<OrderDetailPage> createState() => _OrderDetailPageState();
}

class _OrderDetailPageState extends ConsumerState<OrderDetailPage> {
  Map<String, dynamic>? _o;
  String? _error;
  bool _busy = false;
  final _payKey = RetryKey();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await ref.read(sessionProvider).work!.client.get('/orders/${widget.orderId}');
      _o = Map<String, dynamic>.from(r.data as Map);
      _error = null;
    } catch (e) {
      _error = explain(e);
    }
    if (mounted) setState(() {});
  }

  String _m(Object? v) => '${currencySymbol(ref.read(sessionProvider).work!.membership.currency)}${Cents.pretty(Cents.parse('${v ?? '0'}'))}';

  /// Runs one change on the server and shows its plain-language refusal if it says no.
  Future<void> _do(Future<dynamic> Function() call) async {
    setState(() => _busy = true);
    try {
      final r = await call();
      _o = Map<String, dynamic>.from(r.data as Map);
    } catch (e) {
      if (mounted) snack(context, explain(e));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final w = ref.watch(sessionProvider).work!;
    final o = _o;
    return Scaffold(
      appBar: AppBar(title: Text(o == null ? 'Order' : '${o['order_number']}'), actions: [if (o != null) IconButton(key: const Key('od-share'), tooltip: 'Share', icon: const Icon(Icons.share_outlined), onPressed: _share)]),
      body: o == null
          ? Center(child: _error == null ? const CircularProgressIndicator() : Padding(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [Text(_error!, textAlign: TextAlign.center), TextButton(onPressed: _load, child: const Text('Retry'))])))
          : _body(context, o, w.isManager),
    );
  }

  Widget _body(BuildContext context, Map<String, dynamic> o, bool manager) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final closed = o['closed'] == true;
    final stage = '${o['stage']}';
    final balance = Cents.parse('${o['balance']}');
    final customer = Map<String, dynamic>.from(o['customer'] as Map);
    final payments = (o['payments'] as List).cast<Map<String, dynamic>>();
    final events = (o['events'] as List).cast<Map<String, dynamic>>();
    final meas = o['measurement'] == null ? null : Map<String, dynamic>.from(o['measurement'] as Map);
    return ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 40), children: [
      Text('${o['title']}', style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
      const SizedBox(height: 2),
      Text([customer['name'], if (customer['phone'] != null) customer['phone']].join(' · '), style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant)),
      if ((o['details'] ?? '').toString().isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text('${o['details']}')),
      if (o['due_date'] != null)
        Padding(padding: const EdgeInsets.only(top: 6), child: Row(children: [Icon(Icons.event, size: 18, color: o['is_overdue'] == true ? scheme.error : scheme.onSurfaceVariant), const SizedBox(width: 6), Text('Due ${o['due_date']}${o['is_overdue'] == true ? ' · overdue' : ''}', style: TextStyle(color: o['is_overdue'] == true ? scheme.error : null, fontWeight: FontWeight.w600))])),
      const SizedBox(height: 16),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: _Money('Price', _m(o['total_amount']))),
              Expanded(child: _Money('Paid', _m(o['paid']))),
              Expanded(child: _Money(balance > 0 ? 'Still owed' : 'Paid in full', _m(o['balance']), key: const Key('od-balance'), strong: balance > 0)),
            ]),
            if (!closed && balance > 0) ...[
              const SizedBox(height: 12),
              SizedBox(width: double.infinity, child: FilledButton.icon(key: const Key('od-pay'), onPressed: _busy ? null : _payDialog, icon: const Icon(Icons.payments_outlined), label: const Text('Record a payment'))),
            ],
          ]),
        ),
      ),
      const SizedBox(height: 16),
      Text(closed ? (stage == 'cancelled' ? 'Cancelled' : 'Collected') : 'Where is it?', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
      if (stage == 'cancelled' && o['cancel_reason'] != null) Text('${o['cancel_reason']}', style: text.bodySmall),
      const SizedBox(height: 8),
      if (!closed)
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final s in orderStages)
            ChoiceChip(
              key: Key('stage-${s.id}'),
              avatar: Icon(s.icon, size: 18),
              label: Text(s.label),
              selected: stage == s.id,
              onSelected: _busy || stage == s.id ? null : (_) => _do(() => ref.read(sessionProvider).work!.client.post('/orders/${widget.orderId}/stage', body: {'stage': s.id})),
            ),
        ]),
      if (meas != null) ...[
        const SizedBox(height: 20),
        Text('Measurements · ${meas['label']}', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [for (final e in Map<String, dynamic>.from(meas['fields'] as Map).entries) Chip(label: Text('${e.key}  ${_t('${e.value}')} ${meas['unit']}'))]),
      ],
      if (payments.isNotEmpty) ...[
        const SizedBox(height: 20),
        Text('Payments', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
        Card(child: Column(children: [for (final p in payments) ListTile(dense: true, leading: const Icon(Icons.payments_outlined), title: Text(_m(p['amount'])), subtitle: Text('${paymentMethods['${p['method']}'] ?? p['method']} · ${'${p['created_at']}'.split('T').first}${p['note'] != null ? ' · ${p['note']}' : ''}'))])),
      ],
      const SizedBox(height: 20),
      Text('History', style: text.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
      const SizedBox(height: 4),
      for (final e in events) ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: const Icon(Icons.circle, size: 10), title: Text(stageLabel('${e['stage']}')), subtitle: Text('${'${e['at']}'.replaceFirst('T', ' ').split('.').first}${e['note'] != null ? ' · ${e['note']}' : ''}')),
      if (!closed && manager && payments.isEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: TextButton.icon(key: const Key('od-cancel'), onPressed: _cancel, icon: const Icon(Icons.cancel_outlined), label: const Text('Cancel this order'))),
    ]);
  }

  static String _t(String v) => v.endsWith('.00') ? v.substring(0, v.length - 3) : v;

  Future<void> _payDialog() async {
    final amount = TextEditingController();
    var method = 'cash';
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, set) => AlertDialog(
          title: const Text('Record a payment'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('Owed: ${_m(_o!['balance'])}', style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: 8),
            TextField(key: const Key('pay-amount'), controller: amount, autofocus: true, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Amount received')),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(initialValue: method, decoration: const InputDecoration(labelText: 'Paid by'), items: [for (final e in paymentMethods.entries) DropdownMenuItem(value: e.key, child: Text(e.value))], onChanged: (v) => set(() => method = v ?? 'cash')),
          ]),
          actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')), FilledButton(key: const Key('pay-save'), onPressed: () => Navigator.pop(context, true), child: const Text('Save payment'))],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final String amt;
    try {
      amt = Cents.format(Cents.parse(amount.text));
      if (Cents.parse(amt) <= 0) throw const FormatException('zero');
    } on FormatException {
      snack(context, 'Enter the amount as a number such as 5000 or 5000.50.');
      return;
    }
    // same amount + method + order → same operation id, so a retry after a dropped connection is never paid twice
    final op = _payKey.idFor(jsonEncode({'o': widget.orderId, 'a': amt, 'm': method}));
    await _do(() async {
      final r = await ref.read(sessionProvider).work!.client.post('/orders/${widget.orderId}/payments', body: {'amount': amt, 'method': method, 'client_operation_id': op});
      _payKey.done();
      return r;
    });
  }

  Future<void> _cancel() async {
    final reason = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Cancel this order?'),
        content: TextField(key: const Key('cancel-reason'), controller: reason, autofocus: true, decoration: const InputDecoration(labelText: 'Why?')),
        actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Keep it')), FilledButton(key: const Key('cancel-confirm'), onPressed: () => Navigator.pop(context, true), child: const Text('Cancel order'))],
      ),
    );
    if (ok != true || !mounted) return;
    if (reason.text.trim().isEmpty) {
      snack(context, 'Give a reason so it is on record.');
      return;
    }
    await _do(() => ref.read(sessionProvider).work!.client.post('/orders/${widget.orderId}/cancel', body: {'reason': reason.text.trim()}));
  }

  Future<void> _share() async {
    final o = _o!;
    final biz = ref.read(sessionProvider).work!.membership.name;
    final lines = [
      '$biz — order ${o['order_number']}',
      '${o['title']}',
      'Price ${_m(o['total_amount'])}, paid ${_m(o['paid'])}, ${Cents.parse('${o['balance']}') > 0 ? 'still owed ${_m(o['balance'])}' : 'paid in full'}.',
      'Status: ${stageLabel('${o['stage']}')}${o['due_date'] != null ? ', due ${o['due_date']}' : ''}.',
    ];
    await ref.read(textSharerProvider)(lines.join('\n'));
  }
}

class _Money extends StatelessWidget {
  const _Money(this.label, this.value, {super.key, this.strong = false});
  final String label;
  final String value;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: t.labelMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      const SizedBox(height: 2),
      Text(value, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w800, color: strong ? Theme.of(context).colorScheme.error : null)),
    ]);
  }
}
