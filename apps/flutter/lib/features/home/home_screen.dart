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
import '../onboarding/business_type_screen.dart';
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
    if (w.role == 'owner' && (type == null || type.isEmpty)) return const BusinessTypeScreen(firstRun: true);
    final selected = _selected ?? 'pos';
    return AppShell(
      role: w.role,
      profile: profile,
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

  Widget _body(String id, String role, BusinessProfile profile) => switch (id) {
        'more' => MoreScreen(items: mobileMore(role, profile: profile), onPick: (id) => setState(() => _selected = id)),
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
}
