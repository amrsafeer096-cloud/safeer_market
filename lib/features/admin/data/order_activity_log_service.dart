import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/backend/hub_backend.dart';
import '../../orders/domain/order_editability.dart';
import '../domain/staff_session.dart';
import '../domain/substitute_quantity.dart';

abstract final class OrderActivityType {
  static const itemAdded = 'item_added';
  static const itemCancelled = 'item_cancelled';
  static const itemSubstituted = 'item_substituted';
  static const substituteProposed = 'substitute_proposed';
  static const substituteRejected = 'substitute_rejected';
  static const qtyUpdated = 'qty_updated';
}

String activityRoleLabel(StaffSession? staff) => switch (staff?.role) {
      'admin' => 'أدمن',
      'taker' => 'متلقي',
      'preparer' => 'محضر',
      'driver' => 'طيار',
      final other => other ?? '',
    };

class OrderActivityEntry {
  const OrderActivityEntry({
    required this.actionType,
    required this.itemName,
    required this.details,
  });

  final String actionType;
  final String itemName;
  final String details;
}

class OrderActivityLog {
  const OrderActivityLog({
    required this.id,
    required this.actionType,
    required this.itemName,
    required this.details,
    required this.actorName,
    required this.actorRole,
    this.createdAt,
  });

  final String id;
  final String actionType;
  final String itemName;
  final String details;
  final String actorName;
  final String actorRole;
  final DateTime? createdAt;

  factory OrderActivityLog.fromRow(Map<String, dynamic> row) =>
      OrderActivityLog(
        id: '${row['id']}',
        actionType: '${row['action_type'] ?? ''}',
        itemName: '${row['item_name'] ?? ''}'.trim(),
        details: '${row['details'] ?? ''}'.trim(),
        actorName: '${row['actor_name'] ?? ''}'.trim(),
        actorRole: '${row['actor_role'] ?? ''}'.trim(),
        createdAt: DateTime.tryParse('${row['created_at'] ?? ''}')?.toLocal(),
      );
}

/// Bumped after every local write so open logs refetch.
final orderActivityRevision = ValueNotifier<int>(0);

/// Best-effort «سجل حركات الطلب» rows. Never fails the mutation itself.
Future<void> logOrderActivity(
  String orderId,
  List<OrderActivityEntry> entries, {
  StaffSession? staff,
}) async {
  if (entries.isEmpty) return;
  final actor = staff ?? ActiveStaff.current;
  if (actor == null) return;
  final name = actor.name.trim().isEmpty ? actor.username : actor.name.trim();
  final role = activityRoleLabel(actor);
  final base = DateTime.now().toUtc();
  final rows = [
    for (var i = 0; i < entries.length; i++)
      {
        'order_id': orderId,
        'action_type': entries[i].actionType,
        'item_name': entries[i].itemName,
        'details': entries[i].details,
        'actor_name': name,
        'actor_role': role,
        'created_at': base.add(Duration(milliseconds: i)).toIso8601String(),
      },
  ];
  final hub = HubApi.instance;
  Future<void> viaHub() async {
    for (final row in rows) {
      await hub.post('/api/order-activity-logs', row);
    }
  }

  try {
    if (hub.usable && hub.cloudKnownOffline) {
      await viaHub();
    } else {
      try {
        await Supabase.instance.client.from('order_activity_logs').insert(rows);
      } catch (error) {
        if (!hub.usable) rethrow;
        await viaHub();
      }
    }
  } catch (error) {
    debugPrint('order_activity_logs insert failed: $error');
  } finally {
    orderActivityRevision.value++;
  }
}

Future<List<OrderActivityLog>> fetchOrderActivity(String orderId) async {
  final hub = HubApi.instance;
  List<dynamic> rows = const [];
  try {
    if (hub.usable && hub.cloudKnownOffline) {
      rows = await hub.list('/api/orders/$orderId/activity');
    } else {
      try {
        rows = await _cloudActivity(orderId);
      } catch (_) {
        if (!hub.usable) rethrow;
        rows = await hub.list('/api/orders/$orderId/activity');
      }
    }
  } catch (error) {
    debugPrint('order_activity_logs fetch failed: $error');
    return const [];
  }
  final logs = [
    for (final row in rows)
      if (row is Map) OrderActivityLog.fromRow(Map<String, dynamic>.from(row)),
  ];
  logs.sort((a, b) =>
      (a.createdAt ?? DateTime(0)).compareTo(b.createdAt ?? DateTime(0)));
  return logs;
}

Future<List<dynamic>> _cloudActivity(String orderId) => Supabase.instance.client
    .from('order_activity_logs')
    .select()
    .eq('order_id', orderId)
    .order('created_at', ascending: true)
    .limit(300);

final orderActivityProvider = FutureProvider.autoDispose
    .family<List<OrderActivityLog>, ({String orderId, String stamp})>(
  (ref, key) {
    void bump() => ref.invalidateSelf();
    orderActivityRevision.addListener(bump);
    ref.onDispose(() => orderActivityRevision.removeListener(bump));
    return fetchOrderActivity(key.orderId);
  },
);

int _lineQty(OrderEditLine line) =>
    line.soldByWeight ? (line.weightInGrams ?? 0) : line.quantity;

/// Activity entries describing what an order edit changed.
List<OrderActivityEntry> diffOrderEdit(
  List<OrderEditLine> before,
  List<OrderEditLine> after,
) {
  final out = <OrderActivityEntry>[];
  final remaining = [...after];
  for (final old in before) {
    var idx = remaining.indexWhere((l) =>
        old.existingItemId != null && l.existingItemId == old.existingItemId);
    if (idx < 0) {
      idx = remaining.indexWhere(
          (l) => l.existingItemId == null && l.productId == old.productId);
    }
    final weighted = old.soldByWeight;
    if (idx < 0) {
      out.add(OrderActivityEntry(
        actionType: OrderActivityType.itemCancelled,
        itemName: old.productName,
        details:
            'إلغاء وحذف صنف (${formatItemQty(_lineQty(old), weighted: weighted)})',
      ));
      continue;
    }
    final now = remaining.removeAt(idx);
    if (now.productId != old.productId) {
      out.add(OrderActivityEntry(
        actionType: OrderActivityType.itemSubstituted,
        itemName: old.productName,
        details: 'تبديل (${old.productName}) ← '
            '${formatItemQty(_lineQty(now), weighted: now.soldByWeight)} × '
            '(${now.productName})',
      ));
      continue;
    }
    final a = _lineQty(old);
    final b = _lineQty(now);
    if (a != b) {
      out.add(OrderActivityEntry(
        actionType: OrderActivityType.qtyUpdated,
        itemName: old.productName,
        details: 'تعديل الكمية من ${formatItemQty(a, weighted: weighted)} '
            'إلى ${formatItemQty(b, weighted: now.soldByWeight)}',
      ));
    }
  }
  for (final line in remaining) {
    out.add(OrderActivityEntry(
      actionType: OrderActivityType.itemAdded,
      itemName: line.productName,
      details:
          'إضافة ${formatItemQty(_lineQty(line), weighted: line.soldByWeight)} '
          '— ${line.productName}',
    ));
  }
  return out;
}
