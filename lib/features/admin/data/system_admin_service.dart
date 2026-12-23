import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/backend/hub_backend.dart';
import '../../../core/utils/keyboard_layout_converter.dart';
import '../domain/admin_permissions.dart';
import '../domain/repositories/admin_orders_repository.dart';

// ------------------------------------------------------------------ models

/// A `pos_customers` row with its order totals.
class AdminCustomer {
  const AdminCustomer({
    required this.id,
    required this.name,
    this.phone,
    this.phone2,
    this.phone3,
    this.phone4,
    this.phone5,
    this.address,
    this.zone,
    this.isVip = false,
    this.governorate,
    this.city,
    this.building,
    this.floor,
    this.apartment,
    this.latitude,
    this.longitude,
    this.ordersCount = 0,
    this.totalSpent = 0,
    this.lastOrderAt,
  });

  final int id;
  final String name;
  final String? phone;
  final String? phone2;
  final String? phone3;
  final String? phone4;
  final String? phone5;
  final String? address;
  final String? zone;
  final bool isVip;
  final String? governorate;
  final String? city;
  final String? building;
  final String? floor;
  final String? apartment;
  final double? latitude;
  final double? longitude;
  final int ordersCount;
  final double totalSpent;
  final DateTime? lastOrderAt;

  List<String?> get phoneSlots => [phone, phone2, phone3, phone4, phone5];

  bool get hasPin => latitude != null && longitude != null;
}

/// Every editable field of one customer plus its order stats
/// (`admin_customer_profile`).
class AdminCustomerProfile {
  const AdminCustomerProfile({
    required this.id,
    required this.name,
    this.phones = const [],
    this.area,
    this.street,
    this.address,
    this.building,
    this.floor,
    this.apartment,
    this.landmark,
    this.notes,
    this.isAppAccount = false,
    this.isDeleted = false,
    this.ordersCount = 0,
    this.totalSpent = 0,
    this.lastOrderAt,
  });

  final int id;
  final String name;

  /// Non-empty phone slots, main phone first.
  final List<String> phones;
  final String? area;
  final String? street;
  final String? address;
  final String? building;
  final String? floor;
  final String? apartment;
  final String? landmark;
  final String? notes;

  /// Linked to a storefront account (`profile_id`).
  final bool isAppAccount;
  final bool isDeleted;
  final int ordersCount;
  final double totalSpent;
  final DateTime? lastOrderAt;
}

/// What «حفظ التعديلات» sends. Empty strings clear a field.
class AdminCustomerEdit {
  const AdminCustomerEdit({
    required this.name,
    required this.phone,
    this.extraPhones = const [],
    this.area = '',
    this.street = '',
    this.address = '',
    this.building = '',
    this.floor = '',
    this.apartment = '',
    this.landmark = '',
    this.notes = '',
  });

  final String name;
  final String phone;

  /// Up to four alternate phones.
  final List<String> extraPhones;
  final String area;
  final String street;
  final String address;
  final String building;
  final String floor;
  final String apartment;
  final String landmark;
  final String notes;

  String _extra(int i) => i < extraPhones.length ? extraPhones[i] : '';

  Map<String, dynamic> toRpcParams(int id) => {
        'p_customer_id': id,
        'p_full_name': name,
        'p_phone': phone,
        'p_phone2': _extra(0),
        'p_phone3': _extra(1),
        'p_phone4': _extra(2),
        'p_phone5': _extra(3),
        'p_area': area,
        'p_street': street,
        'p_address': address,
        'p_building': building,
        'p_floor': floor,
        'p_apartment': apartment,
        'p_landmark': landmark,
        'p_notes': notes,
      };

  /// Body of the hub `PATCH /api/customers/{id}`.
  Map<String, dynamic> toHubBody() => {
        'full_name': name,
        'phone': phone,
        'phone2': _extra(0),
        'phone3': _extra(1),
        'phone4': _extra(2),
        'phone5': _extra(3),
        'zone': area,
        'area': area,
        'street': street,
        'address': address,
        'building': building,
        'floor': floor,
        'apartment': apartment,
        'landmark': landmark,
        'notes': notes,
      };
}

/// A soft-deleted customer («عرض العملاء المحذوفين»).
class AdminDeletedCustomer {
  const AdminDeletedCustomer({
    required this.id,
    required this.name,
    this.phone,
    this.address,
    this.deletedAt,
    this.deletedBy,
    this.ordersCount = 0,
  });

  final int id;
  final String name;
  final String? phone;
  final String? address;
  final DateTime? deletedAt;
  final String? deletedBy;
  final int ordersCount;
}

/// A customer holding a given phone (duplicate / deleted-number checks).
class CustomerPhoneMatch {
  const CustomerPhoneMatch({
    required this.id,
    required this.name,
    this.phone,
    this.isDeleted = false,
  });

  final int id;
  final String name;
  final String? phone;
  final bool isDeleted;
}

/// Egyptian mobile as stored: Arabic-Indic digits → ASCII, spaces / dashes
/// dropped, +20 / 0020 → leading 0.
String normalizeCustomerPhoneInput(String raw) {
  const arabic = '٠١٢٣٤٥٦٧٨٩';
  const persian = '۰۱۲۳۴۵۶۷۸۹';
  final buffer = StringBuffer();
  for (final rune in raw.runes) {
    final ch = String.fromCharCode(rune);
    final a = arabic.indexOf(ch);
    final p = persian.indexOf(ch);
    if (a >= 0) {
      buffer.write(a);
    } else if (p >= 0) {
      buffer.write(p);
    } else if (RegExp(r'\d').hasMatch(ch)) {
      buffer.write(ch);
    }
  }
  var digits = buffer.toString();
  if (digits.startsWith('0020')) {
    digits = '0${digits.substring(4)}';
  } else if (digits.startsWith('20') && digits.length == 12) {
    digits = '0${digits.substring(2)}';
  } else if (digits.length == 10 && digits.startsWith('1')) {
    digits = '0$digits';
  }
  return digits;
}

/// Result of `admin_link_staff_profile`. [ok] is false when the email is
/// not registered yet; the staff username row is left in place.
class StaffLinkResult {
  const StaffLinkResult({required this.ok, this.reason, this.email});

  const StaffLinkResult.linked({this.email}) : ok = true, reason = null;

  final bool ok;
  final String? reason;
  final String? email;

  bool get emailNotFound => reason == 'email_not_found';
}

/// A preparer, driver, taker or admin (`staff` row with login credentials).
class StaffMember {
  const StaffMember({
    required this.id,
    required this.name,
    required this.role,
    this.phone,
    this.username,
    this.profileId,
    this.email,
    this.isActive = true,
  });

  final String id;
  final String name;

  /// `preparer` | `driver` | `taker` | `admin`.
  final String role;
  final String? phone;
  final String? username;
  final String? profileId;

  /// Linked Auth email when [profileId] is set (filled by list join when available).
  final String? email;
  final bool isActive;
}

/// An account that can use the dashboard (`profiles.role` admin, warehouse,
/// cashier), or one an administrator disabled.
class DashboardUser {
  const DashboardUser({
    required this.id,
    required this.role,
    this.name,
    this.phone,
    this.email,
    this.disabled = false,
    this.staffId,
    this.staffUsername,
  });

  final String id;
  final String? name;
  final String? phone;
  final String? email;

  /// The dashboard role; for a disabled user, the role it will return to.
  final String role;
  final bool disabled;

  /// Linked `staff` row used by Staff Login (may be the seeded `admin`).
  final String? staffId;
  final String? staffUsername;

  bool get isAdmin => role == DashboardUserRole.admin.value;

  String get title => name ?? phone ?? email ?? id;
}

/// A registered account that can be given a dashboard role.
class AccountMatch {
  const AccountMatch({required this.id, this.name, this.phone, this.email});

  final String id;
  final String? name;
  final String? phone;
  final String? email;

  String get title => name ?? phone ?? email ?? id;
}

/// A delivery zone (`delivery_zones` row), identified by its Fujitsu id.
class DeliveryZone {
  const DeliveryZone({
    required this.fujitsuZoneId,
    required this.governorate,
    required this.city,
    required this.name,
    this.deliveryFee,
    this.isActive = true,
  });

  final String fujitsuZoneId;
  final String governorate;
  final String city;
  final String name;
  final double? deliveryFee;
  final bool isActive;
}

// ----------------------------------------------------------------- service

/// Everything «إدارة النظام» reads and writes. Writes go through
/// security-definer functions that check the caller's permission.
abstract class SystemAdminService {
  /// Newest customers when [query] is empty; else matches on phone, name or
  /// address.
  Future<List<AdminCustomer>> searchCustomers(String query);

  /// Fails for customers that have orders.
  Future<void> deleteCustomer(int id);

  Future<AdminCustomerProfile> customerProfile(int id);
  Future<void> updateCustomer(int id, AdminCustomerEdit edit);

  /// Hides the customer from every list and search; orders stay intact.
  Future<void> softDeleteCustomer(int id, {required String actorName});
  Future<void> restoreCustomer(int id);
  Future<List<AdminDeletedCustomer>> listDeletedCustomers(String query);

  /// Customers (active or deleted) holding [phone] in any slot.
  Future<List<CustomerPhoneMatch>> customersByPhone(
    String phone, {
    int? excludeId,
  });

  Future<List<StaffMember>> staff({List<String>? roles});
  Future<String> addStaff({
    required String name,
    required String role,
    required String phone,
    required String username,
    required String password,
    String? profileId,
  });
  Future<void> updateStaff({
    required String id,
    String? name,
    String? phone,
    String? username,
    String? password,
  });

  /// Links [staffId] to the Auth user with [email], or clears the link.
  ///
  /// A missing storefront account returns [StaffLinkResult.ok] false with
  /// `email_not_found` and does not throw, so the username login can stay.
  Future<StaffLinkResult> linkStaffProfile({
    required String staffId,
    String? email,
    bool clear = false,
  });

  Future<void> setStaffActive({required String id, required bool active});
  Future<void> deleteStaff(String id);

  Future<List<DashboardUser>> dashboardUsers();
  Future<List<AccountMatch>> findAccounts(String query);

  /// Gives [userId] the dashboard [role]; [disabled] switches the account
  /// off (it keeps [role] for when it is enabled again).
  Future<void> setUserRole({
    required String userId,
    required String role,
    String? fullName,
    bool disabled = false,
  });

  /// Permission keys of the signed-in user.
  Future<Set<String>> myPermissions();

  /// Permission keys for a staff-login row (linked profile grants).
  Future<Set<String>> staffMemberPermissions(String staffId);

  Future<Set<String>> permissionsOf(String userId);
  Future<void> setPermissions(String userId, Set<String> permissions);

  /// Writes the canonical permission keys onto the staff row.
  Future<void> setStaffPermissions(String staffId, Set<String> permissions);

  Future<List<DeliveryZone>> zones();
  Future<void> saveZone({
    required String fujitsuZoneId,
    required bool isNew,
    required String governorate,
    required String city,
    required String name,
    double? deliveryFee,
    bool isActive = true,
  });
  Future<void> deleteZone(String fujitsuZoneId);
}

String _staffRole(String raw) => switch (raw.trim().toLowerCase()) {
      'warehouse' => 'preparer',
      'cashier' => 'taker',
      'delivery' => 'driver',
      _ => raw.trim().toLowerCase(),
    };

/// A readable (Arabic) message for [error].
String describeAdminError(Object error) {
  if (error is AdminFailure) return error.message;
  final text = error is PostgrestException
      ? '${error.message} ${error.details ?? ''} ${error.code ?? ''}'
      : '$error';
  if (text.contains('customer_has_orders')) {
    return 'لا يمكن حذف عميل له طلبات سابقة';
  }
  if (text.contains('customer_not_found')) {
    return 'العميل غير موجود';
  }
  if (text.contains('name_required')) {
    return 'اسم العميل مطلوب';
  }
  if (text.contains('cannot_change_self')) {
    return 'لا يمكنك تعديل حسابك أنت';
  }
  if (text.contains('admin_required')) {
    return 'هذا الإجراء للمدير فقط';
  }
  if (text.contains('forbidden') || text.contains('42501')) {
    return 'لا تملك صلاحية لتنفيذ هذا الإجراء';
  }
  if (text.contains('23505') || text.contains('duplicate key')) {
    return 'هذا السجل موجود بالفعل';
  }
  if (text.contains('invalid_phone')) {
    return 'اكتب رقم موبايل مصري صحيح (01XXXXXXXXX)';
  }
  if (text.contains('username_required')) {
    return 'اسم المستخدم مطلوب (٣ أحرف على الأقل)';
  }
  if (text.contains('password_required')) {
    return 'كلمة المرور مطلوبة (٤ أحرف على الأقل)';
  }
  if (text.contains('invalid_credentials')) {
    return 'اسم المستخدم أو كلمة المرور غير صحيحة';
  }
  if (text.contains('account_disabled')) {
    return 'هذا الحساب معطّل، تواصل مع الإدارة';
  }
  if (text.contains('email_not_found')) {
    return 'لا يوجد حساب بهذا البريد الإلكتروني';
  }
  if (text.contains('invalid_email')) {
    return 'اكتب بريداً إلكترونياً صحيحاً';
  }
  return error is PostgrestException ? error.message : text;
}

class SupabaseSystemAdminService implements SystemAdminService {
  const SupabaseSystemAdminService(this._client);

  final SupabaseClient _client;

  static String? _text(Object? value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }

  static double? _double(Object? value) => switch (value) {
        final num number => number.toDouble(),
        final String text => double.tryParse(text),
        _ => null,
      };

  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on PostgrestException catch (error) {
      throw AdminFailure(describeAdminError(error));
    }
  }

  // ------------------------------------------------------------ customers

  @override
  Future<List<AdminCustomer>> searchCustomers(String query) => _guard(() async {
        Future<List<Map<String, dynamic>>> fetch(String q) async =>
            List<Map<String, dynamic>>.from(
              await _client.rpc('admin_search_customers', params: {
                'p_query': q,
                'p_limit': 40,
              }) as List,
            );
        final rows = await fetch(query.trim());
        final alt = keyboardLayoutAlternate(query);
        if (alt != null) {
          final seen = {for (final r in rows) r['id']};
          rows.addAll([
            for (final r in await fetch(alt))
              if (seen.add(r['id'])) r,
          ]);
        }
        return [
          for (final row in rows)
            AdminCustomer(
              id: (row['id'] as num).toInt(),
              name: _text(row['full_name']) ?? '—',
              phone: _text(row['phone']),
              phone2: _text(row['phone2']),
              phone3: _text(row['phone3']),
              phone4: _text(row['phone4']),
              phone5: _text(row['phone5']),
              address: _text(row['address']),
              zone: _text(row['zone']),
              isVip: row['customer_type'] == 'vip',
              governorate: _text(row['governorate']),
              city: _text(row['city']),
              building: _text(row['building']),
              floor: _text(row['floor']),
              apartment: _text(row['apartment']),
              latitude: _double(row['latitude']),
              longitude: _double(row['longitude']),
              ordersCount: (_double(row['orders_count']) ?? 0).toInt(),
              totalSpent: _double(row['total_spent']) ?? 0,
              lastOrderAt: DateTime.tryParse('${row['last_order_at'] ?? ''}')
                  ?.toLocal(),
            ),
        ];
      });

  @override
  Future<void> deleteCustomer(int id) => _guard(() async {
        await _client.rpc('admin_delete_customer', params: {'p_id': id});
      });

  /// Supabase RPC first; the Local Hub (queued in its outbox) when the hub
  /// says the internet is down or the call fails on the network. After a
  /// cloud write the hub mirror is echoed so its search updates at once.
  Future<void> _customerWrite(
    Future<void> Function() cloud,
    Future<void> Function({required bool echo}) viaHub,
  ) async {
    final hub = HubApi.instance;
    Future<void> hubWrite({required bool echo}) async {
      try {
        await viaHub(echo: echo);
      } on HubApiException catch (error) {
        if (!echo) throw AdminFailure(error.message);
      }
    }

    if (hub.usable && hub.cloudKnownOffline) return hubWrite(echo: false);
    try {
      await _guard(cloud);
    } catch (error) {
      if (hub.usable && looksLikeNetworkError(error)) {
        return hubWrite(echo: false);
      }
      rethrow;
    }
    if (hub.usable) unawaited(hubWrite(echo: true));
  }

  @override
  Future<AdminCustomerProfile> customerProfile(int id) => _guard(() async {
        final raw = await _client.rpc(
          'admin_customer_profile',
          params: {'p_customer_id': id},
        );
        final row = Map<String, dynamic>.from(raw as Map);
        return AdminCustomerProfile(
          id: (row['id'] as num).toInt(),
          name: _text(row['full_name']) ?? '—',
          phones: [
            for (final key in const ['phone', 'phone2', 'phone3', 'phone4', 'phone5'])
              if (_text(row[key]) != null) _text(row[key])!,
          ],
          area: _text(row['zone']) ?? _text(row['area']),
          street: _text(row['street']) ?? _text(row['street_address']),
          address: _text(row['address']) ?? _text(row['full_address']),
          building: _text(row['building']),
          floor: _text(row['floor']),
          apartment: _text(row['apartment']),
          landmark: _text(row['landmark']),
          notes: _text(row['notes']),
          isAppAccount: row['is_app_account'] == true,
          isDeleted: row['is_deleted'] == true,
          ordersCount: (_double(row['orders_count']) ?? 0).toInt(),
          totalSpent: _double(row['total_spent']) ?? 0,
          lastOrderAt:
              DateTime.tryParse('${row['last_order_at'] ?? ''}')?.toLocal(),
        );
      });

  @override
  Future<void> updateCustomer(int id, AdminCustomerEdit edit) =>
      _customerWrite(
        () => _client.rpc('admin_update_customer',
            params: edit.toRpcParams(id)),
        ({required echo}) => HubApi.instance.patch(
          '/api/customers/$id',
          {...edit.toHubBody(), 'echo': echo},
        ),
      );

  @override
  Future<void> softDeleteCustomer(int id, {required String actorName}) =>
      _customerWrite(
        () => _client.rpc('admin_soft_delete_customer', params: {
          'p_customer_id': id,
          'p_actor_name': actorName,
        }),
        ({required echo}) => HubApi.instance.post(
          '/api/customers/$id/soft-delete',
          {'actor_name': actorName, 'echo': echo},
        ),
      );

  @override
  Future<void> restoreCustomer(int id) => _customerWrite(
        () => _client.rpc('admin_restore_customer',
            params: {'p_customer_id': id}),
        ({required echo}) => HubApi.instance.post(
          '/api/customers/$id/restore',
          {'echo': echo},
        ),
      );

  @override
  Future<List<AdminDeletedCustomer>> listDeletedCustomers(String query) =>
      _guard(() async {
        final rows = await _client.rpc('admin_deleted_customers', params: {
          'p_query': query.trim(),
          'p_limit': 200,
        });
        return [
          for (final row in List<Map<String, dynamic>>.from(rows as List))
            AdminDeletedCustomer(
              id: (row['id'] as num).toInt(),
              name: _text(row['full_name']) ?? '—',
              phone: _text(row['phone']),
              address: _text(row['address']),
              deletedAt:
                  DateTime.tryParse('${row['deleted_at'] ?? ''}')?.toLocal(),
              deletedBy: _text(row['deleted_by']),
              ordersCount: (_double(row['orders_count']) ?? 0).toInt(),
            ),
        ];
      });

  @override
  Future<List<CustomerPhoneMatch>> customersByPhone(
    String phone, {
    int? excludeId,
  }) =>
      _guard(() async {
        final digits = normalizeCustomerPhoneInput(phone);
        if (digits.length < 8) return const [];
        final rows = await _client.rpc('admin_find_customers_by_phone', params: {
          'p_phone': digits,
          'p_exclude_id': excludeId,
        });
        return [
          for (final row in List<Map<String, dynamic>>.from(rows as List))
            CustomerPhoneMatch(
              id: (row['id'] as num).toInt(),
              name: _text(row['full_name']) ?? '—',
              phone: _text(row['phone']),
              isDeleted: row['is_deleted'] == true,
            ),
        ];
      });

  // ---------------------------------------------------------------- staff

  @override
  Future<List<StaffMember>> staff({List<String>? roles}) => _guard(() async {
        final filter = (roles ??
                const ['admin', 'taker', 'preparer', 'driver'])
            .toSet();
        final rows = await _client
            .from('staff')
            .select(
              'id, name, role, phone, username, profile_id, is_active, linked_email',
            )
            .order('name');
        return [
          for (final row in rows)
            if (filter.contains(_staffRole('${row['role']}')))
            StaffMember(
              id: '${row['id']}',
              name: _text(row['name']) ?? '—',
              role: _staffRole('${row['role']}'),
              phone: _text(row['phone']),
              username: _text(row['username']),
              profileId: _text(row['profile_id']),
              email: _text(row['linked_email']),
              isActive: row['is_active'] != false,
            ),
        ];
      });

  @override
  Future<String> addStaff({
    required String name,
    required String role,
    required String phone,
    required String username,
    required String password,
    String? profileId,
  }) =>
      _guard(() async {
        final id = await _client.rpc('admin_add_staff', params: {
          'p_name': name.trim(),
          'p_role': role,
          'p_phone': phone.trim(),
          'p_username': username.trim(),
          'p_password': password,
          'p_profile_id': profileId,
        });
        return '$id';
      });

  @override
  Future<void> updateStaff({
    required String id,
    String? name,
    String? phone,
    String? username,
    String? password,
  }) =>
      _guard(() async {
        await _client.rpc('admin_update_staff', params: {
          'p_id': id,
          'p_name': name?.trim(),
          'p_phone': phone?.trim(),
          'p_username': username?.trim(),
          'p_password': password == null || password.isEmpty ? null : password,
        });
      });

  @override
  Future<StaffLinkResult> linkStaffProfile({
    required String staffId,
    String? email,
    bool clear = false,
  }) =>
      _guard(() async {
        final raw = await _client.rpc('admin_link_staff_profile', params: {
          'p_staff_id': staffId,
          'p_email': email?.trim(),
          'p_clear': clear,
        });
        if (raw is Map) {
          final ok = raw['ok'] == true;
          final reason = _text(raw['reason']);
          if (!ok && reason == 'forbidden') {
            throw const AdminFailure('لا تملك صلاحية لتنفيذ هذا الإجراء');
          }
          if (!ok && reason == 'staff_not_found') {
            throw const AdminFailure('تعذّر العثور على سجل الموظف');
          }
          return StaffLinkResult(
            ok: ok,
            reason: reason,
            email: _text(raw['email']) ?? email?.trim(),
          );
        }
        return StaffLinkResult.linked(email: email?.trim());
      });

  @override
  Future<void> setStaffActive({required String id, required bool active}) =>
      _guard(() async {
        await _client.rpc('admin_set_staff_active', params: {
          'p_id': id,
          'p_active': active,
        });
      });

  @override
  Future<void> deleteStaff(String id) => _guard(() async {
        await _client.rpc('admin_delete_staff', params: {'p_id': id});
      });

  // ---------------------------------------------------------------- users

  @override
  Future<List<DashboardUser>> dashboardUsers() => _guard(() async {
        final rows = await _client.rpc('admin_list_dashboard_users');
        return [
          for (final row in List<Map<String, dynamic>>.from(rows as List))
            DashboardUser(
              id: '${row['id']}',
              name: _text(row['full_name']),
              phone: _text(row['phone']),
              email: _text(row['email']),
              role: '${row['role']}',
              disabled: row['is_disabled'] == true,
              staffId: _text(row['staff_id']),
              staffUsername: _text(row['staff_username']),
            ),
        ];
      });

  @override
  Future<List<AccountMatch>> findAccounts(String query) => _guard(() async {
        final rows =
            await _client.rpc('admin_find_accounts', params: {'p_query': query});
        return [
          for (final row in List<Map<String, dynamic>>.from(rows as List))
            AccountMatch(
              id: '${row['id']}',
              name: _text(row['full_name']),
              phone: _text(row['phone']),
              email: _text(row['email']),
            ),
        ];
      });

  @override
  Future<void> setUserRole({
    required String userId,
    required String role,
    String? fullName,
    bool disabled = false,
  }) =>
      _guard(() async {
        await _client.rpc('admin_set_user_role', params: {
          'p_user_id': userId,
          'p_role': role,
          'p_full_name': fullName?.trim().isEmpty ?? true ? null : fullName,
          'p_disabled': disabled,
        });
      });

  // ---------------------------------------------------------- permissions

  Set<String> _keys(Object? value) =>
      {for (final key in (value as List? ?? const [])) '$key'};

  @override
  Future<Set<String>> myPermissions() => _guard(() async {
        return _keys(await _client.rpc('my_permissions'));
      });

  @override
  Future<Set<String>> staffMemberPermissions(String staffId) =>
      _guard(() async {
        return _keys(await _client.rpc(
          'staff_member_permissions',
          params: {'p_staff_id': staffId},
        ));
      });

  @override
  Future<Set<String>> permissionsOf(String userId) => _guard(() async {
        return _keys(await _client
            .rpc('admin_get_permissions', params: {'p_user_id': userId}));
      });

  @override
  Future<void> setPermissions(String userId, Set<String> permissions) =>
      _guard(() async {
        await _client.rpc('admin_set_permissions', params: {
          'p_user_id': userId,
          'p_permissions': permissions.toList()..sort(),
        });
      });

  @override
  Future<void> setStaffPermissions(
    String staffId,
    Set<String> permissions,
  ) =>
      _guard(() async {
        await _client.rpc('admin_set_staff_permissions', params: {
          'p_staff_id': staffId,
          'p_permissions': permissions.toList()..sort(),
        });
      });

  // ---------------------------------------------------------------- zones

  static const _zoneColumns =
      'fujitsu_zone_id, governorate, city, name, delivery_fee, is_active';

  /// `delivery_zones.fujitsu_zone_id` may be a number or text column.
  static Object _zoneKey(String id) => int.tryParse(id) ?? id;

  @override
  Future<List<DeliveryZone>> zones() => _guard(() async {
        final rows = await _client
            .from('delivery_zones')
            .select(_zoneColumns)
            .order('governorate')
            .order('city')
            .order('name');
        return [
          for (final row in rows)
            DeliveryZone(
              fujitsuZoneId: '${row['fujitsu_zone_id']}',
              governorate: '${row['governorate'] ?? ''}',
              city: '${row['city'] ?? ''}',
              name: '${row['name'] ?? ''}',
              deliveryFee: _double(row['delivery_fee']),
              isActive: row['is_active'] != false,
            ),
        ];
      });

  @override
  Future<void> saveZone({
    required String fujitsuZoneId,
    required bool isNew,
    required String governorate,
    required String city,
    required String name,
    double? deliveryFee,
    bool isActive = true,
  }) =>
      _guard(() async {
        final values = {
          'governorate': governorate.trim(),
          'city': city.trim(),
          'name': name.trim(),
          'delivery_fee': deliveryFee,
          'is_active': isActive,
        };
        final key = _zoneKey(fujitsuZoneId.trim());
        final saved = isNew
            ? await _client
                .from('delivery_zones')
                .insert({'fujitsu_zone_id': key, ...values})
                .select('fujitsu_zone_id')
            : await _client
                .from('delivery_zones')
                .update(values)
                .eq('fujitsu_zone_id', key)
                .select('fujitsu_zone_id');
        if (saved.isEmpty) {
          throw const AdminFailure('لا تملك صلاحية لتنفيذ هذا الإجراء');
        }
      });

  @override
  Future<void> deleteZone(String fujitsuZoneId) => _guard(() async {
        final deleted = await _client
            .from('delivery_zones')
            .delete()
            .eq('fujitsu_zone_id', _zoneKey(fujitsuZoneId))
            .select('fujitsu_zone_id');
        if (deleted.isEmpty) {
          throw const AdminFailure('لا تملك صلاحية لتنفيذ هذا الإجراء');
        }
      });}
