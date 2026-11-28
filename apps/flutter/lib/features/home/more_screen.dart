import 'package:flutter/material.dart';

import '../../core/nav_destinations.dart';

/// A section of the phone app (Records, Money, More): a short, friendly list of the screens inside it.
class MoreScreen extends StatelessWidget {
  const MoreScreen({super.key, required this.title, required this.items, required this.onPick, this.extras = const []});
  final String title;
  final List<NavDestination> items;
  final ValueChanged<String> onPick;

  /// Extra rows after the screens (settings, sync, sign out).
  final List<Widget> extras;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 100), children: [
      Text(title, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
      const SizedBox(height: 12),
      Card(
        child: Column(children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const Divider(height: 1, indent: 72),
            ListTile(
              key: Key('more-${items[i].id}'),
              leading: CircleAvatar(backgroundColor: scheme.primaryContainer, child: Icon(items[i].icon, color: scheme.onPrimaryContainer)),
              title: Text(items[i].label, style: const TextStyle(fontWeight: FontWeight.w600)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => onPick(items[i].id),
            ),
          ],
        ]),
      ),
      if (extras.isNotEmpty) ...[const SizedBox(height: 12), Card(child: Column(children: extras))],
    ]);
  }
}
