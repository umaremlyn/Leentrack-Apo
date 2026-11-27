import 'package:flutter/material.dart';

import '../../core/nav_destinations.dart';

/// The phone's "More" tab: every screen that does not fit on the bottom bar.
class MoreScreen extends StatelessWidget {
  const MoreScreen({super.key, required this.items, required this.onPick});
  final List<NavDestination> items;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final children = <Widget>[];
    String? group;
    for (final d in items) {
      if (d.group != group) {
        group = d.group;
        children.add(Padding(padding: const EdgeInsets.fromLTRB(20, 16, 20, 4), child: Text(group, style: Theme.of(context).textTheme.labelSmall)));
      }
      children.add(ListTile(key: Key('more-${d.id}'), leading: Icon(d.icon), title: Text(d.label), trailing: const Icon(Icons.chevron_right), onTap: () => onPick(d.id)));
    }
    return ListView(children: children);
  }
}
