import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/network/supabase_providers.dart';
import '../../../profile/domain/entities/user_role.dart';
import '../../../profile/presentation/providers/profile_providers.dart';
import '../../data/report_service.dart';
import '../../data/system_admin_service.dart';
import '../../domain/admin_permissions.dart';
import 'staff_session_providers.dart';

final systemAdminServiceProvider = Provider<SystemAdminService>(
  (ref) => SupabaseSystemAdminService(ref.watch(supabaseClientProvider)),
);

final reportDataSourceProvider = Provider<ReportDataSource>(
  (ref) => SupabaseReportDataSource(ref.watch(supabaseClientProvider)),
);

/// Whether the signed-in account is a real administrator (not just the
/// supervisor PIN): only they see «الصلاحيات».
final isRealAdminProvider = Provider<bool>(
  (ref) => ref.watch(userRoleProvider).valueOrNull == UserRole.admin,
);

/// «اعتماد وتنشيط الترويج»: an admin shift, or a shift with
/// `can_approve_promotions`; with no shift, a real admin account. Mirrors
/// `public.can_approve_promo_programs()` on the server.
final canApprovePromotionsProvider = Provider<bool>((ref) {
  final staff = ref.watch(staffSessionProvider);
  if (staff != null) return staffAllowsKey(staff, 'can_approve_promotions');
  return ref.watch(isRealAdminProvider);
});

/// Permission keys of the signed-in Auth profile.
final myPermissionsProvider = FutureProvider.autoDispose<Set<String>>((ref) {
  if (ref.watch(isRealAdminProvider)) {
    return Future.value(AdminPermission.allKeys);
  }
  return ref.watch(systemAdminServiceProvider).myPermissions();
});

/// Permission keys for the active staff-login member (linked profile).
///
/// Store tablets often stay signed in as an Auth admin while staff switch
/// via `staff_login`; this provider loads the *staff* grants so toggles in
/// «الصلاحيات» actually apply after that staff member logs in.
final staffPermissionsProvider =
    FutureProvider.autoDispose<Set<String>>((ref) async {
  final staff = ref.watch(staffSessionProvider);
  if (staff == null) return {};
  if (staff.isAdmin) return AdminPermission.allKeys;
  return ref
      .watch(systemAdminServiceProvider)
      .staffMemberPermissions(staff.id);
});

/// Whether the current dashboard actor may do [permission].
///
/// Only staff/profile admins have full access. While permissions are still
/// loading, returns `false` (fail closed) so disabled tabs stay hidden.
final adminCanProvider =
    Provider.autoDispose.family<bool, AdminPermission>((ref, permission) {
  final staff = ref.watch(staffSessionProvider);
  if (staff?.isAdmin == true) return true;

  if (staff != null) {
    // Non-admin staff: only flags loaded from their staff row. The device
    // Auth profile (often a shared admin) must not grant these.
    if (!staff.permissionsLoaded) return false;
    return staffGrants(staff.permissionKeys, permission);
  }

  if (ref.watch(isRealAdminProvider)) return true;
  return ref
          .watch(myPermissionsProvider)
          .valueOrNull
          ?.contains(permission.key) ??
      false;
});

/// Alias matching the product wording: `hasPermission(key)`.
bool hasPermission(WidgetRef ref, AdminPermission permission) =>
    ref.read(adminCanProvider(permission));

/// Top-tab menu index → required [AdminPermission] (see [AdminMenu]).
AdminPermission? topTabPermission(int menu) => switch (menu) {
      0 => AdminPermission.receiveOrders, // تلقي الطلبات
      1 => AdminPermission.orderStatus, // حالة الطلب
      9 => AdminPermission.searchOrders, // بحث
      4 => AdminPermission.viewReports, // التقارير واليومية
      3 => AdminPermission.manageSystem, // إدارة النظام
      _ => null,
    };

/// Dashboard sections in landing priority, each with the `staff.permissions`
/// key that unlocks it. Indexes match `AdminMenu`.
const staffMenuPriority = <({int menu, String key})>[
  (menu: 0, key: 'can_receive_orders'), // تلقي الطلبات
  (menu: 1, key: 'can_view_order_status'), // حالة الطلب
  (menu: 9, key: 'can_search_orders'), // بحث
  (menu: 4, key: 'can_view_reports'), // التقارير واليومية
  (menu: 2, key: 'can_manage_products'), // المنتجات
  (menu: 10, key: 'can_manage_promotions'), // برامج الترويج
  (menu: 5, key: 'can_manage_magazines'), // المجلات
  (menu: 6, key: 'can_manage_support'), // الشكاوى والمحادثات
  (menu: 7, key: 'can_send_notifications'), // إرسال الإشعارات
  (menu: 3, key: 'can_access_system_admin'), // إدارة النظام
  (menu: 8, key: 'approve_subscriptions'), // طلبات الترقية
];

/// Sections the active staff member may open, in landing priority — the
/// first entry is where the dashboard lands after login.
///
/// Every section follows its own flag only (never `admin` / system access).
/// The one role exception: preparers and drivers always keep «حالة الطلب»,
/// their only work screen. Empty while permissions are still loading.
final staffAllowedMenusProvider = Provider<List<int>>((ref) {
  final staff = ref.watch(staffSessionProvider);
  if (staff == null) return const [];
  if (staff.isAdmin) return [for (final e in staffMenuPriority) e.menu];
  if (!staff.permissionsLoaded) return const [];
  final roleWorkspace = staff.isPreparer || staff.isDriver;
  return [
    for (final e in staffMenuPriority)
      if (staffAllowsKey(staff, e.key) || (roleWorkspace && e.menu == 1))
        e.menu,
  ];
});

final adminCustomersProvider = FutureProvider.autoDispose
    .family<List<AdminCustomer>, String>((ref, query) {
  return ref.watch(systemAdminServiceProvider).searchCustomers(query);
});

/// «عرض العملاء المحذوفين».
final adminDeletedCustomersProvider = FutureProvider.autoDispose
    .family<List<AdminDeletedCustomer>, String>((ref, query) {
  return ref.watch(systemAdminServiceProvider).listDeletedCustomers(query);
});

final adminStaffMembersProvider =
    FutureProvider.autoDispose<List<StaffMember>>((ref) {
  return ref.watch(systemAdminServiceProvider).staff();
});

final adminDashboardUsersProvider =
    FutureProvider.autoDispose<List<DashboardUser>>((ref) {
  return ref.watch(systemAdminServiceProvider).dashboardUsers();
});

final adminZonesProvider = FutureProvider.autoDispose<List<DeliveryZone>>((ref) {
  return ref.watch(systemAdminServiceProvider).zones();
});
