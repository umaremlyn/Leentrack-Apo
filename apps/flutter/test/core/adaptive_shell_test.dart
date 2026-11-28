import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leentrack/app_shell.dart';
import 'package:leentrack/core/breakpoints.dart';
import 'package:leentrack/core/nav_destinations.dart';

Future<void> pump(WidgetTester t, Size size, String role, {String selected = 'pos'}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    home: AppShell(role: role, selectedId: selected, onSelect: (_) {}, body: const Text('BODY'), quickActions: [QuickAction('sale', 'New sale', Icons.add, () {})]),
  ));
}

void main() {
  test('breakpoints', () {
    expect(Breakpoints.of(360), FormFactor.mobile);
    expect(Breakpoints.of(768), FormFactor.tablet);
    expect(Breakpoints.of(1280), FormFactor.desktop);
  });

  test('cashier only sees POS, Sales, Customers (mirrors source sidebar)', () {
    expect(destinationsFor('cashier').map((d) => d.id), ['pos', 'sales', 'customers']);
    expect(destinationsFor('manager').map((d) => d.id), isNot(contains('staff')));
    expect(destinationsFor('owner').map((d) => d.id), contains('staff'));
  });

  testWidgets('mobile owner: Home, Records, Money, More around a big + in the middle', (t) async {
    await pump(t, const Size(360, 800), 'owner', selected: 'home');
    for (final k in ['tab-home', 'tab-records', 'tab-money', 'tab-more', 'quick-add']) {
      expect(find.byKey(Key(k)), findsOneWidget, reason: k);
    }
    expect(find.byType(NavigationRail), findsNothing);
  });

  testWidgets('mobile cashier keeps a plain bar with all three screens', (t) async {
    await pump(t, const Size(360, 800), 'cashier');
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byKey(const Key('quick-add')), findsNothing);
  });

  test('every screen a manager may open is inside exactly one section, so nothing is unreachable on a phone', () {
    for (final role in ['owner', 'manager']) {
      final inHubs = hubsFor(role).expand((h) => h.$2.map((d) => d.id)).toList();
      final all = destinationsFor(role).map((d) => d.id).where((id) => id != 'home');
      expect(inHubs.toSet(), all.toSet(), reason: role);
      expect(inHubs.length, inHubs.toSet().length, reason: '$role: no screen listed twice');
    }
  });

  testWidgets('tablet uses a navigation rail', (t) async {
    await pump(t, const Size(800, 1024), 'owner');
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
  });

  testWidgets('desktop uses a grouped sidebar', (t) async {
    await pump(t, const Size(1400, 900), 'owner');
    expect(find.byKey(const ValueKey('nav-pos')), findsOneWidget);
    expect(find.text('FINANCE'), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
  });

  testWidgets('cashier on desktop does not get manager entries', (t) async {
    await pump(t, const Size(1400, 900), 'cashier');
    expect(find.byKey(const ValueKey('nav-expenses')), findsNothing);
    expect(find.byKey(const ValueKey('nav-pos')), findsOneWidget);
  });
}
