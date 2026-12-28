import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/backend/hub_backend.dart';
import '../../../../core/l10n/l10n.dart';
import '../../../../core/notifications/order_push_dispatcher.dart';
import '../../domain/entities/admin_order.dart';
import '../../domain/entities/order_status.dart';
import '../../domain/repositories/admin_orders_repository.dart';

class SupabaseAdminOrdersRepository implements AdminOrdersRepository {
  const SupabaseAdminOrdersRepository(this._client);

  static const _orderColumns = '*, profiles!user_id(full_name, phone)';

  final SupabaseClient _client;

  /// Active pipeline statuses + last 48h (capped). Never loads the full table.
  static const _dashboardActiveStatuses = [
    'pending',
    'preparing',
    'ready_for_delivery',
    'out_for_delivery',
    'processing',
    'new',
  ];

  static const _dashboardRecentHours = 48;
  static const _dashboardLimit = 100;

  @override
  Future<List<AdminOrder>> fetchAllOrders() async {
    final cutoff = DateTime.now()
        .toUtc()
        .subtract(const Duration(hours: _dashboardRecentHours))
        .toIso8601String();
    final statusCsv = _dashboardActiveStatuses.join(',');
    final rows = await _client
        .from('orders')
        .select(_orderColumns)
        .or('status.in.($statusCsv),created_at.gte.$cutoff')
        .order('created_at', ascending: false)
        .limit(_dashboardLimit);
    return rows.map(_toOrder).toList();
  }

  @override
  Future<AdminOrder?> fetchOrder(String orderId) async {
    final row = await _client
        .from('orders')
        .select(_orderColumns)
        .eq('id', orderId)
        .maybeSingle();
    return row == null ? null : _toOrder(row);
  }

  @override
  Future<List<AdminOrderItem>> fetchOrderItems(String orderId) async {
    const withPrepared =
        'id, product_id, quantity, price_at_time, weight_in_grams, notes, '
        'is_prepared, created_at, '
        'products(name, image_url, barcode, pos_item_ean, unit, pieces, price, '
        'discount_price, is_weight_based, stock_quantity)';
    const withoutPrepared =
        'id, product_id, quantity, price_at_time, weight_in_grams, notes, '
        'products(name, image_url, barcode, pos_item_ean, unit, pieces, price, '
        'discount_price, is_weight_based, stock_quantity)';

    final hub = HubApi.instance;
    List<dynamic> rows;
    if (hub.usable && hub.cloudKnownOffline) {
      rows = await hub.list('/api/orders/$orderId/items');
    } else {
      try {
        try {
          rows = await _client
              .from('order_items')
              .select(withPrepared)
              .eq('order_id', orderId)
              .order('created_at')
              .order('id');
        } on PostgrestException catch (error) {
          final msg = error.message.toLowerCase();
          if (!msg.contains('is_prepared')) rethrow;
          rows = await _client
              .from('order_items')
              .select(withoutPrepared)
              .eq('order_id', orderId)
              .order('created_at')
              .order('id');
        }
        // Hub-created order not uploaded yet: its lines live on the hub only.
        if (rows.isEmpty && hub.usable) {
          rows = await hub.list('/api/orders/$orderId/items');
        }
      } catch (error) {
        if (!hub.usable || !looksLikeNetworkError(error)) rethrow;
        rows = await hub.list('/api/orders/$orderId/items');
      }
    }

    final items = <AdminOrderItem>[];
    final missingStockIds = <String>{};
    final missingStockBarcodes = <String>{};

    for (final row in rows) {
      final product = _single(row['products']);
      final imageUrl = (product?['image_url'] as String?)?.trim();
      final barcode = _text(product?['barcode']);
      final itemCode = _text(product?['pos_item_ean']);
      final productId = _text(row['product_id']);
      final weight = switch (row['weight_in_grams']) {
        final num grams when grams > 0 => grams.toInt(),
        final String text => int.tryParse(text),
        _ => null,
      };
      final positiveWeight = weight != null && weight > 0 ? weight : null;
      final unit = _text(product?['unit']);
      final piecesRaw = switch (product?['pieces']) {
        final num n => n.toInt(),
        final String t => int.tryParse(t.trim()),
        _ => 1,
      };
      final pieces = (piecesRaw == null || piecesRaw < 1) ? 1 : piecesRaw;
      final weightBased = pieces <= 1 &&
          (product?['is_weight_based'] == true ||
              positiveWeight != null ||
              _unitLooksWeighted(unit));
      num? stock = switch (product?['stock_quantity']) {
        final num n => n,
        final String t => num.tryParse(t),
        _ => null,
      };
      if (stock == null) {
        if (productId != null) missingStockIds.add(productId);
        if (barcode != null && barcode.isNotEmpty) {
          missingStockBarcodes.add(barcode);
        }
      }
      final shelf = switch (product?['price']) {
        final num n => n.toDouble(),
        final String t => double.tryParse(t),
        _ => null,
      };
      items.add(AdminOrderItem(
        id: row['id'].toString(),
        productId: productId,
        productName: (product?['name'] as String?)?.trim() ??
            L10n.current.deletedProduct,
        barcode: barcode,
        itemCode: itemCode,
        imageUrl: imageUrl == null || imageUrl.isEmpty ? null : imageUrl,
        unit: unit,
        pieces: pieces,
        listPrice: (shelf != null && shelf > 0) ? shelf : null,
        quantity: _toNum(row['quantity']).toInt(),
        price: _toNum(row['price_at_time']).toDouble(),
        // Never keep 0 grams — non-weighted lines show quantity + unit.
        weightInGrams: positiveWeight,
        notes: _text(row['notes']),
        isWeightBased: weightBased && positiveWeight != null,
        stockQuantity: stock,
        isPrepared: row['is_prepared'] == true,
        createdAt: row['created_at']?.toString(),
      ));
    }

    // One batch fallback when the embed omitted stock (deleted join / RLS).
    if (missingStockIds.isNotEmpty || missingStockBarcodes.isNotEmpty) {
      final stockById = <String, num>{};
      final stockByBarcode = <String, num>{};
      try {
        void ingest(List<Map<String, dynamic>> stockRows) {
          for (final row in stockRows) {
            final stock = switch (row['stock_quantity']) {
              final num n => n,
              final String t => num.tryParse(t),
              _ => null,
            };
            if (stock == null) continue;
            final id = row['id']?.toString();
            final code = (row['barcode'] as String?)?.trim();
            if (id != null) stockById[id] = stock;
            if (code != null && code.isNotEmpty) {
              stockByBarcode[code] = stock;
            }
          }
        }

        if (missingStockIds.isNotEmpty) {
          ingest(await _client
              .from('products')
              .select('id, barcode, stock_quantity')
              .inFilter('id', missingStockIds.toList()));
        }
        final stillMissingCodes = [
          for (final code in missingStockBarcodes)
            if (!stockByBarcode.containsKey(code)) code,
        ];
        if (stillMissingCodes.isNotEmpty) {
          ingest(await _client
              .from('products')
              .select('id, barcode, stock_quantity')
              .inFilter('barcode', stillMissingCodes));
        }
      } catch (_) {
        // Prep UI still works without the badge.
      }

      return [
        for (final item in items)
          if (item.stockQuantity != null)
            item
          else
            AdminOrderItem(
              id: item.id,
              productId: item.productId,
              productName: item.productName,
              barcode: item.barcode,
              itemCode: item.itemCode,
              imageUrl: item.imageUrl,
              unit: item.unit,
              pieces: item.pieces,
              listPrice: item.listPrice,
              quantity: item.quantity,
              price: item.price,
              weightInGrams: item.weightInGrams,
              notes: item.notes,
              isWeightBased: item.isWeightBased,
              stockQuantity: (item.productId != null
                      ? stockById[item.productId!]
                      : null) ??
                  (item.barcode != null
                      ? stockByBarcode[item.barcode!]
                      : null),
              isPrepared: item.isPrepared,
              createdAt: item.createdAt,
            ),
      ];
    }

    items.sort((a, b) {
      final byTime = (a.createdAt ?? '').compareTo(b.createdAt ?? '');
      if (byTime != 0) return byTime;
      return a.id.compareTo(b.id);
    });
    return items;
  }

  @override
  Future<void> setItemPrepared(String itemId, bool prepared) async {
    final hub = HubApi.instance;
    Future<void> viaHub() async {
      try {
        await hub.patch(
          '/api/order-items/$itemId/prepared',
          {'prepared': prepared},
        );
      } on HubApiException catch (error) {
        throw AdminFailure(error.message);
      }
    }

    if (hub.usable && hub.cloudKnownOffline) return viaHub();
    try {
      await _setItemPreparedCloud(itemId, prepared);
    } catch (error) {
      if (hub.usable && looksLikeNetworkError(error)) return viaHub();
      rethrow;
    }
  }

  Future<void> _setItemPreparedCloud(String itemId, bool prepared) async {
    try {
      await _client.rpc(
        'set_order_item_prepared',
        params: {
          'p_item_id': itemId,
          'p_prepared': prepared,
        },
      );
    } on PostgrestException catch (error) {
      // Fallback for environments that have the column but not the RPC yet.
      try {
        await _client
            .from('order_items')
            .update({'is_prepared': prepared})
            .eq('id', itemId);
      } on PostgrestException {
        throw AdminFailure(error.message);
      }
    }
  }

  @override
  Future<void> updateStatus(String orderId, OrderStatus status) async {
    try {
      final existing = await _client
          .from('orders')
          .select('id, status')
          .eq('id', orderId)
          .maybeSingle();
      final previousStatus =
          (existing?['status'] ?? 'pending').toString();
      final updated = await _client
          .from('orders')
          .update({'status': status.value})
          .eq('id', orderId)
          .select('id');
      if (updated.isEmpty) {
        throw AdminFailure(L10n.current.noPermissionToEditOrder);
      }
      unawaited(
        OrderPushDispatcher(_client).notifyStatusChanged(
          orderId,
          previousStatus: previousStatus,
        ),
      );
    } on PostgrestException catch (error) {
      throw AdminFailure(L10n.current.adminStatusUpdateFailed(error.message));
    }
  }

  @override
  Future<Map<String, OrderCustomer>> fetchCustomers(
    Iterable<String> userIds,
  ) async {
    final ids = userIds.toSet().toList();
    if (ids.isEmpty) return const {};
    final rows = await _client
        .from('profiles')
        .select('id, full_name, phone')
        .inFilter('id', ids);
    return {
      for (final row in rows)
        row['id'].toString(): OrderCustomer(
          fullName: _text(row['full_name']),
          phone: _text(row['phone']),
        ),
    };
  }

  static AdminOrder _toOrder(Map<String, dynamic> row) {
    final profile = _single(row['profiles']);
    return AdminOrder(
      id: row['id'].toString(),
      createdAt: DateTime.parse(row['created_at'] as String).toLocal(),
      totalAmount: _toNum(row['total_amount']).toDouble(),
      status: (row['status'] ?? 'pending').toString(),
      paymentMethod: row['payment_method'] as String?,
      paymentStatus: row['payment_status'] as String?,
      receiptUrl: _text(row['receipt_url']),
      customerName: _text(profile?['full_name']),
      customerPhone: _text(profile?['phone']),
      addressDetails: _text(row['address_details']),
      deliveryFee: _toNum(row['delivery_fee']).toDouble(),
    );
  }

  static Map<String, dynamic>? _single(Object? embedded) => switch (embedded) {
        final Map<String, dynamic> map => map,
        [final Map<String, dynamic> first, ...] => first,
        _ => null,
      };

  static num _toNum(Object? value) => switch (value) {
        final num number => number,
        final String text => num.tryParse(text) ?? 0,
        _ => 0,
      };

  static String? _text(Object? value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }

  static bool _unitLooksWeighted(String? unit) {
    if (unit == null || unit.isEmpty) return false;
    final u = unit.toLowerCase();
    return u.contains('كجم') ||
        u.contains('كيلو') ||
        u.contains('جرام') ||
        u.contains('وزن') ||
        u.contains('kg') ||
        u.contains('gram');
  }
}
