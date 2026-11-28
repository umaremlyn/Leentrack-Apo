import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/business_type.dart';
import '../../app/providers.dart';
import '../../core/business_profile.dart';
import '../../core/nav_destinations.dart';
import '../../app_shell.dart';
import '../credit/credit_screen.dart';
import '../customers/customers_screen.dart';
import '../dashboard/dashboard_screen.dart';
import '../expenses/expenses_screen.dart';
import '../purchases/purchases_screen.dart';
import '../reports/reports_screen.dart';
import '../inventory/inventory_screen.dart';
import '../inventory/product_form.dart';
import 'today_screen.dart';
import '../onboarding/business_type_screen.dart';
import '../inventory/expiry_screen.dart';
import '../orders/order_form.dart';
import '../setup/business_details_screen.dart';
import '../orders/orders_screen.dart';
import 'more_screen.dart';
import '../locations/locations_screen.dart';
import '../pos/pos_screen.dart';
import '../sales/sales_screen.dart';
import '../settings/settings_screen.dart';
import '../staff/staff_screen.dart';
import '../sync/sync_screen.dart';

/// The signed-in app: real role from the membership, the sync bar on top, the offline-capable screens wired in.
/// Screens that need the server's full picture (reports, purchases, …) are Phase 6/7 and say so instead of pretending.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});
  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  String? _selected;

  @override
  Widget build(BuildContext context) {
    final app = ref.watch(sessionProvider);
    final w = app.work!;
    final type = ref.watch(businessTypeProvider);
    final profile = ref.watch(businessProfileProvider);
    // A new owner says what kind of business this is before anything else; everyone else just gets the standard set.
    if (w.role == 'owner' && !BusinessProfile.isKnown(type)) return const BusinessTypeScreen(firstRun: true);
    // a cashier opens straight into selling; owners and managers start from Home
    final selected = _selected ?? (w.isManager ? 'home' : 'pos');
    return AppShell(
      role: w.role,
      profile: profile,
      quickActions: _quick(w.isManager, profile),
      selectedId: selected,
      onSelect: (id) => setState(() => _selected = id),
      body: Column(children: [
        Material(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(children: [
              Expanded(child: Text('${w.membership.name} · ${w.role}', style: Theme.of(context).textTheme.titleSmall, overflow: TextOverflow.ellipsis)),
              if ((app.user?.memberships.length ?? 0) > 1) IconButton(tooltip: 'Switch business', icon: const Icon(Icons.swap_horiz), onPressed: () => ref.read(sessionProvider.notifier).switchBusiness()),
              IconButton(key: const Key('open-settings'), tooltip: 'Settings', icon: const Icon(Icons.settings_outlined), onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen()))),
              IconButton(key: const Key('logout'), tooltip: 'Sign out', icon: const Icon(Icons.logout), onPressed: () => ref.read(sessionProvider.notifier).logout()),
            ]),
          ),
        ),
        SyncBar(onOpen: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SyncScreen()))),
        Expanded(child: _body(selected, w.role, profile)),
      ]),
    );
  }

  void _addItem() => Navigator.of(context).push(MaterialPageRoute<bool>(builder: (_) => const ProductFormPage(initialType: 'product')));

  void _addService() => Navigator.of(context).push(MaterialPageRoute<bool>(builder: (_) => const ProductFormPage(initialType: 'service')));

  Future<void> _openDetails() => Navigator.of(context).push(MaterialPageRoute<bool>(builder: (_) => const BusinessDetailsScreen()));

  /// The big + offers this kind of business's everyday actions (see BusinessProfile.tiles for the Home shortcuts).
  List<QuickAction> _quick(bool manager, BusinessProfile profile) {
    VoidCallback go(String id) => () => setState(() => _selected = id);
    final all = <String, QuickAction>{
      'order': QuickAction('order', 'New order', Icons.checklist_rtl_outlined, () => Navigator.of(context).push(MaterialPageRoute<Object?>(builder: (_) => const OrderFormPage()))),
      'sale': QuickAction('sale', profile.navLabels['pos'] ?? 'New sale', Icons.point_of_sale, go('pos')),
      'invoice': QuickAction('sale', 'New invoice', Icons.request_quote_outlined, go('pos')),
      'item': QuickAction('item', 'Add ${profile.itemSingular.toLowerCase()}', Icons.add_box_outlined, _addItem),
      'service': QuickAction('service', 'Add service', Icons.content_cut, _addService),
      'customer': QuickAction('customer', 'New ${profile.customerSingular.toLowerCase()}', Icons.person_add_alt, go('customers')),
      'payment': QuickAction('payment', 'Record a payment', Icons.payments_outlined, go('credit')),
      'expense': QuickAction('expense', 'Log an expense', Icons.receipt_long_outlined, go('expenses')),
    };
    const managerOnly = {'item', 'service', 'payment', 'expense'};
    return [for (final id in profile.tiles) if (all.containsKey(id) && (manager || !managerOnly.contains(id))) all[id]!];
  }

  Widget _body(String id, String role, BusinessProfile profile) => switch (id) {
        'orders' => const OrdersScreen(),
        'expiry' => const ExpiryScreen(),
        'home' => TodayScreen(onGo: (id) => setState(() => _selected = id), onAddItem: _addItem, onAddService: _addService, onOpenDetails: _openDetails),
        'records' || 'money' || 'more' => _hub(id, role, profile),
        'pos' => const PosScreen(),
        'customers' => const CustomersScreen(),
        'inventory' => const InventoryScreen(),
        'sales' => const SalesScreen(),
        'dashboard' => const DashboardScreen(),
        'purchases' => const PurchasesScreen(),
        'staff' => const StaffScreen(),
        'locations' => const LocationsScreen(),
        'credit' => const CreditScreen(),
        'expenses' => const ExpensesScreen(),
        'reports' => const ReportsScreen(),
        _ => Center(child: Padding(padding: const EdgeInsets.all(24), child: Text('“$id” needs the server and is part of a later phase.', textAlign: TextAlign.center))),
      };

  Widget _hub(String id, String role, BusinessProfile profile) {
    final (hub, items) = hubsFor(role, profile: profile).firstWhere((h) => h.$1.id == id);
    return MoreScreen(
      title: hub.label,
      items: items,
      onPick: (i) => setState(() => _selected = i),
      extras: id != 'more'
          ? const []
          : [
              ListTile(key: const Key('more-details'), leading: const Icon(Icons.storefront_outlined), title: const Text('Business details'), subtitle: const Text('Logo, bank details, phone'), trailing: const Icon(Icons.chevron_right), onTap: _openDetails),
              ListTile(key: const Key('more-settings'), leading: const Icon(Icons.settings_outlined), title: const Text('Settings'), trailing: const Icon(Icons.chevron_right), onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SettingsScreen()))),
              ListTile(key: const Key('more-sync'), leading: const Icon(Icons.sync), title: const Text('Sync status'), trailing: const Icon(Icons.chevron_right), onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SyncScreen()))),
              ListTile(key: const Key('more-signout'), leading: const Icon(Icons.logout), title: const Text('Sign out'), onTap: () => ref.read(sessionProvider.notifier).logout()),
            ],
    );
  }
}
