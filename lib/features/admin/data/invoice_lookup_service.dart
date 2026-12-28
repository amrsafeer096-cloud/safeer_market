import 'package:supabase_flutter/supabase_flutter.dart';

import '../../orders/domain/delivery_instructions.dart';
import '../domain/daily_order_number.dart';
import '../domain/prep_receipt.dart';
import '../presentation/widgets/order_audit_widgets.dart';
import 'order_search_service.dart';

/// Columns needed for the reports invoice search hit list.
const _invoiceSearchSelect =
    'id, customer_name, customer_phone, '
    'created_at, status, total_amount, delivery_fee, taker_name, '
    'preparer_name, driver_name, fujitsu_order_id, pos_receipt_number, '
    'address_details, payment_method, daily_order_number, fujitsu_customer_no, '
    'pos_receipt_snapshot';

/// Search orders by customer name / phone, daily number, customer code,
/// street, or order / invoice number. [from]/[to] scope the selected report day.
Future<List<Map<String, dynamic>>> searchReportInvoices(
  SupabaseClient client,
  String raw, {
  int limit = 40,
  DateTime? from,
  DateTime? to,
}) async {
  final q = raw.trim();
  final daily = parseDailyOrderQuery(q);
  if (q.length < 2 && daily == null) return const [];

  final needle = normalizeOrderSearchText(q).replaceAll('#', '').trim();
  if (needle.isEmpty && daily == null) return const [];
  final digits = needle.replaceAll(RegExp(r'\D'), '');
  final lower = needle.toLowerCase();

  final byId = <String, Map<String, dynamic>>{};

  void absorb(List<Map<String, dynamic>> rows) {
    for (final row in rows) {
      byId['${row['id']}'] = row;
    }
  }

  Future<void> run(Future<dynamic> request) async {
    final rows = await request;
    absorb(List<Map<String, dynamic>>.from(rows as List));
  }

  dynamic scoped(dynamic query) {
    var next = query;
    if (from != null) {
      next = next.gte('created_at', from.toUtc().toIso8601String());
    }
    if (to != null) {
      final end = DateTime(to.year, to.month, to.day, 23, 59, 59);
      next = next.lte('created_at', end.toUtc().toIso8601String());
    }
    return next;
  }

  if (daily != null) {
    await run(scoped(client
            .from('orders')
            .select(_invoiceSearchSelect)
            .eq('daily_order_number', daily))
        .order('created_at', ascending: false)
        .limit(limit));
  }

  if (needle.isNotEmpty) {
    await run(scoped(client
            .from('orders')
            .select(_invoiceSearchSelect)
            .ilike('customer_name', '%$needle%'))
        .order('created_at', ascending: false)
        .limit(limit));
    await run(scoped(client
            .from('orders')
            .select(_invoiceSearchSelect)
            .ilike('address_details', '%$needle%'))
        .order('created_at', ascending: false)
        .limit(limit));
  }

  if (digits.isNotEmpty) {
    await run(scoped(client
            .from('orders')
            .select(_invoiceSearchSelect)
            .eq('fujitsu_customer_no', int.tryParse(digits) ?? -1))
        .order('created_at', ascending: false)
        .limit(limit));
  }

  if (digits.length >= 4) {
    await run(scoped(client
            .from('orders')
            .select(_invoiceSearchSelect)
            .ilike('customer_phone', '%$digits%'))
        .order('created_at', ascending: false)
        .limit(limit));

    // App orders often store the phone only on the profile.
    final profiles = await client
        .from('profiles')
        .select('id')
        .ilike('phone', '%$digits%')
        .limit(80);
    final ids = [
      for (final row in profiles) '${row['id']}',
    ];
    if (ids.isNotEmpty) {
      await run(scoped(client
              .from('orders')
              .select(_invoiceSearchSelect)
              .inFilter('user_id', ids))
          .order('created_at', ascending: false)
          .limit(limit));
    }
  }

  if (needle.isNotEmpty) {
    await run(scoped(client
            .from('orders')
            .select(_invoiceSearchSelect)
            .or(
              'fujitsu_order_id.ilike.%$needle%,'
              'pos_receipt_number.ilike.%$needle%',
            ))
        .order('created_at', ascending: false)
        .limit(limit));
  }

  // Short order id / UUID fragment — scan a recent window client-side.
  if (needle.length >= 4 && byId.length < limit) {
    final recent = await scoped(client.from('orders').select(_invoiceSearchSelect))
        .order('created_at', ascending: false)
        .limit(250);
    for (final row in recent) {
      final map = Map<String, dynamic>.from(row);
      final id = '${map['id']}';
      if (byId.containsKey(id)) continue;
      final fujitsu = '${map['fujitsu_order_id'] ?? ''}'.toLowerCase();
      final receipt = '${map['pos_receipt_number'] ?? ''}'.toLowerCase();
      if (orderMatchesNumber(map, needle) ||
          fujitsu.contains(lower) ||
          receipt.contains(lower)) {
        byId[id] = map;
      }
    }
  }

  final list = byId.values.toList();
  if (daily != null) {
    list.retainWhere((order) =>
        storedDailyOrderNumber(order) == daily ||
        orderMatchesNumber(order, needle));
  }
  list.sort((a, b) {
    if (daily != null) {
      final aHit = storedDailyOrderNumber(a) == daily ? 0 : 1;
      final bHit = storedDailyOrderNumber(b) == daily ? 0 : 1;
      if (aHit != bHit) return aHit.compareTo(bHit);
    }
    return '${b['created_at']}'.compareTo('${a['created_at']}');
  });
  return list.take(limit).toList();
}

/// Builds a receipt-style invoice for reports (no cashier QR).
Future<PrepReceipt> loadInvoicePreview(
  SupabaseClient client,
  String orderId,
) async {
  final order = await client.from('orders').select().eq('id', orderId).single();
  final hasPreparer =
      (order['preparer_name']?.toString().trim() ?? '').isNotEmpty;

  if (hasPreparer) {
    try {
      final raw = await client.rpc(
        'get_order_prep_receipt',
        params: {'p_order_id': orderId},
      );
      if (raw is Map) {
        final receipt =
            PrepReceipt.fromJson(Map<String, dynamic>.from(raw));
        final enriched = await enrichPrepReceiptProductMeta(client, receipt);
        return enriched.copyWith(
          qrPayload: '',
          waitingFujitsu: false,
          driverName: (order['driver_name']?.toString().trim().isNotEmpty ??
                  false)
              ? order['driver_name'].toString().trim()
              : enriched.driverName,
        );
      }
    } catch (_) {
      // Fall through to a direct build (e.g. waiting Fujitsu).
    }
  }

  return _buildFromOrderRow(client, order);
}

/// Fills missing [PrepReceiptItem.stockQuantity] / [PrepReceiptItem.imageUrl]
/// from `products` (by barcode). No-op when every item already has both.
Future<PrepReceipt> enrichPrepReceiptProductMeta(
  SupabaseClient client,
  PrepReceipt receipt,
) async {
  final needsMeta = receipt.items.any(
    (item) =>
        item.stockQuantity == null ||
        (item.imageUrl == null || item.imageUrl!.trim().isEmpty) ||
        (item.unit == null || item.unit!.trim().isEmpty) ||
        item.pieces <= 1 ||
        item.sectionLabel == PrepReceipt.otherCategory,
  );
  if (!needsMeta) return receipt;

  final barcodes = <String>{
    for (final item in receipt.items)
      if ((item.barcode ?? '').trim().isNotEmpty) item.barcode!.trim(),
  };
  if (barcodes.isEmpty) return receipt;

  try {
    final rows = await client
        .from('products')
        .select(
          'barcode, stock_quantity, image_url, category, unit, pieces, '
          'is_weight_based, price',
        )
        .inFilter('barcode', barcodes.toList());
    final byBarcode = <String, Map<String, dynamic>>{};
    for (final row in rows as List) {
      final map = Map<String, dynamic>.from(row as Map);
      final code = map['barcode']?.toString().trim();
      if (code == null || code.isEmpty) continue;
      byBarcode[code] = map;
    }
    if (byBarcode.isEmpty) return receipt;

    final items = <PrepReceiptItem>[];
    for (final item in receipt.items) {
      final code = item.barcode?.trim();
      final meta = (code == null || code.isEmpty) ? null : byBarcode[code];
      if (meta == null) {
        items.add(item);
        continue;
      }
      final stock = switch (meta['stock_quantity']) {
        final num n => n,
        final String t => num.tryParse(t.trim()),
        _ => null,
      };
      final image = meta['image_url']?.toString().trim();
      final category = meta['category']?.toString().trim();
      final unit = meta['unit']?.toString().trim();
      final piecesRaw = switch (meta['pieces']) {
        final num n => n.toInt(),
        final String t => int.tryParse(t.trim()),
        _ => null,
      };
      final shelf = switch (meta['price']) {
        final num n => n.toDouble(),
        final String t => double.tryParse(t.trim()),
        _ => null,
      };
      final productWeighted = meta['is_weight_based'] == true;
      final needsCategory = item.sectionLabel == PrepReceipt.otherCategory;
      items.add(
        item.copyWith(
          stockQuantity: item.stockQuantity ?? stock,
          imageUrl: (item.imageUrl?.trim().isNotEmpty ?? false)
              ? item.imageUrl
              : (image == null || image.isEmpty ? null : image),
          unit: (item.unit?.trim().isNotEmpty ?? false)
              ? item.unit
              : (unit == null || unit.isEmpty ? null : unit),
          pieces: item.pieces > 1
              ? item.pieces
              : ((piecesRaw != null && piecesRaw > 1) ? piecesRaw : item.pieces),
          isWeightBased: item.isWeightBased || productWeighted,
          listPrice: item.listPrice ??
              ((shelf != null && shelf > 0) ? shelf : null),
          categoryName: needsCategory &&
                  category != null &&
                  category.isNotEmpty
              ? category
              : item.categoryName,
        ),
      );
    }
    return receipt.copyWith(items: items);
  } catch (_) {
    return receipt;
  }
}

Future<PrepReceipt> _buildFromOrderRow(
  SupabaseClient client,
  Map<String, dynamic> order,
) async {
  final orderId = '${order['id']}';
  String? phone2;
  final posId = order['pos_customer_id'];
  if (posId != null) {
    try {
      final row = await client
          .from('pos_customers')
          .select('phone2')
          .eq('id', posId)
          .maybeSingle();
      phone2 = row?['phone2']?.toString();
    } catch (_) {}
  }

  final rawItems = await client
      .from('order_items')
      .select(
        'id, quantity, price_at_time, weight_in_grams, notes, '
        'products(name, barcode, price, discount_price, category, unit, '
        'pieces, is_weight_based, stock_quantity, image_url)',
      )
      .eq('order_id', orderId);

  final items = <PrepReceiptItem>[];
  for (final row in rawItems) {
    final map = Map<String, dynamic>.from(row);
    final product = map['products'];
    final p = product is Map
        ? Map<String, dynamic>.from(product)
        : <String, dynamic>{};
    items.add(PrepReceiptItem.fromJson({
      'product_name': p['name'],
      'barcode': p['barcode'],
      'unit': p['unit'],
      'pieces': p['pieces'],
      'is_weight_based': p['is_weight_based'],
      'quantity': map['quantity'],
      'price_at_time': map['price_at_time'],
      'weight_in_grams': map['weight_in_grams'],
      'list_price': p['price'],
      'discount_price': p['discount_price'],
      'category_name': p['category'],
      'stock_quantity': p['stock_quantity'],
      'image_url': p['image_url'],
      'notes': map['notes'],
    }));
  }

  double money(Object? value) => switch (value) {
        final num n => n.toDouble(),
        final String t => double.tryParse(t) ?? 0,
        _ => 0,
      };

  String? text(Object? value) {
    final v = value?.toString().trim();
    return v == null || v.isEmpty ? null : v;
  }

  final fujitsuOrderId = text(order['fujitsu_order_id']);
  return PrepReceipt(
    orderId: orderId,
    receiptNumber:
        fujitsuOrderId ?? text(order['pos_receipt_number']) ?? orderId,
    qrPayload: '',
    storeName: 'سفير ماركت',
    branchName: 'حي الزهور',
    branchCode: '001',
    createdAt:
        DateTime.tryParse('${order['created_at']}')?.toLocal() ?? DateTime.now(),
    deliveryFee: money(order['delivery_fee']),
    totalAmount: money(order['total_amount']),
    items: items,
    waitingFujitsu: false,
    fujitsuOrderId: fujitsuOrderId,
    fujitsuCustomerNo: text(order['fujitsu_customer_no']),
    fujitsuAddressId: text(order['fujitsu_address_id']),
    takerName: text(order['taker_name']),
    preparerName: text(order['preparer_name']),
    driverName: text(order['driver_name']),
    customerName: text(order['customer_name']),
    customerPhone: text(order['customer_phone']),
    customerPhone2: text(phone2),
    address: text(order['address_details']),
    deliveryArea: text(order['delivery_area']),
    paymentMethod: text(order['payment_method']),
    adminNote: text(order['admin_note']),
    deliveryInstructions:
        DeliveryInstructions.parse(order['delivery_instructions']),
    posCustomerId: text(order['pos_customer_id']?.toString()),
    fujitsuZoneId: text(order['fujitsu_zone_id']),
    orderSource: PrepReceipt.fujitsuOrderSource(text(order['order_source'])),
  );
}
