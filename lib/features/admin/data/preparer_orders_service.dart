import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/backend/hub_backend.dart';
import '../domain/business_day.dart';
import '../domain/entities/admin_order.dart';
import '../presentation/providers/admin_providers.dart';
import '../presentation/providers/staff_session_providers.dart';
import '../domain/entities/order_status.dart';
import '../domain/staff_session.dart';

enum MyOrdersStatus {
  all('الكل'),
  preparing('جاري التحضير'),
  delivery('جاهز / توصيل'),
  completed('مكتمل'),
  cancelled('ملغي');

  const MyOrdersStatus(this.label);
  final String label;
}

enum MyOrdersPeriod {
  today('اليوم'),
  yesterday('أمس'),
  week('آخر 7 أيام'),
  all('كل التواريخ'),
  custom('تاريخ محدد');

  const MyOrdersPeriod(this.label);
  final String label;
}

typedef MyOrdersRange = ({DateTime? from, DateTime? to});

MyOrdersRange myOrdersRange(
  MyOrdersPeriod period, {
  DateTime? custom,
  DateTime? now,
}) {
  final today = BusinessDay.start(now);
  DateTime shift(int days) =>
      DateTime(today.year, today.month, today.day + days, today.hour);
  return switch (period) {
    MyOrdersPeriod.today => (from: today, to: null),
    MyOrdersPeriod.yesterday => (from: shift(-1), to: today),
    MyOrdersPeriod.week => (from: shift(-6), to: null),
    MyOrdersPeriod.all => (from: null, to: null),
    MyOrdersPeriod.custom => () {
        final d = custom ?? today;
        return (
          from: DateTime(d.year, d.month, d.day, BusinessDay.resetHour),
          to: DateTime(d.year, d.month, d.day + 1, BusinessDay.resetHour),
        );
      }(),
  };
}

String _clean(Object? v) => '${v ?? ''}'.trim();

/// Strict ownership: the assigned preparer name must be this preparer's.
bool orderBelongsToPreparer(Map<String, dynamic> order, StaffSession staff) {
  final me = staff.name.trim();
  if (me.isEmpty) return false;
  final assigned = _clean(order['preparer_name']);
  if (assigned.isNotEmpty) return assigned == me;
  final status = OrderStatus.normalize('${order['status'] ?? ''}');
  return status == OrderStatus.cancelled.value &&
      _clean(order['cancelled_preparer_name']) == me;
}

MyOrdersStatus myOrderStatusOf(Map<String, dynamic> order) {
  final status = OrderStatus.normalize('${order['status'] ?? ''}');
  return switch (status) {
    'delivered' || 'completed' => MyOrdersStatus.completed,
    'cancelled' || 'canceled' => MyOrdersStatus.cancelled,
    'ready_for_delivery' || 'out_for_delivery' => MyOrdersStatus.delivery,
    _ => order['prep_completed_at'] != null
        ? MyOrdersStatus.delivery
        : MyOrdersStatus.preparing,
  };
}

bool myOrderIsClosed(Map<String, dynamic> order) {
  final s = myOrderStatusOf(order);
  return s == MyOrdersStatus.completed || s == MyOrdersStatus.cancelled;
}

bool inMyOrdersRange(Map<String, dynamic> order, MyOrdersRange range) {
  final at = DateTime.tryParse('${order['created_at'] ?? ''}');
  if (at == null) return false;
  if (range.from != null && at.isBefore(range.from!)) return false;
  if (range.to != null && !at.isBefore(range.to!)) return false;
  return true;
}

Future<List<Map<String, dynamic>>> fetchPreparerOrders(
  StaffSession staff,
  MyOrdersRange range,
) async {
  final name = staff.name.trim();
  if (name.isEmpty) return const [];
  final from = range.from?.toUtc().toIso8601String();
  final to = range.to?.toUtc().toIso8601String();
  final hub = HubApi.instance;

  Future<List<Map<String, dynamic>>> viaHub() => hub.list(
        '/api/preparer/orders',
        query: {
          if (from != null) 'since': from,
          if (to != null) 'until': to,
          'limit': '1000',
        },
      );

  List<Map<String, dynamic>> rows;
  if (hub.usable && hub.cloudKnownOffline) {
    rows = await viaHub();
  } else {
    try {
      final client = Supabase.instance.client;
      Future<List<Map<String, dynamic>>> by(String column) async {
        var q = client
            .from('orders')
            .select('*, order_items(count)')
            .eq(column, name);
        if (from != null) q = q.gte('created_at', from);
        if (to != null) q = q.lt('created_at', to);
        return List<Map<String, dynamic>>.from(
          await q.order('created_at', ascending: false).limit(1000),
        );
      }

      rows = await by('preparer_name');
      try {
        final seen = {for (final r in rows) '${r['id']}'};
        for (final r in await by('cancelled_preparer_name')) {
          if (seen.add('${r['id']}')) rows.add(r);
        }
      } on PostgrestException catch (_) {
        // Column not migrated yet.
      }
    } catch (_) {
      if (!hub.usable) rethrow;
      rows = await viaHub();
    }
  }
  return [
    for (final r in rows)
      if (orderBelongsToPreparer(r, staff) && inMyOrdersRange(r, range)) r,
  ]..sort((a, b) => '${b['created_at']}'.compareTo('${a['created_at']}'));
}

final preparerOrdersLoaderProvider = Provider<
    Future<List<Map<String, dynamic>>> Function(StaffSession, MyOrdersRange)>(
  (ref) => fetchPreparerOrders,
);

final preparerOrdersProvider = FutureProvider.autoDispose.family<
    List<Map<String, dynamic>>, ({String staffId, MyOrdersRange range})>(
  (ref, key) async {
    final staff = ref.read(staffSessionProvider);
    if (staff == null || staff.id != key.staffId) return const [];
    return ref.watch(preparerOrdersLoaderProvider)(staff, key.range);
  },
);

final myOrdersCustomersProvider = FutureProvider.autoDispose
    .family<Map<String, OrderCustomer>, String>((ref, ids) async {
  try {
    return await ref
        .watch(adminOrdersRepositoryProvider)
        .fetchCustomers(ids.split(','));
  } catch (_) {
    return const {};
  }
});

/// Whether the preparer's «طلباتي» view replaces the shared orders list.
final myOrdersOpenProvider = StateProvider<bool>((ref) => false);

/// Kept outside the view so filters survive opening an order on mobile.
final myOrdersStatusProvider =
    StateProvider<MyOrdersStatus>((ref) => MyOrdersStatus.all);
final myOrdersPeriodProvider =
    StateProvider<({MyOrdersPeriod period, DateTime? custom})>(
  (ref) => (period: MyOrdersPeriod.today, custom: null),
);

/// An order opened from «طلباتي» that may be outside today's live list.
final myOrdersOpenedProvider =
    StateProvider<Map<String, dynamic>?>((ref) => null);
