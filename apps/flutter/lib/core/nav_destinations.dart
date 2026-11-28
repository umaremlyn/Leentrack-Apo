import 'package:flutter/material.dart';

import 'business_profile.dart';

/// Primary navigation, mirroring the web sidebar groups (MAIN/STOCK/SALES/FINANCE/TEAM).
/// `roles` follows the source's sidebar; real enforcement is server-side (docs/07).
class NavDestination {
  const NavDestination(this.id, this.label, this.icon, this.group, this.roles);
  final String id;
  final String label;
  final IconData icon;
  final String group;
  final Set<String> roles;

  NavDestination withLabel(String l) => NavDestination(id, l, icon, group, roles);
}

const _all = {'owner', 'manager', 'cashier'};
const _mgr = {'owner', 'manager'};

const List<NavDestination> allDestinations = [
  NavDestination('home', 'Home', Icons.home_outlined, 'MAIN', _mgr),
  NavDestination('dashboard', 'Overview', Icons.dashboard_outlined, 'MAIN', _mgr),
  NavDestination('pos', 'Sell', Icons.storefront_outlined, 'MAIN', _all),
  NavDestination('inventory', 'Products', Icons.inventory_2_outlined, 'STOCK', _mgr),
  NavDestination('expiry', 'Expiry check', Icons.event_busy_outlined, 'STOCK', _mgr),
  NavDestination('purchases', 'Buying stock', Icons.shopping_bag_outlined, 'STOCK', _mgr),
  NavDestination('orders', 'Orders', Icons.checklist_rtl_outlined, 'SALES', _all),
  NavDestination('sales', 'Sales', Icons.receipt_long_outlined, 'SALES', _all),
  NavDestination('credit', 'Owed to you', Icons.menu_book_outlined, 'SALES', _mgr),
  NavDestination('customers', 'Customers', Icons.people_outline, 'SALES', _all),
  NavDestination('profit', 'My Profit', Icons.paid_outlined, 'FINANCE', _mgr),
  NavDestination('expenses', 'Expenses', Icons.trending_down, 'FINANCE', _mgr),
  NavDestination('reports', 'Reports', Icons.bar_chart_outlined, 'FINANCE', _mgr),
  NavDestination('staff', 'Staff', Icons.manage_accounts_outlined, 'TEAM', {'owner'}),
  NavDestination('locations', 'Locations', Icons.place_outlined, 'TEAM', _mgr),
];

/// What this person may open, named the way this kind of business talks. [profile] defaults to the standard set.
List<NavDestination> destinationsFor(String role, {BusinessProfile? profile}) {
  final p = profile ?? BusinessProfile.general;
  return allDestinations
      .where((d) => d.roles.contains(role) && !p.hiddenNav.contains(d.id) && (d.id != 'orders' || p.hasOrders) && (d.id != 'expiry' || p.hasExpiry))
      .map((d) => p.navLabels.containsKey(d.id) ? d.withLabel(p.navLabels[d.id]!) : d)
      .toList(growable: false);
}

/// A phone shows a few big sections instead of a long menu: Home, Records, + (quick add), Money, More.
/// Each section opens a short list of the screens inside it.
class Hub {
  const Hub(this.id, this.label, this.icon, this.members);
  final String id;
  final String label;
  final IconData icon;
  final List<String> members;
}

const List<Hub> _hubs = [
  Hub('records', 'Records', Icons.folder_open_outlined, ['orders', 'pos', 'customers', 'sales', 'inventory', 'expiry', 'purchases']),
  Hub('money', 'Money', Icons.account_balance_wallet_outlined, ['credit', 'expenses', 'profit', 'reports', 'dashboard']),
  Hub('more', 'More', Icons.apps_outlined, ['staff', 'locations']),
];

/// People with only a few screens (a cashier) keep a plain bar; everyone else gets the sections.
bool usesHubs(String role, {BusinessProfile? profile}) => destinationsFor(role, profile: profile).length > 5;

/// Sections for this person, each holding only the screens they may open. "More" always exists (settings, sync, sign-out live there).
List<(Hub, List<NavDestination>)> hubsFor(String role, {BusinessProfile? profile}) {
  final byId = {for (final d in destinationsFor(role, profile: profile)) d.id: d};
  return [
    for (final h in _hubs)
      if (h.id == 'more' || h.members.any(byId.containsKey)) (h, [for (final m in h.members) if (byId[m] != null) byId[m]!]),
  ];
}

/// The section a screen belongs to (null for Home and other top-level screens).
String? hubIdOf(String screenId, String role, {BusinessProfile? profile}) {
  if (_hubs.any((h) => h.id == screenId)) return screenId;
  for (final (h, members) in hubsFor(role, profile: profile)) {
    if (members.any((d) => d.id == screenId)) return h.id;
  }
  return null;
}
