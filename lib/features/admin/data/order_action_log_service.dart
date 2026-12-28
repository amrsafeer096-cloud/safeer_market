import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/backend/hub_backend.dart';
import '../domain/staff_session.dart';

/// `order_action_logs.action_type` values.
abstract final class OrderActionType {
  static const changePreparer = 'change_preparer';
  static const switchOrder = 'switch_order';
  static const holdOrder = 'hold_order';
  static const resumeOrder = 'resume_order';
  static const undoOrder = 'undo_order';
  static const editAddress = 'edit_address';
  static const rejectSubstitute = 'reject_substitute';

  static String label(String type) => switch (type) {
        changePreparer => 'تغيير المحضر',
        switchOrder => 'تبديل الأوردر',
        holdOrder => 'تعليق الأوردر',
        resumeOrder => 'استكمال / فك تعليق',
        undoOrder => 'تراجع من متلقي الطلبات',
        editAddress => 'تعديل عنوان العميل',
        rejectSubstitute => 'رفض البديل والإبقاء على الصنف الأصلي',
        _ => type,
      };
}

/// One row of `public.order_action_logs`.
class OrderActionLog {
  const OrderActionLog({
    required this.id,
    required this.orderId,
    required this.actionType,
    required this.actorName,
    this.actorRole,
    this.actorStaffId,
    this.previousValue,
    this.newValue,
    this.reason,
    this.createdAt,
  });

  final String id;
  final String orderId;
  final String actionType;
  final String actorName;
  final String? actorRole;
  final String? actorStaffId;
  final String? previousValue;
  final String? newValue;
  final String? reason;
  final DateTime? createdAt;

  static String? _text(Object? value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }

  factory OrderActionLog.fromRow(Map<String, dynamic> row) => OrderActionLog(
        id: '${row['id']}',
        orderId: '${row['order_id']}',
        actionType: '${row['action_type'] ?? ''}',
        actorName: _text(row['actor_name']) ?? '—',
        actorRole: _text(row['actor_role']),
        actorStaffId: _text(row['actor_staff_id']),
        previousValue: _text(row['previous_value']),
        newValue: _text(row['new_value']),
        reason: _text(row['reason']),
        createdAt:
            DateTime.tryParse('${row['created_at'] ?? ''}')?.toLocal(),
      );
}

/// Best-effort audit row. Never blocks or fails the order action itself.
Future<void> logOrderAction(
  SupabaseClient client, {
  required String orderId,
  required String actionType,
  required StaffSession? staff,
  String? previousValue,
  String? newValue,
  String? reason,
}) async {
  final row = {
    'order_id': orderId,
    'action_type': actionType,
    'actor_name': (staff?.name.trim().isNotEmpty ?? false)
        ? staff!.name.trim()
        : 'غير معروف',
    'actor_role': staff?.role,
    'actor_staff_id': staff?.id,
    'previous_value': previousValue,
    'new_value': newValue,
    'reason': (reason == null || reason.trim().isEmpty) ? null : reason,
  };
  final hub = HubApi.instance;
  if (hub.usable && hub.cloudKnownOffline) {
    try {
      await hub.post('/api/order-action-logs', row);
    } catch (error) {
      debugPrint('hub order_action_logs insert failed: $error');
    }
    return;
  }
  try {
    await client.from('order_action_logs').insert(row);
  } catch (error) {
    if (hub.usable && looksLikeNetworkError(error)) {
      try {
        await hub.post('/api/order-action-logs', row);
        return;
      } catch (_) {}
    }
    debugPrint('order_action_logs insert failed: $error');
  }
}

/// Newest-first history of one order. [stamp] changes whenever the order's
/// attribution columns change, so the list refetches with the live order.
final orderActionLogsProvider = FutureProvider.autoDispose
    .family<List<OrderActionLog>, ({String orderId, String stamp})>(
        (ref, key) async {
  final hub = HubApi.instance;
  List<dynamic> rows;
  if (hub.usable && hub.cloudKnownOffline) {
    rows = await hub.list('/api/orders/${key.orderId}/logs');
  } else {
    try {
      rows = await Supabase.instance.client
          .from('order_action_logs')
          .select()
          .eq('order_id', key.orderId)
          .order('created_at', ascending: false)
          .limit(100);
    } catch (error) {
      if (!hub.usable || !looksLikeNetworkError(error)) rethrow;
      rows = await hub.list('/api/orders/${key.orderId}/logs');
    }
  }
  return [
    for (final row in rows) OrderActionLog.fromRow(Map<String, dynamic>.from(row)),
  ];
});

/// New log rows as they are inserted (manager alerts).
final orderActionAlertsProvider =
    StreamProvider.autoDispose<OrderActionLog>((ref) {
  final SupabaseClient client;
  try {
    client = Supabase.instance.client;
  } catch (_) {
    return const Stream.empty();
  }
  final controller = StreamController<OrderActionLog>();
  final channel = client
      .channel('order-action-logs-${DateTime.now().microsecondsSinceEpoch}')
      .onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'order_action_logs',
        callback: (payload) {
          if (payload.newRecord.isEmpty) return;
          controller.add(OrderActionLog.fromRow(payload.newRecord));
        },
      )
      .subscribe();
  ref.onDispose(() {
    unawaited(client.removeChannel(channel));
    unawaited(controller.close());
  });
  return controller.stream;
});
