import 'staff_session.dart';

/// A granular permission an administrator can give an employee in
/// «الصلاحيات». Stored in `admin_permissions.permissions` by [key] and
/// checked server-side by `public.has_permission(key)`.
enum AdminPermission {
  // —— الشاشات / القوائم ——
  receiveOrders('receive_orders', 'تلقي الطلبات', AdminPermissionGroup.menus),
  canSetDeliveryFee(
      'can_set_delivery_fee',
      'تحديد رسوم التوصيل',
      AdminPermissionGroup.menus),
  orderStatus('order_status', 'حالة الطلب', AdminPermissionGroup.menus),
  searchOrders('search_orders', 'بحث الطلبات', AdminPermissionGroup.menus),
  viewReports('view_reports', 'عرض التقارير واليومية', AdminPermissionGroup.menus),
  exportReports(
      'export_reports', 'تصدير / طباعة التقارير PDF', AdminPermissionGroup.menus),
  manageSystem(
      'manage_system', 'فتح إدارة النظام', AdminPermissionGroup.menus),
  manageProducts(
      'manage_products', 'إدارة المنتجات', AdminPermissionGroup.menus),
  manageMagazines(
      'manage_magazines', 'إدارة المجلات', AdminPermissionGroup.menus),
  manageSupport(
      'manage_support', 'الشكاوى والمحادثات', AdminPermissionGroup.menus),
  sendNotifications(
      'send_notifications', 'إرسال الإشعارات', AdminPermissionGroup.menus),
  approveSubscriptions(
      'approve_subscriptions', 'اعتماد طلبات الترقية', AdminPermissionGroup.menus),

  // —— إدارة النظام ——
  manageCustomers(
      'manage_customers', 'إضافة وتعديل العملاء', AdminPermissionGroup.system),
  deleteCustomers(
      'delete_customers', 'حذف العملاء', AdminPermissionGroup.system),
  managePreparers(
      'manage_preparers',
      'إدارة المحضرين (إضافة / حذف)',
      AdminPermissionGroup.system),
  manageDrivers(
      'manage_drivers',
      'إدارة الطيارين (إضافة / حذف)',
      AdminPermissionGroup.system),
  manageUsers(
      'manage_users',
      'إدارة المستخدمين (إضافة / تعديل / تعطيل)',
      AdminPermissionGroup.system),
  manageZones(
      'manage_zones',
      'إدارة المناطق وأسعار التوصيل',
      AdminPermissionGroup.system),

  // —— خطوات حالة الطلب ——
  startPrep('start_prep', 'بدء التجهيز', AdminPermissionGroup.orderActions),
  finishPrep('finish_prep', 'إنهاء التجهيز', AdminPermissionGroup.orderActions),
  assignDriver(
      'assign_driver', 'تعيين طيار / بدء التوصيل', AdminPermissionGroup.orderActions),
  cancelOrder('cancel_order', 'إلغاء الطلب', AdminPermissionGroup.orderActions),
  sendAlternatives(
      'send_alternatives',
      'إرسال بدائل للمنتجات',
      AdminPermissionGroup.orderActions),
  editOrders(
      'edit_orders',
      'تعديل الطلبات',
      AdminPermissionGroup.orderActions),
  changePreparer(
      'can_change_preparer',
      'تغيير المحضر',
      AdminPermissionGroup.orderActions),
  switchOrder(
      'can_switch_order',
      'تبديل الأوردر',
      AdminPermissionGroup.orderActions),
  holdOrder(
      'can_hold_order',
      'تعليق الأوردر',
      AdminPermissionGroup.orderActions);

  const AdminPermission(this.key, this.label, this.group);

  /// The value stored in the database.
  final String key;
  final String label;
  final AdminPermissionGroup group;

  static AdminPermission? fromKey(String key) {
    for (final permission in values) {
      if (permission.key == key) return permission;
    }
    return null;
  }

  /// Every permission, as an administrator holds them.
  static Set<String> get allKeys => {for (final p in values) p.key};
}

/// One switch in the parallel permissions table.
class StaffPermissionItem {
  const StaffPermissionItem({
    required this.key,
    required this.label,
    required this.column,
    this.legacy,
  });

  /// Canonical key stored on `staff.permissions`.
  final String key;
  final String label;

  /// `orders` | `catalog` | `system`.
  final String column;

  /// Older `admin_permissions` key that means the same grant.
  final AdminPermission? legacy;
}

/// The three columns shown together in «جدول الصلاحيات المتوازي».
abstract final class StaffPermissionCatalog {
  static const orders = 'orders';
  static const catalog = 'catalog';
  static const system = 'system';

  static const items = <StaffPermissionItem>[
    StaffPermissionItem(
      key: 'can_receive_orders',
      label: 'تلقي الطلبات',
      column: orders,
      legacy: AdminPermission.receiveOrders,
    ),
    StaffPermissionItem(
      key: 'can_edit_orders',
      label: 'تعديل الطلبات',
      column: orders,
      legacy: AdminPermission.editOrders,
    ),
    StaffPermissionItem(
      key: 'can_cancel_orders',
      label: 'إلغاء الطلبات',
      column: orders,
      legacy: AdminPermission.cancelOrder,
    ),
    StaffPermissionItem(
      key: 'can_set_delivery_fee',
      label: 'تحديد رسوم التوصيل',
      column: orders,
      legacy: AdminPermission.canSetDeliveryFee,
    ),
    StaffPermissionItem(
      key: 'can_view_order_status',
      label: 'حالة الطلب',
      column: orders,
      legacy: AdminPermission.orderStatus,
    ),
    StaffPermissionItem(
      key: 'can_search_orders',
      label: 'بحث الطلبات',
      column: orders,
      legacy: AdminPermission.searchOrders,
    ),
    // Two independent grants: neither key implies the other.
    StaffPermissionItem(
      key: 'can_change_preparer',
      label: 'تغيير المحضر',
      column: orders,
    ),
    StaffPermissionItem(
      key: 'can_switch_order',
      label: 'تبديل الأوردر',
      column: orders,
    ),
    StaffPermissionItem(
      key: 'can_hold_order',
      label: 'تعليق الأوردر',
      column: orders,
      legacy: AdminPermission.holdOrder,
    ),
    StaffPermissionItem(
      key: 'can_send_substitutes',
      label: 'إرسال بدائل',
      column: orders,
      legacy: AdminPermission.sendAlternatives,
    ),
    StaffPermissionItem(
      key: 'can_add_order_items',
      label: 'إضافة صنف للطلب',
      column: orders,
    ),
    StaffPermissionItem(
      key: 'can_manage_products',
      label: 'إدارة المنتجات',
      column: catalog,
      legacy: AdminPermission.manageProducts,
    ),
    StaffPermissionItem(
      key: 'can_manage_promotions',
      label: 'إنشاء برامج الترويج',
      column: catalog,
    ),
    // Writes the program to Fujitsu: admins by default, everyone else off.
    StaffPermissionItem(
      key: 'can_approve_promotions',
      label: 'اعتماد وتنشيط الترويج',
      column: catalog,
    ),
    StaffPermissionItem(
      key: 'can_manage_magazines',
      label: 'إدارة المجلات',
      column: catalog,
      legacy: AdminPermission.manageMagazines,
    ),
    StaffPermissionItem(
      key: 'can_manage_support',
      label: 'الشكاوى والمحادثات',
      column: catalog,
      legacy: AdminPermission.manageSupport,
    ),
    StaffPermissionItem(
      key: 'can_send_notifications',
      label: 'إرسال الإشعارات',
      column: catalog,
      legacy: AdminPermission.sendNotifications,
    ),
    StaffPermissionItem(
      key: 'can_view_reports',
      label: 'عرض التقارير واليومية',
      column: system,
      legacy: AdminPermission.viewReports,
    ),
    StaffPermissionItem(
      key: 'can_export_reports',
      label: 'تصدير / طباعة التقارير PDF',
      column: system,
      legacy: AdminPermission.exportReports,
    ),
    StaffPermissionItem(
      key: 'can_access_system_admin',
      label: 'فتح إدارة النظام',
      column: system,
      legacy: AdminPermission.manageSystem,
    ),
    StaffPermissionItem(
      key: 'can_manage_staff_permissions',
      label: 'إدارة الصلاحيات والموظفين',
      column: system,
      legacy: AdminPermission.manageUsers,
    ),
  ];

  static List<StaffPermissionItem> ofColumn(String column) =>
      [for (final item in items) if (item.column == column) item];

  /// Role preset. Change-preparer, switch, hold and search stay off for
  /// preparers and drivers until an admin turns them on.
  static Set<String> defaultsForRole(String role) => switch (role) {
        'admin' => {for (final item in items) item.key},
        'taker' => const {
            'can_receive_orders',
            'can_edit_orders',
            'can_cancel_orders',
            'can_set_delivery_fee',
            'can_view_order_status',
            'can_search_orders',
            'can_view_reports',
          },
        'driver' => const {'can_view_order_status'},
        'preparer' => const {'can_view_order_status'},
        _ => const {},
      };
}

/// True when [keys] contains [permission] or its canonical alias.
///
/// Missing keys are denied. Nothing here defaults a flag to true.
bool staffGrants(Set<String> keys, AdminPermission permission) {
  if (keys.contains(permission.key)) return true;
  for (final item in StaffPermissionCatalog.items) {
    final legacy = item.legacy;
    if (legacy == permission && keys.contains(item.key)) return true;
    if (item.key == permission.key &&
        legacy != null &&
        keys.contains(legacy.key)) {
      return true;
    }
  }
  return false;
}

/// Like [staffAllows] for a canonical `staff.permissions` key (e.g.
/// `can_manage_promotions`), also honouring its legacy alias.
bool staffAllowsKey(StaffSession? staff, String key) {
  if (staff == null) return false;
  if (staff.isAdmin) return true;
  if (!staff.permissionsLoaded) return false;
  final keys = staff.permissionKeys;
  if (keys.contains(key)) return true;
  for (final item in StaffPermissionCatalog.items) {
    if (item.key == key && item.legacy != null) {
      return keys.contains(item.legacy!.key);
    }
  }
  final legacy = AdminPermission.fromKey(key);
  return legacy != null && staffGrants(keys, legacy);
}

/// Admin always; every other role only when the flag was loaded and is on.
bool staffAllows(StaffSession? staff, AdminPermission permission) {
  if (staff == null) return false;
  if (staff.isAdmin) return true;
  if (!staff.permissionsLoaded) return false;
  return staffGrants(staff.permissionKeys, permission);
}

/// Groups shown as section headers in «الصلاحيات».
enum AdminPermissionGroup {
  menus('الشاشات والقوائم'),
  system('إدارة النظام'),
  orderActions('خطوات حالة الطلب');

  const AdminPermissionGroup(this.label);
  final String label;
}

/// The roles that may use the dashboard («المستخدمين»).
enum DashboardUserRole {
  admin('admin', 'مدير'),
  warehouse('warehouse', 'مخزن / تحضير'),
  cashier('cashier', 'كاشير / متلقي طلبات');

  const DashboardUserRole(this.value, this.label);

  /// `profiles.role`.
  final String value;
  final String label;

  static DashboardUserRole? fromValue(String? value) {
    for (final role in values) {
      if (role.value == value) return role;
    }
    return null;
  }
}
