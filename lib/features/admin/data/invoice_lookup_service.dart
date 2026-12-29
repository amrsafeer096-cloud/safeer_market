import 'package:supabase_flutter/supabase_flutter.dart';

import '../../orders/domain/delivery_instructions.dart';
import '../domain/daily_order_number.dart';
import '../domain/prep_receipt.dart';
import '../presentation/widgets/order_audit_widgets.dart';
import 'order_search_service.dart';

/// Columns needed for the reports invoice search hit list.
const reportInvoiceSelect =
    'id, user_id, customer_name, customer_phone, order_source, '
    'created_at, status, total_amount, delivery_fee, taker_name, '
    'preparer_name, driver_name, fujitsu_order_id, pos_receipt_number, '
    'address_details, payment_method, daily_order_number, fujitsu_customer_no, '
    'prep_started_at, prep_completed_at, fujitsu_invoice_code, '
    'fujitsu_invoice_total, invoice_has_mismatch, invoice_mismatch_count, '
    'invoice_comparison:pos_receipt_snapshot->comparison';

final _uuidPattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

/// Postgres regex matching [needle] regardless of Arabic letter variants.
String arabicInsensitivePattern(String needle) {
  final out = StringBuffer();
  for (final rune in needle.runes) {
    final ch = String.fromCharCode(rune);
    out.write(switch (ch) {
      'ا' => '[اأإآٱ]',
      'ي' => '[يى]',
      'ه' => '[هة]',
      ' ' => r'\s+',
      _ when r'\^$.|?*+()[]{}'.contains(ch) => '\\$ch',
      _ => ch,
    });
  }
  return out.toString();
}

/// Customer code with spaces and leading zeros removed.
int? parseCustomerCodeQuery(String digits) {
  if (digits.isEmpty || digits.length > 9) return null;
  final code = int.tryParse(digits);
  return code == null || code <= 0 ? null : code;
}

/// Whether [code] (invoiceno/pos/branch/date) matches the typed [query].
bool fujitsuInvoiceMatches(Object? code, String query) {
  final value = '${code ?? ''}'.trim().toLowerCase();
  final q = query.trim().toLowerCase();
  if (value.isEmpty || q.isEmpty) return false;
  if (q.contains('/')) return value.contains(q);
  return value.split('/').first == q;
}

/// Search orders by customer name / phone, daily number, customer code,
/// street, full order id or Fujitsu invoice number.
/// Null [from]/[to] searches every date.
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
  final compact = needle.replaceAll(RegExp(r'[\s+\-]'), '');
  final numeric = digits.isNotEmpty && compact == digits;
  final invoiceLike = RegExp(r'^\d+(/\d*)+$').hasMatch(needle);
  final customerCode = numeric ? parseCustomerCodeQuery(digits) : null;

  final byId = <String, Map<String, dynamic>>{};

  PostgrestFilterBuilder<List<Map<String, dynamic>>> base() {
    var next = client.from('orders').select(reportInvoiceSelect);
    if (from != null) {
      final start = DateTime(from.year, from.month, from.day);
      next = next.gte('created_at', start.toUtc().toIso8601String());
    }
    if (to != null) {
      final end = DateTime(to.year, to.month, to.day + 1);
      next = next.lt('created_at', end.toUtc().toIso8601String());
    }
    return next;
  }

  Future<void> run(
    PostgrestFilterBuilder<List<Map<String, dynamic>>> request,
  ) async {
    final rows =
        await request.order('created_at', ascending: false).limit(limit);
    for (final row in rows) {
      byId['${row['id']}'] = Map<String, dynamic>.of(row);
    }
  }

  Future<void> byProfile(String column, String pattern) async {
    final profiles = await client
        .from('profiles')
        .select('id')
        .filter(column, 'imatch', pattern)
        .limit(80);
    final ids = [for (final row in profiles) '${row['id']}'];
    if (ids.isNotEmpty) await run(base().inFilter('user_id', ids));
  }

  final jobs = <Future<void>>[];
  if (_uuidPattern.hasMatch(lower)) {
    jobs.add(run(base().eq('id', lower)));
  } else if (invoiceLike) {
    jobs.add(run(base().ilike('fujitsu_invoice_code', '%$needle%')));
  } else {
    if (daily != null) {
      jobs.add(run(base().eq('daily_order_number', daily)));
    }
    if (numeric) {
      if (customerCode != null) {
        jobs.add(run(base().eq('fujitsu_customer_no', customerCode)));
      }
      jobs.add(run(base().like('fujitsu_invoice_code', '$digits/%')));
      if (digits.length >= 4) {
        jobs.add(run(base().ilike('customer_phone', '%$digits%')));
        jobs.add(byProfile('phone', digits));
        jobs.add(run(base().or(
          'fujitsu_order_id.ilike.%$digits%,'
          'pos_receipt_number.ilike.%$digits%',
        )));
      }
    } else if (needle.isNotEmpty) {
      final pattern = arabicInsensitivePattern(needle);
      jobs.add(run(base().filter('customer_name', 'imatch', pattern)));
      jobs.add(run(base().filter('address_details', 'imatch', pattern)));
      jobs.add(byProfile('full_name', pattern));
      if (RegExp(r'^[a-z0-9\-]+$').hasMatch(lower)) {
        jobs.add(run(base().or(
          'fujitsu_order_id.ilike.%$lower%,'
          'pos_receipt_number.ilike.%$lower%',
        )));
      }
    }
  }
  await Future.wait(jobs);

  // Short order id / UUID fragment — scan a recent window client-side.
  if (needle.length >= 4 &&
      RegExp(r'^[0-9a-f\-]+$').hasMatch(lower) &&
      !_uuidPattern.hasMatch(lower) &&
      byId.length < limit) {
    final recent =
        await base().order('created_at', ascending: false).limit(250);
    for (final row in recent) {
      final id = '${row['id']}';
      if (byId.containsKey(id)) continue;
      if (orderMatchesNumber(row, needle) ||
          fujitsuInvoiceMatches(row['fujitsu_invoice_code'], lower)) {
        byId[id] = Map<String, dynamic>.of(row);
      }
    }
  }

  final list = byId.values.toList();
  int rank(Map<String, dynamic> order) {
    if (daily != null && storedDailyOrderNumber(order) == daily) return 0;
    if (customerCode != null &&
        '${order['fujitsu_customer_no'] ?? ''}' == '$customerCode') {
      return 1;
    }
    if (fujitsuInvoiceMatches(order['fujitsu_invoice_code'], lower)) return 2;
    return 3;
  }

  list.sort((a, b) {
    final byRank = rank(a).compareTo(rank(b));
    if (byRank != 0) return byRank;
    return '${b['created_at']}'.compareTo('${a['created_at']}');
  });
  final hits = list.take(limit).toList();
  await _fillProfileCustomers(client, hits);
  return hits;
}

Future<void> _fillProfileCustomers(
  SupabaseClient client,
  List<Map<String, dynamic>> orders,
) async {
  bool blank(Object? v) => '${v ?? ''}'.trim().isEmpty;
  final ids = {
    for (final o in orders)
      if (o['user_id'] != null &&
          (blank(o['customer_name']) || blank(o['customer_phone'])))
        '${o['user_id']}',
  };
  if (ids.isEmpty) return;
  try {
    final rows = await client
        .from('profiles')
        .select('id, full_name, phone')
        .inFilter('id', ids.toList());
    final profiles = {for (final r in rows) '${r['id']}': r};
    for (final o in orders) {
      final p = profiles['${o['user_id']}'];
      if (p == null) continue;
      if (blank(o['customer_name'])) o['customer_name'] = p['full_name'];
      if (blank(o['customer_phone'])) o['customer_phone'] = p['phone'];
    }
  } catch (_) {}
}

/// Invoice link fields of [orderIds], keyed by id.
Future<Map<String, Map<String, dynamic>>> loadReportInvoiceOrders(
  SupabaseClient client,
  Iterable<String> orderIds,
) async {
  final ids = orderIds.toSet().toList();
  final out = <String, Map<String, dynamic>>{};
  for (var i = 0; i < ids.length; i += 100) {
    final chunk = ids.sublist(i, i + 100 > ids.length ? ids.length : i + 100);
    final rows = await client
        .from('orders')
        .select(reportInvoiceSelect)
        .inFilter('id', chunk);
    for (final row in rows) {
      out['${row['id']}'] = Map<String, dynamic>.of(row);
    }
  }
  return out;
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
