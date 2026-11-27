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
  NavDestination('dashboard', 'Dashboard', Icons.dashboard_outlined, 'MAIN', _mgr),
  NavDestination('pos', 'POS', Icons.storefront_outlined, 'MAIN', _all),
  NavDestination('inventory', 'Inventory', Icons.inventory_2_outlined, 'STOCK', _mgr),
  NavDestination('purchases', 'Purchases', Icons.shopping_bag_outlined, 'STOCK', _mgr),
  NavDestination('sales', 'Sales', Icons.receipt_long_outlined, 'SALES', _all),
  NavDestination('credit', 'Credit Sales', Icons.menu_book_outlined, 'SALES', _mgr),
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
      .where((d) => d.roles.contains(role) && !p.hiddenNav.contains(d.id))
      .map((d) => p.navLabels.containsKey(d.id) ? d.withLabel(p.navLabels[d.id]!) : d)
      .toList(growable: false);
}

/// The phone shows four everyday screens on the bottom bar; the rest live under "More" (see [mobileMore]).
/// Everyday = selling, stock, sales history, then the dashboard. A cashier has only three screens, so no "More".
List<NavDestination> mobilePrimary(String role, {BusinessProfile? profile}) {
  final items = destinationsFor(role, profile: profile);
  if (items.length <= 5) return items;
  const order = ['pos', 'inventory', 'sales', 'dashboard'];
  final picked = [for (final id in order) ...items.where((d) => d.id == id)];
  return picked.take(4).toList(growable: false);
}

/// Everything not on the phone's bottom bar. Empty when all screens already fit.
List<NavDestination> mobileMore(String role, {BusinessProfile? profile}) {
  final primary = mobilePrimary(role, profile: profile).map((d) => d.id).toSet();
  return destinationsFor(role, profile: profile).where((d) => !primary.contains(d.id)).toList(growable: false);
}
