import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/network/supabase_providers.dart';
import '../../../../core/notifications/push_notification_service.dart';
import '../../../auth/presentation/providers/auth_providers.dart';
import '../../domain/staff_session.dart';

const _staffSessionKey = 'safeer_staff_session_v1';

/// Currently logged-in dashboard staff member (active shift), or null when
/// the staff login gate should be shown.
///
/// Prefer this (or [activeStaffSessionProvider]) for all order attribution —
/// never fall back to a previous employee's `auth.currentUser` profile name.
final staffSessionProvider =
    StateNotifierProvider<StaffSessionController, StaffSession?>(
  (ref) => StaffSessionController(ref),
);

/// Explicit alias for the unified active staff identity.
final activeStaffSessionProvider = staffSessionProvider;

class StaffSessionController extends StateNotifier<StaffSession?> {
  StaffSessionController(this._ref, {StaffSession? initial}) : super(initial) {
    // Tests pass [initial] so SharedPreferences restore does not clear it.
    if (initial == null) unawaited(_restore());
  }

  final Ref _ref;

  Future<void> _restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_staffSessionKey);
      if (raw == null || raw.isEmpty) return;
      final map = jsonDecode(raw);
      if (map is Map<String, dynamic>) {
        final session = StaffSession.fromJson(map);
        state = session;
        // Cold start after full logout may be anon — re-auth then bind shift.
        unawaited(() async {
          try {
            await _ensureAuthenticatedSession();
            await _registerDeviceSession(session.id);
          } catch (error) {
            debugPrint('staff session rebind failed: $error');
          }
        }());
      }
    } catch (error) {
      debugPrint('staff session restore failed: $error');
    }
  }

  Future<void> _persist(StaffSession? session) async {
    final prefs = await SharedPreferences.getInstance();
    if (session == null) {
      await prefs.remove(_staffSessionKey);
    } else {
      await prefs.setString(_staffSessionKey, jsonEncode(session.toJson()));
    }
  }

  Future<void> _clearLocalMemoryAndPrefs() async {
    state = null;
    await _persist(null);
  }

  Future<void> _registerDeviceSession(String staffId) async {
    try {
      final client = _ref.read(supabaseClientProvider);
      await client.rpc(
        'register_device_staff_session',
        params: {'p_staff_id': staffId},
      );
    } catch (error) {
      debugPrint('register_device_staff_session failed: $error');
    }
  }

  Future<void> _clearDeviceSession() async {
    try {
      final client = _ref.read(supabaseClientProvider);
      await client.rpc('clear_device_staff_session');
    } catch (error) {
      debugPrint('clear_device_staff_session failed: $error');
    }
  }

  /// Ensures the Supabase client is `authenticated` (never `anon`) so RLS
  /// on `orders` / `order_items` allows the dashboard after staff login.
  Future<void> _ensureAuthenticatedSession() async {
    final client = _ref.read(supabaseClientProvider);
    if (client.auth.currentSession != null) return;
    try {
      await client.auth.signInAnonymously();
    } on AuthException catch (error) {
      debugPrint('signInAnonymously failed: $error');
      throw const StaffLoginFailure(
        'تعذّر فتح جلسة الجهاز. فعّل Anonymous Sign-Ins من إعدادات Auth في Supabase ثم أعد المحاولة',
      );
    } catch (error) {
      debugPrint('signInAnonymously failed: $error');
      throw const StaffLoginFailure(
        'تعذّر فتح جلسة الجهاز المصادق عليها بعد تسجيل دخول الموظف',
      );
    }
    if (client.auth.currentSession == null) {
      throw const StaffLoginFailure(
        'تعذّر فتح جلسة الجهاز المصادق عليها بعد تسجيل دخول الموظف',
      );
    }
  }

  /// Verifies credentials via `staff_login` and opens the dashboard.
  ///
  /// Always clears any previous staff session from memory + localStorage
  /// before loading the new profile so a prior employee never leaks.
  Future<StaffSession> login({
    required String username,
    required String password,
  }) async {
    final client = _ref.read(supabaseClientProvider);

    // 1) Wipe previous shift actor first.
    await _clearDeviceSession();
    await _clearLocalMemoryAndPrefs();
    unawaited(_syncPushRole(null));

    try {
      final rows = await client.rpc(
        'staff_login',
        params: {
          'p_username': username.trim(),
          'p_password': password,
        },
      );
      final list = List<Map<String, dynamic>>.from(rows as List? ?? const []);
      if (list.isEmpty) {
        throw const StaffLoginFailure('اسم المستخدم أو كلمة المرور غير صحيحة');
      }
      final row = list.first;

      // 2) Standalone staff login must leave anon — open authenticated session.
      await _ensureAuthenticatedSession();

      final deviceUserId = client.auth.currentUser?.id;
      final session = StaffSession(
        id: '${row['id']}',
        name: '${row['name'] ?? ''}',
        role: '${row['role'] ?? ''}',
        username: '${row['username'] ?? username.trim()}',
        phone: row['phone']?.toString(),
        profileId: row['profile_id']?.toString(),
        email: row['email']?.toString(),
        deviceUserId: deviceUserId,
      );
      state = session;
      await _persist(session);
      // Bind this Auth user to the active staff shift for RLS.
      await _registerDeviceSession(session.id);
      unawaited(_syncPushRole(session));
      return session;
    } on StaffLoginFailure {
      rethrow;
    } on PostgrestException catch (error) {
      final text = '${error.message} ${error.details ?? ''} ${error.code ?? ''}';
      if (text.contains('account_disabled')) {
        throw const StaffLoginFailure(
          'هذا الحساب معطّل، تواصل مع الإدارة',
        );
      }
      if (text.contains('invalid_credentials')) {
        throw const StaffLoginFailure('اسم المستخدم أو كلمة المرور غير صحيحة');
      }
      if (text.contains('not_signed_in')) {
        throw const StaffLoginFailure(
          'سجّل الدخول بحساب التطبيق أولاً ثم افتح تسجيل دخول الموظفين',
        );
      }
      throw StaffLoginFailure(error.message);
    }
  }

  /// Ends the staff shift only (keeps the device Supabase Auth session).
  /// Use for «تبديل الموظف».
  Future<void> logout() => switchStaff();

  /// Alias: clear active staff + server device session, show staff login again.
  Future<void> switchStaff() async {
    await _clearDeviceSession();
    await _clearLocalMemoryAndPrefs();
    unawaited(_syncPushRole(null));
  }

  /// Full dual logout: staff shift + Supabase Auth. Use for «تسجيل الخروج».
  Future<void> logoutDevice() async {
    await switchStaff();
    try {
      await _ref.read(authControllerProvider.notifier).signOut();
    } catch (error) {
      debugPrint('device auth signOut failed: $error');
      try {
        await _ref.read(supabaseClientProvider).auth.signOut();
      } catch (_) {}
    }
  }

  Future<void> _syncPushRole(StaffSession? session) async {
    try {
      final client = _ref.read(supabaseClientProvider);
      final push = _ref.read(pushNotificationServiceProvider);
      final token = await push.getToken();
      if (token == null) return;
      final role = switch (session?.role) {
        'admin' => 'admin',
        'taker' => 'taker',
        'driver' => 'delivery',
        // Preparers still hear new-order alerts as takers when on shift.
        'preparer' => 'taker',
        _ => null,
      };
      await client.rpc('register_fcm_token', params: {
        'p_token': token,
        'p_platform': PushNotificationService.platformName,
        if (role != null) 'p_role': role,
      });
    } catch (error) {
      debugPrint('staff FCM role sync failed: $error');
    }
  }
}

class StaffLoginFailure implements Exception {
  const StaffLoginFailure(this.message);
  final String message;

  @override
  String toString() => message;
}
