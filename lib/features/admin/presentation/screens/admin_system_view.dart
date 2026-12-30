import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/admin_permissions.dart';
import '../providers/staff_session_providers.dart';
import '../providers/system_admin_providers.dart';
import '../widgets/admin_section_widgets.dart';
import '../widgets/preparer_queue_widgets.dart';
import 'admin_customers_section.dart';
import 'admin_loyalty_settings_section.dart';
import 'admin_staff_section.dart';
import 'admin_zones_section.dart';

/// The «إدارة النظام» tab: customers, one section per staff role, zones
/// and loyalty. Permissions are edited from each person's card.
class AdminSystemView extends ConsumerStatefulWidget {
  const AdminSystemView({super.key});

  @override
  ConsumerState<AdminSystemView> createState() => _AdminSystemViewState();
}

enum _SystemSection {
  customers('العملاء', Icons.people_alt_rounded, AdminPermission.manageCustomers),
  preparers('المحضرين', Icons.inventory_2_rounded, AdminPermission.managePreparers),
  drivers('الطيارين', Icons.motorcycle_rounded, AdminPermission.manageDrivers),
  reception(
      'متلقي الطلبات', Icons.headset_mic_rounded, AdminPermission.manageUsers),
  managers('المديرين', Icons.shield_rounded, AdminPermission.manageUsers),
  zones('المناطق', Icons.map_rounded, AdminPermission.manageZones),
  loyalty('نقاط الولاء', Icons.stars_rounded, AdminPermission.manageSystem),
  alerts('إعدادات التنبيهات', Icons.notifications_active_rounded,
      AdminPermission.manageSystem);

  const _SystemSection(this.label, this.icon, this.permission);

  final String label;
  final IconData icon;
  final AdminPermission permission;

  /// Staff / permissions lists — gated on «إدارة الصلاحيات والموظفين».
  bool get isStaffSection =>
      this == preparers ||
      this == drivers ||
      this == reception ||
      this == managers;
}

class _AdminSystemViewState extends ConsumerState<AdminSystemView> {
  _SystemSection _section = _SystemSection.customers;

  @override
  Widget build(BuildContext context) {
    // The active staff member decides; the device's Auth profile only
    // counts when no staff shift is open.
    final staff = ref.watch(staffSessionProvider);
    final bool isAdmin =
        staff != null ? staff.isAdmin : ref.watch(isRealAdminProvider) == true;
    final canManageStaff =
        staffAllowsKey(staff, 'can_manage_staff_permissions');
    bool allows(_SystemSection section) {
      if (isAdmin) return true;
      if (section.isStaffSection) {
        return canManageStaff || ref.watch(adminCanProvider(section.permission));
      }
      return ref.watch(adminCanProvider(section.permission));
    }

    final sections = [
      for (final section in _SystemSection.values)
        if (allows(section)) section,
    ];

    if (sections.isEmpty) {
      return const AdminLockedSection(
          message: 'لا توجد أقسام متاحة حسب صلاحياتك');
    }

    final current = sections.contains(_section) ? _section : sections.first;

    return AdminSubMenuLayout(
      keyPrefix: 'system-menu',
      title: 'إدارة النظام',
      items: [
        for (final section in sections)
          AdminSubMenuItem(section.label, section.icon),
      ],
      selected: sections.indexOf(current),
      onSelected: (index) => setState(() => _section = sections[index]),
      body: KeyedSubtree(
        key: ValueKey(current),
        child: switch (current) {
          _SystemSection.customers => const AdminCustomersSection(),
          _SystemSection.preparers => const AdminStaffSection(role: 'preparer'),
          _SystemSection.drivers => const AdminStaffSection(role: 'driver'),
          _SystemSection.reception => const AdminStaffSection(role: 'taker'),
          _SystemSection.managers => const AdminStaffSection(role: 'admin'),
          _SystemSection.zones => const AdminZonesSection(),
          _SystemSection.loyalty => const AdminLoyaltySettingsSection(),
          _SystemSection.alerts => ListView(
              key: const Key('system-alert-settings'),
              padding: const EdgeInsets.all(16),
              children: const [
                Card(
                  child: PreparerSwitchNotificationToggle(
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  ),
                ),
              ],
            ),
        },
      ),
    );
  }
}
