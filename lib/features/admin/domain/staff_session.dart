/// Active dashboard staff member for the current shift (separate from the
/// device's Supabase Auth account that opened the app).
///
/// All Reception / Preparer / Driver attribution MUST read from this session
/// — never from a stale `auth.currentUser` left by a previous employee.
class StaffSession {
  const StaffSession({
    required this.id,
    required this.name,
    required this.role,
    required this.username,
    this.phone,
    this.profileId,
    this.email,
    this.deviceUserId,
    this.permissionKeys = const {},
    this.permissionsLoaded = false,
  });

  final String id;
  final String name;

  /// Normalized: `admin` | `taker` | `preparer` | `driver`.
  final String role;
  final String username;
  final String? phone;

  /// Linked Supabase Auth / profiles id when the staff row is tied to an email.
  final String? profileId;

  /// Linked Auth email (when [profileId] resolves).
  final String? email;

  /// Device Auth user id captured at staff login (for diagnostics).
  final String? deviceUserId;

  /// Grants loaded from `staff.permissions` for this shift.
  ///
  /// Not restored from local storage. Missing keys stay denied until the
  /// database row is fetched.
  final Set<String> permissionKeys;

  /// False until the latest staff-row permissions have been read.
  final bool permissionsLoaded;

  StaffSession copyWith({
    Set<String>? permissionKeys,
    bool? permissionsLoaded,
  }) =>
      StaffSession(
        id: id,
        name: name,
        role: role,
        username: username,
        phone: phone,
        profileId: profileId,
        email: email,
        deviceUserId: deviceUserId,
        permissionKeys: permissionKeys ?? this.permissionKeys,
        permissionsLoaded: permissionsLoaded ?? this.permissionsLoaded,
      );

  bool get isAdmin => role == 'admin';
  bool get isTaker => role == 'taker';
  bool get isPreparer => role == 'preparer';
  bool get isDriver => role == 'driver';

  /// Main top tabs this role may open.
  ///
  /// Values match `AdminMenu` in `unified_dashboard_screen.dart`:
  /// receive=0, status=1, products=2, staff=3, reports=4, magazines=5,
  /// support=6, notifications=7, pendingSubscriptions=8, search=9.
  List<int> get allowedTabs {
    if (isAdmin) {
      return const [0, 1, 9, 4, 3]; // receive, status, search, reports, system
    }
    if (isTaker) {
      return const [0, 1, 9, 4]; // receive, status, search, reports
    }
    // Preparer / driver: «بحث» only when `can_search_orders` is granted
    // (filtered in staffAllowedMenusProvider).
    return const [1, 9]; // status, search
  }

  /// Secondary sidebar entries — must match `AdminMenu.secondary`
  /// (products=2, promotions=10, magazines=5, support=6, notifications=7,
  /// pending=8).
  static const systemSidebarMenus = <int>[2, 10, 5, 6, 7, 8];

  bool get canOpenSystemMenu => isAdmin;

  /// Top tabs plus (for admin) the system sidebar sections.
  bool canOpenMenu(int menu) {
    if (allowedTabs.contains(menu)) return true;
    return canOpenSystemMenu && systemSidebarMenus.contains(menu);
  }

  /// Delivery-stage orders only (ready / out for delivery).
  bool get deliveryOrdersOnly => isDriver;

  String get roleLabel => switch (role) {
        'admin' => 'أدمن',
        'taker' => 'متلقي طلبات',
        'preparer' => 'محضر',
        'driver' => 'طيار',
        _ => role,
      };

  /// Pill text: `الموظف النشط: الاسم • الدور`
  String get activeBadgeLabel => 'الموظف النشط: $name • $roleLabel';

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'role': role,
        'username': username,
        if (phone != null) 'phone': phone,
        if (profileId != null) 'profileId': profileId,
        if (email != null) 'email': email,
        if (deviceUserId != null) 'deviceUserId': deviceUserId,
      };

  factory StaffSession.fromJson(Map<String, dynamic> json) => StaffSession(
        id: '${json['id']}',
        name: '${json['name'] ?? ''}',
        role: '${json['role'] ?? ''}',
        username: '${json['username'] ?? ''}',
        phone: json['phone']?.toString(),
        profileId: json['profileId']?.toString() ?? json['profile_id']?.toString(),
        email: json['email']?.toString(),
        deviceUserId:
            json['deviceUserId']?.toString() ?? json['device_user_id']?.toString(),
      );
}

/// Mirror of the active shift for data services that have no `ref`.
abstract final class ActiveStaff {
  static StaffSession? current;
}

/// Alias used by newer call sites — same type as [StaffSession].
typedef ActiveStaffSession = StaffSession;
