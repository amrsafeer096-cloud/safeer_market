import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/daily_order_number.dart';
import '../domain/order_rating.dart';
import '../domain/reports.dart';
import 'order_search_service.dart';

/// Reads the rows a report is built from.
abstract class ReportDataSource {
  /// Newest orders matching [filters] (already limited to the filters that
  /// apply to the report).
  Future<List<Map<String, dynamic>>> orders(ReportFilters filters);

  /// `order_items` rows (with their product) of [orderIds].
  Future<List<Map<String, dynamic>>> orderItems(List<String> orderIds);

  /// Customer ratings in the date window, newest first (joined to orders).
  Future<List<OrderRating>> orderRatings(ReportFilters filters);
}

class SupabaseReportDataSource implements ReportDataSource {
  const SupabaseReportDataSource(this._client);

  static const maxOrders = 5000;
  static const _chunk = 150;

  final SupabaseClient _client;

  @override
  Future<List<Map<String, dynamic>>> orders(ReportFilters filters) async {
    var request = _client
        .from('orders')
        // `order_items(count)` = the order's item lines, which decide its
        // allowed prep time (10 min + 2 per item, max 45).
        .select('*, order_items(count)')
        .gte('created_at', filters.start.toUtc().toIso8601String())
        .lt('created_at', filters.endExclusive.toUtc().toIso8601String());

    final receiver = filters.receiver.trim();
    if (receiver.isNotEmpty) {
      request = request.ilike('taker_name', '%$receiver%');
    }
    if ((filters.preparer ?? '').isNotEmpty) {
      request = request.eq('preparer_name', filters.preparer!);
    }
    if ((filters.driver ?? '').isNotEmpty) {
      request = request.eq('driver_name', filters.driver!);
    }
    if ((filters.status ?? '').isNotEmpty) {
      request =
          request.inFilter('status', orderStatusSpellings(filters.status!));
    }
    switch (filters.orderSource) {
      case ReportOrderSource.all:
        break;
      case ReportOrderSource.phone:
        request = request.eq('order_source', 'phone');
      case ReportOrderSource.external:
        request = request.eq('order_source', 'external');
      case ReportOrderSource.app:
        // App / online / null (legacy rows without order_source).
        request = request.or(
          'order_source.is.null,order_source.not.in.(phone,external)',
        );
    }

    final rows =
        await request.order('created_at', ascending: false).limit(maxOrders);
    return List<Map<String, dynamic>>.from(rows);
  }

  @override
  Future<List<Map<String, dynamic>>> orderItems(List<String> orderIds) async {
    final result = <Map<String, dynamic>>[];
    for (var i = 0; i < orderIds.length; i += _chunk) {
      final ids = orderIds.sublist(
          i, i + _chunk > orderIds.length ? orderIds.length : i + _chunk);
      final rows = await _client
          .from('order_items')
          .select(
              'order_id, product_id, quantity, price_at_time, weight_in_grams, products(name, barcode)')
          .inFilter('order_id', ids);
      result.addAll(List<Map<String, dynamic>>.from(rows));
    }
    return result;
  }

  @override
  Future<List<OrderRating>> orderRatings(ReportFilters filters) async {
    final rows = await _client
        .from('order_ratings')
        .select(
          'id, order_id, delivery_rating, product_rating, comment, created_at, '
          'orders(id, customer_name, driver_name)',
        )
        .gte('created_at', filters.start.toUtc().toIso8601String())
        .lt('created_at', filters.endExclusive.toUtc().toIso8601String())
        .order('created_at', ascending: false)
        .limit(maxOrders);
    return [
      for (final row in List<Map<String, dynamic>>.from(rows))
        if (OrderRating.fromRow(row) case final rating?) rating,
    ];
  }
}

/// Remembers the order rows read while a report is generated.
class RecordingReportDataSource implements ReportDataSource {
  RecordingReportDataSource(this._inner);

  final ReportDataSource _inner;
  final Map<String, Map<String, dynamic>> seen = {};

  @override
  Future<List<Map<String, dynamic>>> orders(ReportFilters filters) async {
    final rows = await _inner.orders(filters);
    for (final row in rows) {
      seen.putIfAbsent('${row['id']}', () => row);
    }
    return rows;
  }

  @override
  Future<List<Map<String, dynamic>>> orderItems(List<String> orderIds) =>
      _inner.orderItems(orderIds);

  @override
  Future<List<OrderRating>> orderRatings(ReportFilters filters) =>
      _inner.orderRatings(filters);
}

/// Runs [kind] over [filters]: reads the orders (and, for the items report,
/// their lines) and builds the table.
Future<ReportTable> generateReport(
  ReportDataSource source,
  ReportKind kind,
  ReportFilters filters, {
  Money? money,
  DateTime? now,
  bool lowRatingsOnly = false,
}) async {
  if (kind == ReportKind.customerRatings) {
    final ratings =
        await source.orderRatings(filters.limitedTo(kind.filters));
    return buildCustomerRatingsReport(ratings, lowOnly: lowRatingsOnly);
  }
  final orders = await source.orders(filters.limitedTo(kind.filters));
  if (orders.any((order) => storedDailyOrderNumber(order) == null)) {
    final dayOrders = await source.orders(
      ReportFilters(from: filters.from, to: filters.to),
    );
    fillMissingDailyOrderNumbers(dayOrders);
    final numbers = {
      for (final order in dayOrders)
        '${order['id']}': order['daily_order_number'],
    };
    for (final order in orders) {
      order['daily_order_number'] ??= numbers['${order['id']}'];
    }
  }
  final items = kind == ReportKind.deliveryItems
      ? await source.orderItems([for (final o in orders) '${o['id']}'])
      : const <Map<String, dynamic>>[];
  return buildReport(kind, orders, items: items, money: money, now: now);
}