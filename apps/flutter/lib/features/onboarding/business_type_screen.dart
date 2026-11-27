import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/business_type.dart';
import '../../core/business_profile.dart';
import '../common/online.dart';

/// "What kind of business do you run?" Shown once to a new owner, and from Settings to change it later.
/// The choice only tailors menus and wording; nothing about money or stock changes.
class BusinessTypeScreen extends ConsumerStatefulWidget {
  const BusinessTypeScreen({super.key, this.firstRun = false});
  final bool firstRun;
  @override
  ConsumerState<BusinessTypeScreen> createState() => _BusinessTypeScreenState();
}

class _BusinessTypeScreenState extends ConsumerState<BusinessTypeScreen> {
  String? _picked;
  bool _saving = false;

  @override
  Widget build(BuildContext context) {
    final current = ref.watch(businessTypeProvider);
    final picked = _picked ?? (BusinessProfile.all.any((p) => p.key == current) ? current : null);
    return Scaffold(
      appBar: widget.firstRun ? null : AppBar(title: const Text('Business type')),
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(widget.firstRun ? 'What kind of business do you run?' : 'Change business type', style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: 6),
                const Text('We show only what your kind of business needs, in words that fit it. You can change this any time in Settings.'),
              ]),
            ),
          ),
          Expanded(
            child: ListView(children: [
              for (final p in BusinessProfile.all)
                ListTile(
                  key: Key('type-${p.key}'),
                  title: Text(p.label),
                  subtitle: Text(p.blurb),
                  trailing: Icon(picked == p.key ? Icons.radio_button_checked : Icons.radio_button_unchecked, color: picked == p.key ? Theme.of(context).colorScheme.primary : null),
                  onTap: () => setState(() => _picked = p.key),
                ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const Key('type-save'),
                onPressed: picked == null || _saving ? null : () => _save(picked),
                child: Text(_saving ? 'Saving…' : 'Continue'),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Future<void> _save(String key) async {
    setState(() => _saving = true);
    try {
      await ref.read(businessTypeProvider.notifier).save(key);
      if (mounted && !widget.firstRun) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) snack(context, explain(e));
    }
    if (mounted) setState(() => _saving = false);
  }
}
