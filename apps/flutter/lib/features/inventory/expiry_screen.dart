import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../common/online.dart';
import 'product_form.dart';

/// Pharmacy: what has expired or is about to, soonest first. Tap an item to correct its date or batch.
class ExpiryScreen extends ConsumerStatefulWidget {
  const ExpiryScreen({super.key});
  @override
  ConsumerState<ExpiryScreen> createState() => _ExpiryScreenState();
}

class _ExpiryScreenState extends ConsumerState<ExpiryScreen> {
  int _days = 90;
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
    try {
      _rows = ((await ref.read(sessionProvider).work!.client.get('/products/expiring', query: {'days': _days})).data as List).cast<Map<String, dynamic>>();
      _error = null;
    } catch (e) {
      _error = explain(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
        child: Row(children: [
          for (final d in const [30, 90, 180])
            Padding(padding: const EdgeInsets.only(right: 8), child: ChoiceChip(key: Key('exp-$d'), label: Text('Within $d days'), selected: _days == d, onSelected: (_) {
              setState(() => _days = d);
              _load();
            })),
        ]),
      ),
      Expanded(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [Text(_error!, key: const Key('online-error'), textAlign: TextAlign.center), TextButton(onPressed: _load, child: const Text('Retry'))])))
                : _rows.isEmpty
                    ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text('Nothing has expired or expires within $_days days.\nOnly medicines with an expiry date and stock in hand are checked.', key: const Key('expiry-empty'), textAlign: TextAlign.center)))
                    : RefreshIndicator(
                        onRefresh: _load,
                        child: ListView.builder(
                          padding: const EdgeInsets.fromLTRB(12, 4, 12, 100),
                          itemCount: _rows.length,
                          itemBuilder: (_, i) {
                            final r = _rows[i];
                            final left = r['days_left'] as int;
                            final expired = left < 0;
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: Card(
                                key: Key('expiry-${r['id']}'),
                                child: ListTile(
                                  leading: CircleAvatar(backgroundColor: expired ? scheme.errorContainer : scheme.tertiaryContainer, child: Icon(expired ? Icons.warning_amber_rounded : Icons.schedule, color: expired ? scheme.error : scheme.onTertiaryContainer)),
                                  title: Text('${r['name']}', style: const TextStyle(fontWeight: FontWeight.w700)),
                                  subtitle: Text('${r['expiry_date']}${r['batch_no'] != null ? ' · batch ${r['batch_no']}' : ''} · ${r['stock_quantity']} in stock'),
                                  trailing: Text(expired ? 'Expired' : '$left d', style: TextStyle(fontWeight: FontWeight.w800, color: expired ? scheme.error : null)),
                                  onTap: () async {
                                    await Navigator.of(context).push(MaterialPageRoute<bool>(builder: (_) => ProductFormPage(productId: '${r['id']}')));
                                    if (mounted) await _load();
                                  },
                                ),
                              ),
                            );
                          },
                        ),
                      ),
      ),
    ]);
  }
}
