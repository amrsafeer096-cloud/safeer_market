import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/app_currency.dart';
import '../../../../core/theme/app_palette.dart';
import '../../domain/entities/admin_order.dart';
import '../providers/admin_providers.dart';

/// Status of one compared line in «مقارنة الطلب بالسيستم».
enum InvoiceCompareKind {
  match,
  qtyDiff,
  weightDiff,
  priceDiff,
  missing,
  extra,
}

class InvoiceCompareRow {
  const InvoiceCompareRow({
    required this.kind,
    required this.title,
    this.orderedLabel,
    this.billedLabel,
    this.deltaLabel,
    this.barcode,
    this.orderedPrice,
    this.billedPrice,
    this.priceDelta,
  });

  final InvoiceCompareKind kind;
  final String title;
  final String? orderedLabel;
  final String? billedLabel;
  final String? deltaLabel;
  final String? barcode;
  final double? orderedPrice;
  final double? billedPrice;
  final double? priceDelta;
}

class InvoiceCompareResult {
  const InvoiceCompareResult({
    required this.rows,
    required this.matchCount,
    required this.qtyDiffCount,
    required this.weightDiffCount,
    required this.priceDiffCount,
    required this.missingCount,
    required this.extraCount,
    required this.orderedItemsSubtotal,
    required this.deliveryFee,
    required this.recordedOrderTotal,
    required this.billedTotal,
  });

  final List<InvoiceCompareRow> rows;
  final int matchCount;
  final int qtyDiffCount;
  final int weightDiffCount;
  final int priceDiffCount;
  final int missingCount;
  final int extraCount;

  /// Live SUM(order_items) — excludes delivery.
  final double orderedItemsSubtotal;
  final double deliveryFee;

  /// Raw `orders.total_amount` (may include delivery / stale values).
  final double recordedOrderTotal;
  final double billedTotal;

  int get mismatchCount =>
      qtyDiffCount +
      weightDiffCount +
      priceDiffCount +
      missingCount +
      extraCount;

  bool get hasMismatch => mismatchCount > 0;

  bool get recordedTotalMismatch {
    final expected = orderedItemsSubtotal + deliveryFee;
    return (recordedOrderTotal - expected).abs() > 0.05;
  }
}

/// Matches `sync_orders_to_fujitsu._WEIGHT_QTY_TOLERANCE_KG` (±50g).
const _weightToleranceGrams = 50;

/// Price mismatch threshold in EGP.
const _priceTolerance = 0.05;

String _normCode(String? value) {
  final raw = (value ?? '').trim();
  if (raw.isEmpty) return '';
  final stripped = raw.replaceFirst(RegExp(r'^0+'), '');
  return stripped.isEmpty ? raw : stripped;
}

String _normName(String? value) {
  final text = (value ?? '').trim().replaceAll(RegExp(r'\s+'), ' ');
  return text.toLowerCase();
}

/// Strip scale/weight suffix from PLU barcodes (same as Python `_base_barcode`).
String _baseBarcode(String? value) {
  final raw = (value ?? '').trim();
  if (raw.isEmpty) return '';
  final digits = raw.replaceAll(RegExp(r'\D'), '');
  if (digits.length >= 12 && digits.startsWith('2')) {
    return _normCode(digits.substring(0, 7));
  }
  return _normCode(digits.isEmpty ? raw : digits);
}

/// Grouping key: item_code → base barcode → normalized name.
String _aggregateKey({
  String? itemCode,
  String? barcode,
  String? name,
  Object? fallbackId,
}) {
  final code = _normCode(itemCode);
  if (code.isNotEmpty) return 'c:$code';
  final bar = _baseBarcode(barcode);
  if (bar.isNotEmpty) return 'b:$bar';
  final n = _normName(name);
  if (n.isNotEmpty) return 'n:$n';
  return 'x:${fallbackId ?? identityHashCode(name)}';
}

String _fmtQty({
  required bool isWeight,
  required double qty,
  String? unit,
  int? grams,
  int packCount = 1,
}) {
  if (isWeight) {
    final g = grams ?? (qty * 1000).round();
    return '$g جم';
  }
  final q = qty == qty.roundToDouble() ? qty.round().toString() : qty.toString();
  final u = (unit ?? '').trim();
  if (packCount > 1) return '$q × $packCount${u.isEmpty ? '' : ' $u'}';
  return u.isEmpty ? q : '$q $u';
}

String _fmtPrice(double? value) {
  if (value == null) return '—';
  return AppCurrency.of(value);
}

double _asDouble(Object? value) => switch (value) {
      final num n => n.toDouble(),
      final String t => double.tryParse(t) ?? 0,
      _ => 0.0,
    };

Map<String, dynamic> _aggregateLines(List<Map<String, dynamic>> lines) {
  final buckets = <String, Map<String, dynamic>>{};
  final order = <String>[];
  for (final raw in lines) {
    if (raw['is_service'] == true) continue;
    final key = _aggregateKey(
      itemCode: raw['item_code']?.toString(),
      barcode: raw['barcode']?.toString(),
      name: raw['name']?.toString(),
      fallbackId: raw.hashCode,
    );
    final qty = _asDouble(raw['qty']);
    final total = _asDouble(raw['line_total']);
    final isWeight = raw['is_weight'] == true;
    final unitPrice = _asDouble(raw['unit_price']);
    final existing = buckets[key];
    if (existing == null) {
      order.add(key);
      buckets[key] = {
        'barcode': raw['barcode'],
        'item_code': raw['item_code'],
        'name': raw['name'],
        'qty': qty,
        'unit': raw['unit'],
        'pieces': raw['pieces'] ?? 1,
        'is_weight': isWeight,
        'unit_price': unitPrice,
        'line_total': total,
        'pack_count': 1,
        '_key': key,
      };
      continue;
    }
    existing['qty'] = _asDouble(existing['qty']) + qty;
    existing['line_total'] = _asDouble(existing['line_total']) + total;
    existing['pack_count'] = (existing['pack_count'] as int? ?? 1) + 1;
    existing['is_weight'] = existing['is_weight'] == true || isWeight;
    // Keep a representative unit price (weighted average of line totals).
    final newQty = _asDouble(existing['qty']);
    final newTotal = _asDouble(existing['line_total']);
    if (newQty.abs() > 1e-9) {
      existing['unit_price'] = newTotal / newQty;
    }
    if ((existing['name']?.toString() ?? '').trim().isEmpty &&
        (raw['name']?.toString() ?? '').trim().isNotEmpty) {
      existing['name'] = raw['name'];
    }
    if ((existing['item_code']?.toString() ?? '').trim().isEmpty &&
        (raw['item_code']?.toString() ?? '').trim().isNotEmpty) {
      existing['item_code'] = raw['item_code'];
    }
    if ((existing['barcode']?.toString() ?? '').trim().isEmpty &&
        (raw['barcode']?.toString() ?? '').trim().isNotEmpty) {
      existing['barcode'] = raw['barcode'];
    }
  }
  return {
    for (final key in order) key: buckets[key]!,
  };
}

List<Map<String, dynamic>> _aggregateOrderItems(List<AdminOrderItem> items) {
  final asMaps = <Map<String, dynamic>>[
    for (final item in items)
      {
        'barcode': item.barcode,
        'item_code': item.itemCode,
        'name': item.productName,
        'qty': item.isWeighted
            ? (item.weightInGrams ?? 0) / 1000.0
            : item.quantity.toDouble(),
        'unit': item.unit,
        'pieces': item.pieces,
        'is_weight': item.isWeighted,
        'unit_price': item.price,
        'line_total': item.isWeighted
            ? item.price
            : item.price * item.quantity,
      },
  ];
  final buckets = _aggregateLines(asMaps);
  return [for (final key in buckets.keys) buckets[key]!];
}

int? _findInvoiceMatch(
  Map<String, dynamic> ordered,
  List<Map<String, dynamic>> billable,
  Set<int> used,
) {
  final oKey = ordered['_key']?.toString() ??
      _aggregateKey(
        itemCode: ordered['item_code']?.toString(),
        barcode: ordered['barcode']?.toString(),
        name: ordered['name']?.toString(),
      );
  for (var i = 0; i < billable.length; i++) {
    if (used.contains(i)) continue;
    if ((billable[i]['_key']?.toString() ?? '') == oKey) return i;
  }
  final oc = _normCode(ordered['item_code']?.toString());
  if (oc.isNotEmpty) {
    for (var i = 0; i < billable.length; i++) {
      if (used.contains(i)) continue;
      if (_normCode(billable[i]['item_code']?.toString()) == oc) return i;
    }
  }
  final ob = _baseBarcode(ordered['barcode']?.toString());
  if (ob.isNotEmpty) {
    for (var i = 0; i < billable.length; i++) {
      if (used.contains(i)) continue;
      if (_baseBarcode(billable[i]['barcode']?.toString()) == ob) return i;
    }
  }
  final on = _normName(ordered['name']?.toString());
  if (on.isNotEmpty) {
    for (var i = 0; i < billable.length; i++) {
      if (used.contains(i)) continue;
      if (_normName(billable[i]['name']?.toString()) == on) return i;
    }
  }
  return null;
}

double _itemsSubtotalFromOrderItems(List<AdminOrderItem> items) {
  var sum = 0.0;
  for (final item in items) {
    if (item.isWeighted) {
      sum += item.price;
    } else {
      sum += item.price * item.quantity;
    }
  }
  return double.parse(sum.toStringAsFixed(2));
}

InvoiceCompareResult buildInvoiceCompare({
  required List<AdminOrderItem> orderItems,
  required List<Map<String, dynamic>> invoiceItems,
  required double orderedItemsSubtotal,
  required double deliveryFee,
  required double recordedOrderTotal,
  required double billedTotal,
}) {
  final ordered = _aggregateOrderItems(orderItems);
  final billableMap = _aggregateLines([
    for (final raw in invoiceItems) Map<String, dynamic>.from(raw),
  ]);
  final billable = <Map<String, dynamic>>[
    for (final key in billableMap.keys) billableMap[key]!,
  ];
  final used = <int>{};
  final rows = <InvoiceCompareRow>[];
  var matchCount = 0;
  var qtyDiff = 0;
  var weightDiff = 0;
  var priceDiff = 0;
  var missing = 0;
  var extra = 0;

  for (final item in ordered) {
    final isWeight = item['is_weight'] == true;
    final qty = _asDouble(item['qty']);
    final packs = item['pack_count'] as int? ?? 1;
    final orderedPrice = _asDouble(item['unit_price']);
    final orderedLabel = _fmtQty(
      isWeight: isWeight,
      qty: qty,
      unit: item['unit']?.toString(),
      grams: isWeight ? (qty * 1000).round() : null,
      packCount: packs,
    );
    final idx = _findInvoiceMatch(item, billable, used);
    if (idx == null) {
      missing++;
      rows.add(InvoiceCompareRow(
        kind: InvoiceCompareKind.missing,
        title: item['name']?.toString() ?? 'صنف',
        orderedLabel: orderedLabel,
        billedLabel: '—',
        deltaLabel: 'ناقص من الفاتورة',
        barcode: item['barcode']?.toString(),
        orderedPrice: orderedPrice,
      ));
      continue;
    }
    used.add(idx);
    final inv = billable[idx];
    final invWeight = inv['is_weight'] == true;
    final invQty = _asDouble(inv['qty']);
    final invPacks = inv['pack_count'] as int? ?? 1;
    final billedPrice = _asDouble(inv['unit_price']);
    final billedLabel = _fmtQty(
      isWeight: invWeight,
      qty: invQty,
      unit: inv['unit']?.toString(),
      grams: invWeight ? (invQty * 1000).round() : null,
      packCount: invPacks,
    );
    final title = item['name']?.toString() ??
        inv['name']?.toString() ??
        'صنف';
    final sameWeight = isWeight || invWeight;
    final bool qtyMatched;
    if (sameWeight) {
      final oG = (qty * 1000).round();
      final bG = (invQty * 1000).round();
      qtyMatched = (oG - bG).abs() <= _weightToleranceGrams;
    } else {
      qtyMatched = (qty - invQty).abs() < 1e-6;
    }
    final priceDelta = billedPrice - orderedPrice;
    final priceMismatched = priceDelta.abs() > _priceTolerance;

    if (!qtyMatched && sameWeight) {
      weightDiff++;
      final oG = (qty * 1000).round();
      final bG = (invQty * 1000).round();
      final d = bG - oG;
      rows.add(InvoiceCompareRow(
        kind: InvoiceCompareKind.weightDiff,
        title: title,
        orderedLabel: orderedLabel,
        billedLabel: billedLabel,
        deltaLabel: d >= 0 ? '+$d جم' : '$d جم',
        barcode: item['barcode']?.toString(),
        orderedPrice: orderedPrice,
        billedPrice: billedPrice,
        priceDelta: priceDelta,
      ));
    } else if (!qtyMatched) {
      qtyDiff++;
      final d = invQty - qty;
      final delta = d >= 0
          ? '+${d == d.roundToDouble() ? d.round() : d}'
          : '${d == d.roundToDouble() ? d.round() : d}';
      rows.add(InvoiceCompareRow(
        kind: InvoiceCompareKind.qtyDiff,
        title: title,
        orderedLabel: orderedLabel,
        billedLabel: billedLabel,
        deltaLabel: delta,
        barcode: item['barcode']?.toString(),
        orderedPrice: orderedPrice,
        billedPrice: billedPrice,
        priceDelta: priceDelta,
      ));
    } else if (priceMismatched) {
      priceDiff++;
      final sign = priceDelta >= 0 ? '+' : '';
      rows.add(InvoiceCompareRow(
        kind: InvoiceCompareKind.priceDiff,
        title: title,
        orderedLabel: orderedLabel,
        billedLabel: billedLabel,
        deltaLabel: 'فرق سعر ($sign${AppCurrency.of(priceDelta)})',
        barcode: item['barcode']?.toString(),
        orderedPrice: orderedPrice,
        billedPrice: billedPrice,
        priceDelta: priceDelta,
      ));
    } else {
      matchCount++;
      rows.add(InvoiceCompareRow(
        kind: InvoiceCompareKind.match,
        title: title,
        orderedLabel: orderedLabel,
        billedLabel: billedLabel,
        barcode: item['barcode']?.toString(),
        orderedPrice: orderedPrice,
        billedPrice: billedPrice,
        priceDelta: priceDelta,
      ));
    }
  }

  for (var i = 0; i < billable.length; i++) {
    if (used.contains(i)) continue;
    extra++;
    final inv = billable[i];
    final invWeight = inv['is_weight'] == true;
    final invQty = _asDouble(inv['qty']);
    rows.add(InvoiceCompareRow(
      kind: InvoiceCompareKind.extra,
      title: inv['name']?.toString() ?? 'صنف فاتورة',
      orderedLabel: '—',
      billedLabel: _fmtQty(
        isWeight: invWeight,
        qty: invQty,
        unit: inv['unit']?.toString(),
        grams: invWeight ? (invQty * 1000).round() : null,
        packCount: inv['pack_count'] as int? ?? 1,
      ),
      deltaLabel: 'صنف زيادة / غلط',
      barcode: inv['barcode']?.toString(),
      billedPrice: _asDouble(inv['unit_price']),
    ));
  }

  int rank(InvoiceCompareKind k) => switch (k) {
        InvoiceCompareKind.missing => 0,
        InvoiceCompareKind.extra => 1,
        InvoiceCompareKind.weightDiff => 2,
        InvoiceCompareKind.qtyDiff => 3,
        InvoiceCompareKind.priceDiff => 4,
        InvoiceCompareKind.match => 5,
      };
  rows.sort((a, b) => rank(a.kind).compareTo(rank(b.kind)));

  return InvoiceCompareResult(
    rows: rows,
    matchCount: matchCount,
    qtyDiffCount: qtyDiff,
    weightDiffCount: weightDiff,
    priceDiffCount: priceDiff,
    missingCount: missing,
    extraCount: extra,
    orderedItemsSubtotal: orderedItemsSubtotal,
    deliveryFee: deliveryFee,
    recordedOrderTotal: recordedOrderTotal,
    billedTotal: billedTotal,
  );
}

Future<void> showInvoiceCompareDialog(
  BuildContext context, {
  required Map<String, dynamic> order,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => InvoiceCompareDialog(order: order),
  );
}

class InvoiceCompareDialog extends ConsumerWidget {
  const InvoiceCompareDialog({super.key, required this.order});

  final Map<String, dynamic> order;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final orderId = '${order['id']}';
    final itemsAsync = ref.watch(adminOrderItemsProvider(orderId));
    final invoiceRaw = order['fujitsu_invoice_items'];
    final invoiceItems = <Map<String, dynamic>>[
      if (invoiceRaw is List)
        for (final e in invoiceRaw)
          if (e is Map) Map<String, dynamic>.from(e),
    ];
    final recordedOrderTotal = switch (order['total_amount']) {
      final num n => n.toDouble(),
      final String t => double.tryParse(t) ?? 0,
      _ => 0.0,
    };
    final deliveryFee = switch (order['delivery_fee']) {
      final num n => n.toDouble(),
      final String t => double.tryParse(t) ?? 0,
      _ => 0.0,
    };
    final billedTotal = switch (order['fujitsu_invoice_total']) {
      final num n => n.toDouble(),
      final String t => double.tryParse(t) ?? 0,
      _ => 0.0,
    };
    final invoiceCode =
        order['fujitsu_invoice_code']?.toString().trim() ?? '—';
    final shortId = orderId.length >= 6 ? orderId.substring(0, 6) : orderId;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720, maxHeight: 720),
        child: itemsAsync.when(
          loading: () => const SizedBox(
            height: 220,
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (e, _) => Padding(
            padding: const EdgeInsets.all(24),
            child: Text('تعذّر تحميل أصناف الطلب: $e'),
          ),
          data: (items) {
            if (invoiceItems.isEmpty) {
              return Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'لا توجد لقطة فاتورة فوجيتسو لهذا الطلب بعد',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 16),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('إغلاق'),
                      ),
                    ),
                  ],
                ),
              );
            }

            final itemsSubtotal = _itemsSubtotalFromOrderItems(items);
            final result = buildInvoiceCompare(
              orderItems: items,
              invoiceItems: invoiceItems,
              orderedItemsSubtotal: itemsSubtotal,
              deliveryFee: deliveryFee,
              recordedOrderTotal: recordedOrderTotal,
              billedTotal: billedTotal,
            );
            final moneyDiff =
                result.billedTotal - result.orderedItemsSubtotal;

            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'مقارنة الطلب بالسيستم',
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 18,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'إغلاق',
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      _MetaChip(label: 'طلب #$shortId'),
                      _MetaChip(label: 'فاتورة $invoiceCode'),
                      _MetaChip(
                        label:
                            'مطلوب أصناف ${AppCurrency.of(result.orderedItemsSubtotal)}',
                        emphasize: true,
                      ),
                      _MetaChip(
                        label:
                            '+ توصيل: ${AppCurrency.of(result.deliveryFee)}',
                        color: palette.muted,
                      ),
                      _MetaChip(
                        label:
                            'فاتورة ${AppCurrency.of(result.billedTotal)}',
                        emphasize: moneyDiff.abs() > 0.009,
                        color: moneyDiff.abs() > 0.009
                            ? Colors.deepOrange
                            : null,
                      ),
                      if (moneyDiff.abs() > 0.009)
                        _MetaChip(
                          label:
                              'فرق ${moneyDiff > 0 ? '+' : ''}${AppCurrency.of(moneyDiff)}',
                          color: Colors.deepOrange,
                          emphasize: true,
                        ),
                    ],
                  ),
                ),
                if (result.recordedTotalMismatch) ...[
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Text(
                      'تنبيه: إجمالي الطلب المسجل مختلف عن مجموع الأصناف',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: Colors.orange.shade900,
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _StatusChip(
                        label: 'مطابق (${result.matchCount})',
                        color: Colors.green,
                      ),
                      _StatusChip(
                        label: 'فرق كمية (${result.qtyDiffCount})',
                        color: Colors.amber.shade800,
                      ),
                      _StatusChip(
                        label: 'فرق وزن (${result.weightDiffCount})',
                        color: Colors.orange.shade800,
                      ),
                      _StatusChip(
                        label: 'فرق سعر (${result.priceDiffCount})',
                        color: Colors.amber.shade700,
                      ),
                      _StatusChip(
                        label: 'ناقص (${result.missingCount})',
                        color: Colors.red.shade700,
                      ),
                      _StatusChip(
                        label: 'زيادة/غلط (${result.extraCount})',
                        color: Colors.purple.shade700,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                const Divider(height: 1),
                Expanded(
                  child: ListView.separated(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                    itemCount: result.rows.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (context, i) {
                      final row = result.rows[i];
                      return _CompareLineCard(row: row);
                    },
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _MetaChip extends StatelessWidget {
  const _MetaChip({
    required this.label,
    this.color,
    this.emphasize = false,
  });

  final String label;
  final Color? color;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    final c = color ?? context.palette.accent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: c.withValues(alpha: emphasize ? 0.14 : 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontWeight: FontWeight.w800,
          fontSize: 12.5,
          color: c,
        ),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontWeight: FontWeight.w900,
          fontSize: 12,
          color: color,
        ),
      ),
    );
  }
}

class _CompareLineCard extends StatelessWidget {
  const _CompareLineCard({required this.row});

  final InvoiceCompareRow row;

  Color get _color => switch (row.kind) {
        InvoiceCompareKind.match => Colors.green.shade700,
        InvoiceCompareKind.qtyDiff => Colors.amber.shade900,
        InvoiceCompareKind.weightDiff => Colors.orange.shade800,
        InvoiceCompareKind.priceDiff => Colors.amber.shade700,
        InvoiceCompareKind.missing => Colors.red.shade700,
        InvoiceCompareKind.extra => Colors.purple.shade700,
      };

  String get _badge => switch (row.kind) {
        InvoiceCompareKind.match => 'مطابق',
        InvoiceCompareKind.qtyDiff => 'فرق كمية',
        InvoiceCompareKind.weightDiff => 'فرق وزن',
        InvoiceCompareKind.priceDiff => _priceBadge,
        InvoiceCompareKind.missing => 'ناقص',
        InvoiceCompareKind.extra => 'صنف غلط / زيادة',
      };

  String get _priceBadge {
    final d = row.priceDelta ?? 0;
    final sign = d >= 0 ? '+' : '';
    return 'فرق سعر ($sign${AppCurrency.of(d)})';
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final orderedQtyPrice = [
      row.orderedLabel ?? '—',
      if (row.orderedPrice != null) _fmtPrice(row.orderedPrice),
    ].join(' • ');
    final billedQtyPrice = [
      row.billedLabel ?? '—',
      if (row.billedPrice != null) _fmtPrice(row.billedPrice),
    ].join(' • ');

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _color.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _color.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  row.title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 14,
                    height: 1.25,
                  ),
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: _color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _badge,
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 11,
                    color: _color,
                  ),
                ),
              ),
            ],
          ),
          if (row.barcode != null && row.barcode!.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              row.barcode!,
              textDirection: TextDirection.ltr,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: palette.muted,
                fontFamily: 'monospace',
              ),
            ),
          ],
          const SizedBox(height: 8),
          LayoutBuilder(builder: (context, c) {
            final wide = c.maxWidth >= 520;
            final cells = [
              _kv('المطلوب من العميل', orderedQtyPrice),
              _kv('المضروب على الكاشير', billedQtyPrice),
              _kv(
                'الفرق / الحالة',
                row.deltaLabel ??
                    (row.kind == InvoiceCompareKind.match ? '—' : ''),
              ),
            ];
            if (wide) {
              return Row(
                children: [
                  for (var i = 0; i < cells.length; i++) ...[
                    if (i > 0) const SizedBox(width: 10),
                    Expanded(child: cells[i]),
                  ],
                ],
              );
            }
            return Column(
              children: [
                for (var i = 0; i < cells.length; i++) ...[
                  if (i > 0) const SizedBox(height: 6),
                  cells[i],
                ],
              ],
            );
          }),
        ],
      ),
    );
  }

  Widget _kv(String k, String v) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            k,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              color: Colors.grey.shade700,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            v.isEmpty ? '—' : v,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w900,
            ),
          ),
        ],
      ),
    );
  }
}
