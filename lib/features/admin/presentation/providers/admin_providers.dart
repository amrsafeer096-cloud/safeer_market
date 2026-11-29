import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/network/supabase_providers.dart';
import '../../../orders/presentation/providers/orders_providers.dart';
import '../../data/repositories/supabase_admin_orders_repository.dart';
import '../../domain/entities/admin_order.dart';
import '../../domain/entities/order_status.dart';
import '../../domain/order_rating.dart';
import '../../domain/repositories/admin_orders_repository.dart';

final adminOrdersRepositoryProvider = Provider<AdminOrdersRepository>((ref) {
  return SupabaseAdminOrdersRepository(ref.watch(supabaseClientProvider));
});

/// Live average `prep_score_pct` for the logged-in preparer (last 200 scored
/// orders). Null when no scores yet / not a preparer.
final preparerOverallScoreProvider =
    StreamProvider.autoDispose.family<double?, String>((ref, preparerName) {
  final name = preparerName.trim();
  if (name.isEmpty) return Stream.value(null);

  final client = ref.watch(supabaseClientProvider);
  final controller = StreamController<double?>.broadcast();
  var closed = false;

  Future<void> push() async {
    try {
      final rows = await client
          .from('orders')
          .select('prep_score_pct')
          .eq('preparer_name', name)
          .not('prep_score_pct', 'is', null)
          .order('prep_completed_at', ascending: false)
          .limit(200);
      final scores = <double>[
        for (final row in List<Map<String, dynamic>>.from(rows as List))
          if (row['prep_score_pct'] case final num n) n.toDouble(),
      ];
      if (closed || controller.isClosed) return;
      if (scores.isEmpty) {
        controller.add(null);
      } else {
        final avg = scores.reduce((a, b) => a + b) / scores.length;
        controller.add(double.parse(avg.toStringAsFixed(1)));
      }
    } catch (error) {
      debugPrint('preparerOverallScoreProvider failed: $error');
      if (!closed && !controller.isClosed) controller.add(null);
    }
  }

  unawaited(push());
  final poll = Timer.periodic(const Duration(seconds: 20), (_) => push());
  final channel = client.channel('preparer-score-$name');
  channel
      .onPostgresChanges(
        event: PostgresChangeEvent.update,
        schema: 'public',
        table: 'orders',
        callback: (_) => push(),
      )
      .subscribe();

  ref.onDispose(() {
    closed = true;
    poll.cancel();
    unawaited(client.removeChannel(channel));
    unawaited(controller.close());
  });

  return controller.stream;
});

final adminOrdersProvider = FutureProvider.autoDispose<List<AdminOrder>>((ref) {
  return ref.watch(adminOrdersRepositoryProvider).fetchAllOrders();
});

final adminOrderProvider =
    FutureProvider.autoDispose.family<AdminOrder?, String>((ref, orderId) {
  return ref.watch(adminOrdersRepositoryProvider).fetchOrder(orderId);
});

/// Live order lines for the Admin «حالة الطلب» detail pane.
///
/// HTTP fetch first, then Realtime on `order_items` (and parent `orders`
/// edits that may replace lines) so preparer checkmarks, adds, removes,
/// and substitutes appear instantly for Admin/Taker viewers.
final adminOrderItemsProvider = StreamProvider.autoDispose
    .family<List<AdminOrderItem>, String>((ref, orderId) {
  final client = ref.watch(supabaseClientProvider);
  final repo = ref.watch(adminOrdersRepositoryProvider);
  final controller =
      StreamController<List<AdminOrderItem>>.broadcast();
  var closed = false;

  Future<void> push() async {
    try {
      final items = await repo.fetchOrderItems(orderId);
      if (!closed && !controller.isClosed) controller.add(items);
    } catch (error, stack) {
      debugPrint('adminOrderItemsProvider($orderId) fetch failed: $error');
      if (!closed && !controller.isClosed) {
        controller.addError(error, stack);
      }
    }
  }

  unawaited(push());
  final poll = Timer.periodic(const Duration(seconds: 20), (_) => push());

  final channel = client.channel('admin-order-items-$orderId');
  channel
      .onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'order_items',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'order_id',
          value: orderId,
        ),
        callback: (_) => push(),
      )
      .onPostgresChanges(
        event: PostgresChangeEvent.update,
        schema: 'public',
        table: 'orders',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'id',
          value: orderId,
        ),
        callback: (_) => push(),
      )
      .subscribe();

  ref.onDispose(() {
    closed = true;
    poll.cancel();
    unawaited(client.removeChannel(channel));
    unawaited(controller.close());
  });

  return controller.stream;
});

/// Customer rating for one order, if submitted. Null when not rated yet.
final adminOrderRatingProvider =
    FutureProvider.autoDispose.family<OrderRating?, String>((ref, orderId) async {
  final client = ref.watch(supabaseClientProvider);
  final rows = await client
      .from('order_ratings')
      .select(
        'id, order_id, delivery_rating, product_rating, comment, created_at',
      )
      .eq('order_id', orderId)
      .limit(1);
  final list = List<Map<String, dynamic>>.from(rows);
  if (list.isEmpty) return null;
  return OrderRating.fromRow(list.first);
});

/// Null on the list screen's "all" filter.
final adminStatusFilterProvider =
    StateProvider.autoDispose<OrderStatus?>((ref) => null);

Future<void> updateAdminOrderStatus(
  WidgetRef ref,
  String orderId,
  OrderStatus status,
) async {
  await ref.read(adminOrdersRepositoryProvider).updateStatus(orderId, status);
  ref
    ..invalidate(adminOrderProvider(orderId))
    ..invalidate(adminOrdersProvider)
    ..invalidate(myOrdersProvider);
}
