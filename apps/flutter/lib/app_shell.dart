import 'package:flutter/material.dart';

import 'core/breakpoints.dart';
import 'core/business_profile.dart';
import 'core/nav_destinations.dart';

class QuickAction {
  const QuickAction(this.key, this.label, this.icon, this.onTap);
  final String key;
  final String label;
  final IconData icon;
  final VoidCallback onTap;
}

/// Adaptive scaffold: bottom navigation (mobile), rail (tablet), grouped sidebar (desktop).
class AppShell extends StatelessWidget {
  const AppShell({super.key, required this.role, required this.selectedId, required this.onSelect, required this.body, this.profile, this.quickActions = const []});

  final String role;

  /// What the big + in the middle offers on a phone.
  final List<QuickAction> quickActions;
  final BusinessProfile? profile;
  final String selectedId;
  final ValueChanged<String> onSelect;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final items = destinationsFor(role, profile: profile);
    final ff = Breakpoints.ofContext(context);
    switch (ff) {
      case FormFactor.mobile:
        if (!usesHubs(role, profile: profile)) {
          // a few screens (a cashier): a plain bar, nothing hidden
          final idx = items.indexWhere((d) => d.id == selectedId);
          return Scaffold(
            body: SafeArea(child: body),
            bottomNavigationBar: NavigationBar(
              selectedIndex: idx < 0 ? 0 : idx,
              onDestinationSelected: (i) => onSelect(items[i].id),
              destinations: [for (final d in items) NavigationDestination(key: Key('nav-${d.id}'), icon: Icon(d.icon), label: d.label)],
            ),
          );
        }
        // Home | Records | + | Money | More, with the + in the middle for the things done most often
        final hubs = hubsFor(role, profile: profile);
        final current = selectedId == 'home' ? 'home' : hubIdOf(selectedId, role, profile: profile);
        final ids = ['home', ...hubs.map((h) => h.$1.id)];
        final cur = ids.indexOf(current ?? 'home');
        Widget slot(String id, IconData icon, String label) => Expanded(
              child: InkWell(
                key: Key('tab-$id'),
                onTap: () => onSelect(id),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(icon, color: current == id ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.onSurfaceVariant),
                    const SizedBox(height: 2),
                    Text(label, style: TextStyle(fontSize: 12, fontWeight: current == id ? FontWeight.w700 : FontWeight.w500, color: current == id ? Theme.of(context).colorScheme.primary : Theme.of(context).colorScheme.onSurfaceVariant)),
                  ]),
                ),
              ),
            );
        assert(cur >= 0);
        final records = hubs.firstWhere((h) => h.$1.id == 'records', orElse: () => hubs.first).$1;
        final money = hubs.where((h) => h.$1.id == 'money').map((h) => h.$1).firstOrNull;
        final more = hubs.firstWhere((h) => h.$1.id == 'more').$1;
        return Scaffold(
          body: SafeArea(child: body),
          floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
          floatingActionButton: quickActions.isEmpty
              ? null
              : FloatingActionButton(
                  key: const Key('quick-add'),
                  heroTag: null,
                  tooltip: 'Quick add',
                  shape: const CircleBorder(),
                  onPressed: () => _quickSheet(context),
                  child: const Icon(Icons.add, size: 30),
                ),
          bottomNavigationBar: BottomAppBar(
            padding: EdgeInsets.zero,
            height: 74,
            shape: const CircularNotchedRectangle(),
            notchMargin: 8,
            child: Row(children: [
              slot('home', Icons.home_outlined, 'Home'),
              slot(records.id, records.icon, records.label),
              const SizedBox(width: 72),
              if (money != null) slot(money.id, money.icon, money.label) else const Spacer(),
              slot(more.id, more.icon, more.label),
            ]),
          ),
        );
      case FormFactor.tablet:
        final idx = items.indexWhere((d) => d.id == selectedId);
        return Scaffold(
          body: Row(children: [
            NavigationRail(
              selectedIndex: idx < 0 ? 0 : idx,
              labelType: NavigationRailLabelType.all,
              onDestinationSelected: (i) => onSelect(items[i].id),
              destinations: [for (final d in items) NavigationRailDestination(icon: Icon(d.icon), label: Text(d.label))],
            ),
            const VerticalDivider(width: 1),
            Expanded(child: SafeArea(child: body)),
          ]),
        );
      case FormFactor.desktop:
        return Scaffold(
          body: Row(children: [
            SizedBox(
              width: 248,
              child: ListView(padding: const EdgeInsets.symmetric(vertical: 12), children: _sidebar(context, items)),
            ),
            const VerticalDivider(width: 1),
            Expanded(child: body),
          ]),
        );
    }
  }

  List<Widget> _sidebar(BuildContext context, List<NavDestination> items) {
    final out = <Widget>[];
    String? group;
    for (final d in items) {
      if (d.group != group) {
        group = d.group;
        out.add(Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
          child: Text(group, style: Theme.of(context).textTheme.labelSmall),
        ));
      }
      out.add(ListTile(
        key: ValueKey('nav-${d.id}'),
        dense: true,
        leading: Icon(d.icon),
        title: Text(d.label),
        selected: d.id == selectedId,
        onTap: () => onSelect(d.id),
      ));
    }
    return out;
  }

  void _quickSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final a in quickActions)
            ListTile(
              key: Key('qa-${a.key}'),
              leading: CircleAvatar(backgroundColor: Theme.of(context).colorScheme.primaryContainer, child: Icon(a.icon, color: Theme.of(context).colorScheme.onPrimaryContainer)),
              title: Text(a.label, style: const TextStyle(fontWeight: FontWeight.w600)),
              onTap: () {
                Navigator.pop(sheet);
                a.onTap();
              },
            ),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }
}
