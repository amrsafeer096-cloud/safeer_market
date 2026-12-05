import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/app_currency.dart';
import '../../../../core/theme/app_palette.dart';
import '../../domain/entities/admin_order.dart';
import '../providers/admin_providers.dart';

/// Status of one compared line in «مقارنة الطلب بالسيستم».
enum InvoiceCompareKind { match, qtyDiff, weightDiff, missing, extra }

class InvoiceCompareRow {
  const InvoiceCompareRow({
    required this.kind,
    required this.title,
    this.orderedLabel,
    this.billedLabel,
    this.deltaLabel,
    this.barcode,
  });

  final InvoiceCompareKind kind;
  final String title;
  final String? orderedLabel;
  final String? billedLabel;
  final String? deltaLabel;
  final String? barcode;
}

class InvoiceCompareResult {
  const InvoiceCompareResult({
    required this.rows,
    required this.matchCount,
    required this.qtyDiffCount,
    required this.weightDiffCount,
    required this.missingCount,
    required this.extraCount,
    required this.orderedTotal,
    required this.billedTotal,
  });

  final List<InvoiceCompareRow> rows;
  final int matchCount;
  final int qtyDiffCount;
  final int weightDiffCount;
  final int missingCount;
  final int extraCount;
  final double orderedTotal;
  final double billedTotal;

  int get mismatchCount =>
      qtyDiffCount + weightDiffCount + missingCount + extraCount;

  bool get hasMismatch => mismatchCount > 0;
}

String _normCode(String? value) {
  final raw = (value ?? '').trim();
  if (raw.isEmpty) return '';
  final stripped = raw.replaceFirst(RegExp(r'^0+'), '');
  return stripped.isEmpty ? raw : stripped;
}

String _fmtQty({
  required bool isWeight,
  required double qty,
  String? unit,
  int? grams,
}) {
  if (isWeight) {
    final g = grams ?? (qty * 1000).round();
    if (g % 1000 == 0) return '${g ~/ 1000} كجم';
    if (g > 1000) {
      var t = (g / 1000).toStringAsFixed(3);
      t = t.replaceFirst(RegExp(r'0+$'), '');
      t = t.replaceFirst(RegExp(r'\.$'), '');
      return '$t كجم';
    }
    return '$g جم';
  }
  final u = (unit ?? '').trim();
  final q = qty == qty.roundToDouble() ? '${qty.round()}' : qty.toString();
  if (u.isEmpty) return q;
  return '$q $u';
}

InvoiceCompareResult buildInvoiceCompare({
  required List<AdminOrderItem> orderItems,
  required List<Map<String, dynamic>> invoiceItems,
  required double orderedTotal,
  required double billedTotal,
}) {
  const tolKg = 0.001;
  final billable = <Map<String, dynamic>>[
    for (final raw in invoiceItems)
      if (raw['is_service'] != true) Map<String, dynamic>.from(raw),
  ];
  final used = <int>{};
  final rows = <InvoiceCompareRow>[];
  var matchCount = 0;
  var qtyDiff = 0;
  var weightDiff = 0;
  var missing = 0;
  var extra = 0;

  int? findMatch(AdminOrderItem item) {
    final ob = _normCode(item.barcode);
    if (ob.isNotEmpty) {
      for (var i = 0; i < billable.length; i++) {
        if (used.contains(i)) continue;
        if (_normCode(billable[i]['barcode']?.toString()) == ob) return i;
      }
    }
    final oc = _normCode(item.itemCode);
    if (oc.isNotEmpty) {
      for (var i = 0; i < billable.length; i++) {
        if (used.contains(i)) continue;
        if (_normCode(billable[i]['item_code']?.toString()) == oc) return i;
      }
    }
    return null;
  }

  for (final item in orderItems) {
    final idx = findMatch(item);
    final orderedWeight = item.isWeighted;
    final orderedLabel = _fmtQty(
      isWeight: orderedWeight,
      qty: orderedWeight
          ? (item.weightInGrams ?? 0) / 1000.0
          : item.quantity.toDouble(),
      unit: item.unit,
      grams: item.weightInGrams,
    );
    if (idx == null) {
      missing++;
      rows.add(InvoiceCompareRow(
        kind: InvoiceCompareKind.missing,
        title: item.productName,
        orderedLabel: orderedLabel,
        billedLabel: '—',
        deltaLabel: 'ناقص من الفاتورة',
        barcode: item.barcode,
      ));
      continue;
    }
    used.add(idx);
    final inv = billable[idx];
    final invWeight = inv['is_weight'] == true;
    final invQty = switch (inv['qty']) {
      final num n => n.toDouble(),
      final String t => double.tryParse(t) ?? 0,
      _ => 0.0,
    };
    final billedLabel = _fmtQty(
      isWeight: invWeight,
      qty: invQty,
      unit: inv['unit']?.toString(),
      grams: invWeight ? (invQty * 1000).round() : null,
    );
    final title = item.productName;
    final sameWeight = orderedWeight || invWeight;
    bool matched;
    if (sameWeight) {
      final oKg = (item.weightInGrams ?? 0) / 1000.0;
      matched = (oKg - invQty).abs() <= tolKg;
    } else {
      matched = (item.quantity.toDouble() - invQty).abs() < 1e-6;
    }
    if (matched) {
      matchCount++;
      rows.add(InvoiceCompareRow(
        kind: InvoiceCompareKind.match,
        title: title,
        orderedLabel: orderedLabel,
        billedLabel: billedLabel,
        barcode: item.barcode,
      ));
    } else if (sameWeight) {
      weightDiff++;
      final oG = item.weightInGrams ?? 0;
      final bG = (invQty * 1000).round();
      final d = bG - oG;
      final delta = d >= 0 ? '+$d جم' : '$d جم';
      rows.add(InvoiceCompareRow(
        kind: InvoiceCompareKind.weightDiff,
        title: title,
        orderedLabel: orderedLabel,
        billedLabel: billedLabel,
        deltaLabel: delta,
        barcode: item.barcode,
      ));
    } else {
      qtyDiff++;
      final d = invQty - item.quantity;
      final delta = d >= 0
          ? '+${d == d.roundToDouble() ? d.round() : d}'
          : '${d == d.roundToDouble() ? d.round() : d}';
      rows.add(InvoiceCompareRow(
        kind: InvoiceCompareKind.qtyDiff,
        title: title,
        orderedLabel: orderedLabel,
        billedLabel: billedLabel,
        deltaLabel: delta,
        barcode: item.barcode,
      ));
    }
  }

  for (var i = 0; i < billable.length; i++) {
    if (used.contains(i)) continue;
    extra++;
    final inv = billable[i];
    final invWeight = inv['is_weight'] == true;
    final invQty = switch (inv['qty']) {
      final num n => n.toDouble(),
      final String t => double.tryParse(t) ?? 0,
      _ => 0.0,
    };
    rows.add(InvoiceCompareRow(
      kind: InvoiceCompareKind.extra,
      title: inv['name']?.toString() ?? 'صنف فاتورة',
      orderedLabel: '—',
      billedLabel: _fmtQty(
        isWeight: invWeight,
        qty: invQty,
        unit: inv['unit']?.toString(),
        grams: invWeight ? (invQty * 1000).round() : null,
      ),
      deltaLabel: 'صنف زيادة / غلط',
      barcode: inv['barcode']?.toString(),
    ));
  }

  int rank(InvoiceCompareKind k) => switch (k) {
        InvoiceCompareKind.missing => 0,
        InvoiceCompareKind.extra => 1,
        InvoiceCompareKind.weightDiff => 2,
        InvoiceCompareKind.qtyDiff => 3,
        InvoiceCompareKind.match => 4,
      };
  rows.sort((a, b) => rank(a.kind).compareTo(rank(b.kind)));

  return InvoiceCompareResult(
    rows: rows,
    matchCount: matchCount,
    qtyDiffCount: qtyDiff,
    weightDiffCount: weightDiff,
    missingCount: missing,
    extraCount: extra,
    orderedTotal: orderedTotal,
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
    final orderedTotal = switch (order['total_amount']) {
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
      key: const Key('invoice-compare-dialog'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      backgroundColor: palette.card,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 920, maxHeight: 720),
        child: itemsAsync.when(
          loading: () => const SizedBox(
            height: 220,
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (e, _) => Padding(
            padding: const EdgeInsets.all(24),
            child: Text('تعذر تحميل أصناف الطلب: $e'),
          ),
          data: (items) {
            if (invoiceItems.isEmpty) {
              return Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'مقارنة الطلب بالسيستم',
                      style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      invoiceCode == '—'
                          ? 'لا توجد فاتورة كاشير مربوطة بهذا الطلب بعد.'
                          : 'فاتورة $invoiceCode مسجّلة، لكن لقطة الأصناف لم تُجلب بعد. '
                              'انتظر مزامنة فوجيتسو أو شغّل:\n'
                              'python sync_orders_to_fujitsu.py --backfill-invoice-snapshots',
                      style: TextStyle(color: palette.muted, height: 1.4),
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

            final result = buildInvoiceCompare(
              orderItems: items,
              invoiceItems: invoiceItems,
              orderedTotal: orderedTotal,
              billedTotal: billedTotal,
            );
            final moneyDiff = result.billedTotal - result.orderedTotal;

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
                            'مطلوب ${AppCurrency.of(result.orderedTotal)}',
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
                        label:
                            'فرق كمية (${result.qtyDiffCount})',
                        color: Colors.amber.shade800,
                      ),
                      _StatusChip(
                        label:
                            'فرق وزن (${result.weightDiffCount})',
                        color: Colors.orange.shade800,
                      ),
                      _StatusChip(
                        label: 'ناقص (${result.missingCount})',
                        color: Colors.red.shade700,
                      ),
                      _StatusChip(
                        label:
                            'زيادة/غلط (${result.extraCount})',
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
        InvoiceCompareKind.missing => Colors.red.shade700,
        InvoiceCompareKind.extra => Colors.purple.shade700,
      };

  String get _badge => switch (row.kind) {
        InvoiceCompareKind.match => 'مطابق',
        InvoiceCompareKind.qtyDiff => 'فرق كمية',
        InvoiceCompareKind.weightDiff => 'فرق وزن',
        InvoiceCompareKind.missing => 'ناقص',
        InvoiceCompareKind.extra => 'صنف غلط / زيادة',
      };

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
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
              _kv('المطلوب من العميل', row.orderedLabel ?? '—'),
              _kv('المضروب على الكاشير', row.billedLabel ?? '—'),
              _kv('الفرق / الحالة', row.deltaLabel ?? (row.kind == InvoiceCompareKind.match ? '—' : '')),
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
