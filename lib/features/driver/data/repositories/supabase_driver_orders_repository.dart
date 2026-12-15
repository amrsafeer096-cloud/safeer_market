import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/l10n/l10n.dart';
import '../../../../core/notifications/order_push_dispatcher.dart';
import '../../../orders/domain/delivery_instructions.dart';
import '../../domain/entities/driver_order.dart';
import '../../domain/repositories/driver_orders_repository.dart';

/// Optional active-shift identity so driver attribution never falls back to a
/// stale `auth.currentUser` left by a previous employee on a shared device.
class ActiveDriverIdentity {
  const ActiveDriverIdentity({
    this.profileId,
    this.name,
    this.phone,
  });

  /// Linked `profiles.id` / Auth user id for the active staff driver.
  final String? profileId;
  final String? name;
  final String? phone;

  bool get hasProfileId =>
      profileId != null && profileId!.trim().isNotEmpty;

  bool get hasName => name != null && name!.trim().isNotEmpty;
}

class SupabaseDriverOrdersRepository implements DriverOrdersRepository {
  const SupabaseDriverOrdersRepository(
    this._client, {
    this.activeStaff,
  });

  static const _columns = 'id, created_at, status, total_amount, delivery_fee, '
      'address_details, delivery_instructions, payment_method, '
      'delivery_latitude, '
      'delivery_longitude, profiles!user_id(full_name, phone)';

  final SupabaseClient _client;
  final ActiveDriverIdentity? activeStaff;

  /// Prefer the active staff's linked profile; only then the device Auth user.
  String get _driverId {
    final staffId = activeStaff?.profileId?.trim();
    if (staffId != null && staffId.isNotEmpty) return staffId;
    final user = _client.auth.currentUser;
    if (user == null) throw DriverFailure(L10n.current.pleaseSignInFirst);
    return user.id;
  }

  String? get _staffName {
    final name = activeStaff?.name?.trim();
    return name == null || name.isEmpty ? null : name;
  }

  String? get _staffPhone {
    final phone = activeStaff?.phone?.trim();
    return phone == null || phone.isEmpty ? null : phone;
  }

  @override
  Future<List<DriverOrder>> fetchAvailableOrders() async {
    final rows = await _client
        .from('orders')
        .select(_columns)
        .eq('status', 'ready_for_delivery')
        .isFilter('driver_id', null)
        .order('created_at');
    return rows.map(_toOrder).toList();
  }

  @override
  Future<List<DriverOrder>> fetchMyDeliveries() async {
    // Prefer linked staff profile_id; otherwise match by active staff name so
    // a previous email login never leaks another driver's orders.
    final staffName = _staffName;
    final List<dynamic> rows;
    if (activeStaff?.hasProfileId == true) {
      rows = await _client
          .from('orders')
          .select(_columns)
          .eq('driver_id', _driverId)
          .eq('status', 'out_for_delivery')
          .order('created_at');
    } else if (staffName != null) {
      rows = await _client
          .from('orders')
          .select(_columns)
          .eq('driver_name', staffName)
          .eq('status', 'out_for_delivery')
          .order('created_at');
    } else {
      rows = await _client
          .from('orders')
          .select(_columns)
          .eq('driver_id', _driverId)
          .eq('status', 'out_for_delivery')
          .order('created_at');
    }
    return rows.map((row) => _toOrder(Map<String, dynamic>.from(row as Map))).toList();
  }

  @override
  Future<void> acceptOrder(String orderId) async {
    try {
      final driverId = _driverId;
      // Prefer ActiveStaffSession name/phone; fall back to linked profile row.
      var name = _staffName;
      var phone = _staffPhone;
      if (name == null || phone == null) {
        final profile = await _client
            .from('profiles')
            .select('full_name, phone')
            .eq('id', driverId)
            .maybeSingle();
        name ??= profile?['full_name']?.toString().trim();
        phone ??= profile?['phone']?.toString().trim();
      }

      final updated = await _client
          .from('orders')
          .update({
            'status': 'out_for_delivery',
            'driver_id': driverId,
            'picked_up_at': DateTime.now().toUtc().toIso8601String(),
            if (name != null && name.isNotEmpty) 'driver_name': name,
            if (phone != null && phone.isNotEmpty) 'driver_phone': phone,
          })
          .eq('id', orderId)
          .eq('status', 'ready_for_delivery')
          .isFilter('driver_id', null)
          .select('id');
      if (updated.isEmpty) {
        throw DriverFailure(L10n.current.driverOrderTakenByAnother);
      }
      unawaited(
        OrderPushDispatcher(_client).notifyStatusChanged(
          orderId,
          previousStatus: 'ready_for_delivery',
        ),
      );
    } on PostgrestException catch (error) {
      throw DriverFailure(L10n.current.driverAcceptOrderFailed(error.message));
    }
  }

  @override
  Future<void> markDelivered(String orderId) async {
    try {
      final staffName = _staffName;
      late final List<dynamic> updated;
      if (activeStaff?.hasProfileId == true) {
        updated = await _client
            .from('orders')
            .update({'status': 'delivered'})
            .eq('id', orderId)
            .eq('driver_id', _driverId)
            .select('id');
      } else if (staffName != null) {
        updated = await _client
            .from('orders')
            .update({'status': 'delivered'})
            .eq('id', orderId)
            .eq('driver_name', staffName)
            .select('id');
      } else {
        updated = await _client
            .from('orders')
            .update({'status': 'delivered'})
            .eq('id', orderId)
            .eq('driver_id', _driverId)
            .select('id');
      }
      if (updated.isEmpty) {
        throw DriverFailure(L10n.current.noPermissionToEditOrder);
      }
      unawaited(
        OrderPushDispatcher(_client).notifyStatusChanged(
          orderId,
          previousStatus: 'out_for_delivery',
        ),
      );
    } on PostgrestException catch (error) {
      throw DriverFailure(L10n.current.orderUpdateFailed(error.message));
    }
  }

  @override
  Future<void> updateDriverLocation(
    String orderId, {
    required double latitude,
    required double longitude,
  }) async {
    final List<Map<String, dynamic>> updated;
    try {
      // `select` returns the changed rows; without it an update that row
      // level security filters out "succeeds" while changing nothing.
      updated = await _client
          .from('orders')
          .update({'driver_lat': latitude, 'driver_lng': longitude})
          .eq('id', orderId)
          .select(
            'id, delivery_latitude, delivery_longitude, arriving_soon_notified',
          );
    } on PostgrestException catch (error) {
      throw DriverFailure(
        L10n.current.driverLocationSendFailed(
          error.message,
          '${error.code}',
        ),
      );
    }
    if (updated.isEmpty) {
      throw DriverFailure(L10n.current.driverLocationSendNotAssigned);
    }
    final row = updated.first;
    unawaited(
      OrderPushDispatcher(_client).maybeNotifyArrivingSoon(
        orderId: orderId,
        driverLat: latitude,
        driverLng: longitude,
        deliveryLat: _toDouble(row['delivery_latitude']),
        deliveryLng: _toDouble(row['delivery_longitude']),
        alreadyNotified: row['arriving_soon_notified'] == true,
      ),
    );
  }

  static DriverOrder _toOrder(Map<String, dynamic> row) {
    final profile = switch (row['profiles']) {
      final Map<String, dynamic> map => map,
      [final Map<String, dynamic> first, ...] => first,
      _ => null,
    };
    return DriverOrder(
      id: row['id'].toString(),
      createdAt: DateTime.parse(row['created_at'] as String).toLocal(),
      status: (row['status'] ?? 'pending').toString(),
      totalAmount: _toDouble(row['total_amount']) ?? 0,
      deliveryFee: _toDouble(row['delivery_fee']) ?? 0,
      customerName: _text(profile?['full_name']),
      customerPhone: _text(profile?['phone']),
      addressDetails: _text(row['address_details']),
      paymentMethod: _text(row['payment_method']),
      deliveryInstructions:
          DeliveryInstructions.parse(row['delivery_instructions']),
      latitude: _toDouble(row['delivery_latitude']),
      longitude: _toDouble(row['delivery_longitude']),
    );
  }

  static double? _toDouble(Object? value) => switch (value) {
        final num number => number.toDouble(),
        final String text => double.tryParse(text),
        _ => null,
      };

  static String? _text(Object? value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }
}
