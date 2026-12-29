import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:barcode_widget/barcode_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/backend/hub_backend.dart';
import '../../../../core/web/web_file_download.dart';
import '../../data/order_fujitsu_invoice_service.dart';

// «استخراج فاتورة السيستم» — the exact finalized Fujitsu cashier receipt.
// Model, 80mm preview widget and 80mm PDF builder live together here so the
// layout can be pixel-matched to the real POS slip in one place.

class FujitsuReceiptLine {
  const FujitsuReceiptLine({
    required this.seq,
    required this.name,
    required this.qty,
    required this.unitPrice,
    required this.discount,
    required this.lineTotal,
    this.barcode,
    this.itemCode,
    this.unit,
    this.isWeight = false,
    this.isService = false,
  });

  factory FujitsuReceiptLine.fromJson(Map<String, dynamic> j) =>
      FujitsuReceiptLine(
        seq: _int(j['seq']),
        name: '${j['name'] ?? ''}'.trim(),
        qty: _num(j['qty']),
        unitPrice: _num(j['unit_price']),
        discount: _num(j['discount']),
        lineTotal: _num(j['line_total']),
        barcode: _str(j['barcode']),
        itemCode: _str(j['item_code']),
        unit: _str(j['unit']),
        isWeight: j['is_weight'] == true,
        isService: j['is_service'] == true,
      );

  final int seq;
  final String name;
  final double qty;
  final double unitPrice;
  final double discount;
  final double lineTotal;
  final String? barcode;
  final String? itemCode;
  final String? unit;
  final bool isWeight;
  final bool isService;

  String get qtyLabel => isWeight
      ? qty.toStringAsFixed(3)
      : (qty == qty.roundToDouble()
          ? qty.toStringAsFixed(0)
          : qty.toStringAsFixed(3));

  /// «سفير خدمة توصيل» — billed as a service line on the cashier.
  bool get isDelivery =>
      isService ||
      (barcode ?? '').replaceAll(RegExp(r'\D'), '') == deliveryServiceBarcode;

  /// Before any line discount.
  double get grossTotal => unitPrice * qty;
}

/// Barcode of the delivery service item on the Fujitsu POS.
const deliveryServiceBarcode = '2011710000103';

class FujitsuReceiptPayment {
  const FujitsuReceiptPayment({required this.method, required this.paid});

  factory FujitsuReceiptPayment.fromJson(Map<String, dynamic> j) =>
      FujitsuReceiptPayment(
        method: '${j['method'] ?? ''}'.trim(),
        paid: _num(j['paid'] ?? j['amount']),
      );

  final String method;
  final double paid;
}

class FujitsuSystemReceipt {
  const FujitsuSystemReceipt({
    required this.invoiceCode,
    required this.storeName,
    required this.receiptNo,
    required this.lines,
    required this.payments,
    required this.headerLines,
    required this.footerLines,
    required this.lineCount,
    required this.qtyTotal,
    required this.subtotal,
    required this.discounts,
    required this.netTotal,
    required this.tendered,
    required this.change,
    this.branchName,
    this.terminal,
    this.issuedAt,
    this.cashierNo,
    this.cashierName,
    this.customerNo,
    this.customerName,
    this.vat,
    this.rounding = 0,
    this.source,
  });

  factory FujitsuSystemReceipt.fromJson(Map<String, dynamic> j) {
    final totals = j['totals'] is Map
        ? Map<String, dynamic>.from(j['totals'] as Map)
        : const <String, dynamic>{};
    List<Map<String, dynamic>> maps(Object? raw) => raw is List
        ? [
            for (final e in raw)
              if (e is Map) Map<String, dynamic>.from(e),
          ]
        : const [];
    List<String> texts(Object? raw) => raw is List
        ? [
            for (final e in raw)
              if ('$e'.trim().isNotEmpty) '$e'.trim(),
          ]
        : const [];
    final vat = totals['vat'];
    return FujitsuSystemReceipt(
      invoiceCode: '${j['invoice_code'] ?? ''}',
      storeName: _str(j['store_name']) ?? 'سفير ماركت',
      branchName: _str(j['branch_name']),
      receiptNo: _int(j['receipt_no']),
      terminal: j['terminal'] == null ? null : _int(j['terminal']),
      issuedAt: DateTime.tryParse('${j['issued_at'] ?? ''}'),
      cashierNo: j['cashier_no'] == null ? null : _int(j['cashier_no']),
      cashierName: _str(j['cashier_name']),
      customerNo: j['customer_no'] == null ? null : _int(j['customer_no']),
      customerName: _str(j['customer_name']),
      headerLines: texts(j['header_lines']),
      footerLines: texts(j['footer_lines']),
      lines: maps(j['lines']).map(FujitsuReceiptLine.fromJson).toList(),
      payments:
          maps(j['payments']).map(FujitsuReceiptPayment.fromJson).toList(),
      lineCount: _int(totals['line_count']),
      qtyTotal: _num(totals['qty_total']),
      subtotal: _num(totals['subtotal']),
      discounts:
          _num(totals['line_discounts']) + _num(totals['invoice_discount']),
      vat: vat == null ? null : _num(vat),
      rounding: _num(totals['rounding']),
      netTotal: _num(totals['net_total']),
      tendered: _num(j['tendered']),
      change: _num(j['change']),
      source: _str(j['source']),
    );
  }

  final String invoiceCode;
  final String storeName;
  final String? branchName;
  final int receiptNo;
  final int? terminal;
  final DateTime? issuedAt;
  final int? cashierNo;
  final String? cashierName;
  final int? customerNo;
  final String? customerName;
  final List<String> headerLines;
  final List<String> footerLines;
  final List<FujitsuReceiptLine> lines;
  final List<FujitsuReceiptPayment> payments;
  final int lineCount;
  final double qtyTotal;
  final double subtotal;
  final double discounts;
  final double? vat;
  final double rounding;
  final double netTotal;
  final double tendered;
  final double change;
  final String? source;

  String get cashierLabel => [
        if (cashierNo != null) '$cashierNo',
        if (cashierName != null) cashierName!,
      ].join(' - ');

  String? get customerLabel {
    final parts = [
      if (customerName != null) customerName!,
      if (customerNo != null) '($customerNo)',
    ];
    return parts.isEmpty ? null : parts.join(' ');
  }

  String get dateLabel => issuedAt == null
      ? '—'
      : DateFormat('dd/MM/yyyy  HH:mm').format(issuedAt!);

  String get fileStem =>
      'fatora_${receiptNo}_${invoiceCode.replaceAll('/', '-')}';

  List<FujitsuReceiptLine> get productLines =>
      [for (final l in lines) if (!l.isDelivery) l];

  List<FujitsuReceiptLine> get deliveryLines =>
      [for (final l in lines) if (l.isDelivery) l];

  /// What the cashier charged for delivery (after any discount on it).
  double get deliveryCharged =>
      deliveryLines.fold(0.0, (sum, l) => sum + l.lineTotal);

  /// Delivery before discount, so `subtotal − discounts = net`.
  double get deliveryGross =>
      deliveryLines.fold(0.0, (sum, l) => sum + l.grossTotal);

  /// The finalized lines in the `orders.fujitsu_invoice_items` shape used by
  /// «مقارنة الطلب بالسيستم» (delivery flagged as a service line).
  List<Map<String, dynamic>> get compareItems => [
        for (final l in lines)
          {
            'name': l.name,
            'barcode': l.barcode,
            'item_code': l.itemCode,
            'qty': l.qty,
            'unit': l.unit,
            'is_weight': l.isWeight,
            'base_unit_price': l.unitPrice,
            'unit_price': l.qty == 0 ? l.unitPrice : l.lineTotal / l.qty,
            'line_discount': l.discount,
            'line_total': l.lineTotal,
            'is_promo': l.discount > 0.005,
            'is_service': l.isDelivery || l.isService,
          },
      ];
}

double _num(Object? v) => switch (v) {
      final num n => n.toDouble(),
      final String s => double.tryParse(s) ?? 0,
      _ => 0,
    };

int _int(Object? v) => _num(v).round();

String? _str(Object? v) {
  final s = v?.toString().trim() ?? '';
  return s.isEmpty ? null : s;
}

String _money(num v) => v.toStringAsFixed(2);

/// Loads the receipt: live from the hub (LAN → Fujitsu) when available,
/// otherwise the bridge-cached `orders.pos_receipt_snapshot`.
/// Returns null while the cashier has not posted the invoice yet.
Future<FujitsuSystemReceipt?> fetchFujitsuSystemReceipt(String orderId) async {
  final hub = HubApi.instance;
  Object? hubError;
  var hubRejected = false;
  if (hub.usable) {
    try {
      final raw = await hub.get('/api/orders/$orderId/system-receipt');
      if (raw is Map && raw['ready'] == true) {
        return FujitsuSystemReceipt.fromJson(Map<String, dynamic>.from(raw));
      }
      if (hub.cloudKnownOffline) return null;
      if (raw is Map && raw['reason'] == 'not_posted_yet') hubRejected = true;
    } catch (error) {
      if (hub.cloudKnownOffline) rethrow;
      hubError = error;
    }
  }
  try {
    final client = Supabase.instance.client;
    final row = await client
        .from('orders')
        .select('fujitsu_invoice_code, pos_receipt_snapshot')
        .eq('id', orderId)
        .maybeSingle();
    final code = _str(row?['fujitsu_invoice_code']);
    if (code == null) return null;
    bool usable(Object? snap) =>
        snap is Map &&
        snap['ready'] == true &&
        (_str(snap['invoice_code']) ?? code) == code;
    final snap = row?['pos_receipt_snapshot'];
    if (usable(snap) && (snap as Map)['finalized'] == true) {
      return FujitsuSystemReceipt.fromJson(Map<String, dynamic>.from(snap));
    }
    try {
      final stored = await client
          .from('order_fujitsu_invoices')
          .select('receipt, match_status')
          .eq('order_id', orderId)
          .maybeSingle();
      final receipt = stored?['receipt'];
      if (stored?['match_status'] != 'unlinked' && usable(receipt)) {
        return FujitsuSystemReceipt.fromJson(
            Map<String, dynamic>.from(receipt as Map));
      }
    } catch (_) {
      // Table not migrated yet.
    }
    if (usable(snap) && !hubRejected) {
      return FujitsuSystemReceipt.fromJson(Map<String, dynamic>.from(snap as Map));
    }
    return null;
  } catch (error) {
    throw hubError ?? error;
  }
}

Future<void> showFujitsuSystemReceiptDialog(
  BuildContext context, {
  required Map<String, dynamic> order,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _FujitsuSystemReceiptDialog(orderId: '${order['id']}'),
  );
}

class _FujitsuSystemReceiptDialog extends StatefulWidget {
  const _FujitsuSystemReceiptDialog({required this.orderId});

  final String orderId;

  @override
  State<_FujitsuSystemReceiptDialog> createState() =>
      _FujitsuSystemReceiptDialogState();
}

class _FujitsuSystemReceiptDialogState
    extends State<_FujitsuSystemReceiptDialog> {
  final _slipKey = GlobalKey();
  FujitsuSystemReceipt? _receipt;
  Object? _error;
  var _loading = true;
  var _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      var receipt = await fetchFujitsuSystemReceipt(widget.orderId);
      if (receipt == null) {
        // Older links may predate the stored snapshot.
        try {
          final pulled = await refreshOrderInvoice(widget.orderId);
          if (pulled.linked) {
            receipt = await fetchFujitsuSystemReceipt(widget.orderId);
          }
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        _receipt = receipt;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(Future<void> Function(FujitsuSystemReceipt r) job) async {
    final receipt = _receipt;
    if (receipt == null || _busy) return;
    setState(() => _busy = true);
    try {
      await job(receipt);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _print() => _run((r) async {
        try {
          await FujitsuSystemReceiptPdf.print(r);
        } catch (error) {
          _toast('تعذّرت الطباعة: $error');
        }
      });

  Future<void> _downloadPdf() => _run((r) async {
        try {
          final bytes = await FujitsuSystemReceiptPdf.buildBytes(r);
          final name = '${r.fileStem}.pdf';
          final ok = await downloadBytesToDevice(
            bytes,
            filename: name,
            mimeType: 'application/pdf',
          );
          if (!ok) await Printing.sharePdf(bytes: bytes, filename: name);
          _toast('تم تحميل PDF');
        } catch (error) {
          _toast('تعذّر تحميل PDF: $error');
        }
      });

  Future<void> _downloadPng() => _run((r) async {
        try {
          final boundary = _slipKey.currentContext?.findRenderObject()
              as RenderRepaintBoundary?;
          if (boundary == null) throw Exception('تعذّر التقاط الصورة');
          final image = await boundary.toImage(pixelRatio: 3);
          final data = await image.toByteData(format: ui.ImageByteFormat.png);
          final png = data?.buffer.asUint8List();
          if (png == null || png.isEmpty) {
            throw Exception('تعذّر التقاط الصورة');
          }
          final name = '${r.fileStem}.png';
          final ok = await downloadBytesToDevice(
            png,
            filename: name,
            mimeType: 'image/png',
          );
          if (!ok) {
            await SharePlus.instance.share(
              ShareParams(
                files: [XFile.fromData(png, mimeType: 'image/png', name: name)],
                fileNameOverrides: [name],
              ),
            );
          }
          _toast('تم تحميل الصورة');
        } catch (error) {
          _toast('تعذّر تحميل الصورة: $error');
        }
      });

  @override
  Widget build(BuildContext context) {
    final receipt = _receipt;
    final ready = receipt != null && !_busy;
    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440, maxHeight: 820),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 6),
              child: Row(
                children: [
                  const Icon(Icons.point_of_sale_rounded,
                      color: Color(0xFF4338CA)),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'فاتورة السيستم',
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 17,
                      ),
                    ),
                  ),
                  if (receipt?.source == 'snapshot')
                    const Tooltip(
                      message: 'نسخة محفوظة — السيستم غير متاح الآن',
                      child: Icon(Icons.cloud_done_outlined, size: 18),
                    ),
                  IconButton(
                    tooltip: 'تحديث',
                    onPressed: _loading || _busy ? null : _load,
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: Container(
                color: const Color(0xFFE5E7EB),
                child: _loading
                    ? const Padding(
                        padding: EdgeInsets.all(48),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    : _error != null
                        ? _Message(
                            icon: Icons.error_outline_rounded,
                            text: 'تعذّر جلب الفاتورة من السيستم\n$_error',
                          )
                        : receipt == null
                            ? const _Message(
                                icon: Icons.hourglass_top_rounded,
                                text: 'في انتظار الفاتورة على الكاشير...',
                              )
                            : SingleChildScrollView(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 16),
                                child: Center(
                                  child: RepaintBoundary(
                                    key: _slipKey,
                                    child: FujitsuSystemReceiptView(
                                      receipt: receipt,
                                    ),
                                  ),
                                ),
                              ),
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    key: const Key('system-receipt-print'),
                    onPressed: ready ? _print : null,
                    icon: const Icon(Icons.print_rounded),
                    label: const Text('طباعة الفاتورة'),
                  ),
                  OutlinedButton.icon(
                    key: const Key('system-receipt-pdf'),
                    onPressed: ready ? _downloadPdf : null,
                    icon: const Icon(Icons.picture_as_pdf_rounded),
                    label: const Text('تحميل PDF (80mm)'),
                  ),
                  OutlinedButton.icon(
                    key: const Key('system-receipt-png'),
                    onPressed: ready ? _downloadPng : null,
                    icon: const Icon(Icons.image_rounded),
                    label: const Text('تحميل صورة PNG'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('إغلاق'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 40, color: Colors.blueGrey),
          const SizedBox(height: 12),
          Text(
            text,
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

/// On-screen 80mm thermal slip (≈302 logical px), always black on white.
class FujitsuSystemReceiptView extends StatelessWidget {
  const FujitsuSystemReceiptView({super.key, required this.receipt});

  static const slipWidth = 302.0;

  final FujitsuSystemReceipt receipt;

  @override
  Widget build(BuildContext context) {
    final r = receipt;
    const ink = Colors.black;
    const base = TextStyle(color: ink, fontSize: 12, height: 1.3);
    final bold = base.copyWith(fontWeight: FontWeight.w800);
    Widget sep() => const Padding(
          padding: EdgeInsets.symmetric(vertical: 4),
          child: Text(
            '- - - - - - - - - - - - - - - - - - - - - - - - - -',
            maxLines: 1,
            overflow: TextOverflow.clip,
            textAlign: TextAlign.center,
            style: TextStyle(color: ink, fontSize: 11),
          ),
        );
    Widget kv(String k, String v, {TextStyle? style}) => Row(
          children: [
            Text(k, style: style ?? base),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                v,
                textAlign: TextAlign.left,
                style: style ?? bold,
              ),
            ),
          ],
        );

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Container(
        width: slipWidth,
        color: Colors.white,
        padding: const EdgeInsets.fromLTRB(12, 14, 12, 18),
        child: DefaultTextStyle(
          style: base,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                r.storeName,
                textAlign: TextAlign.center,
                style: bold.copyWith(fontSize: 17),
              ),
              if (r.branchName != null)
                Text(r.branchName!, textAlign: TextAlign.center, style: bold),
              for (final line in r.headerLines)
                Text(line, textAlign: TextAlign.center),
              sep(),
              kv('رقم الفاتورة', '${r.receiptNo}'),
              if (r.terminal != null) kv('الجهاز', '${r.terminal}'),
              if (r.cashierLabel.isNotEmpty) kv('الكاشير', r.cashierLabel),
              kv('التاريخ', r.dateLabel),
              if (r.customerLabel != null) kv('العميل', r.customerLabel!),
              sep(),
              Row(
                children: [
                  Expanded(child: Text('الصنف', style: bold)),
                  SizedBox(
                    width: 52,
                    child: Text('كمية', textAlign: TextAlign.center, style: bold),
                  ),
                  SizedBox(
                    width: 52,
                    child: Text('سعر', textAlign: TextAlign.center, style: bold),
                  ),
                  SizedBox(
                    width: 60,
                    child: Text('إجمالي', textAlign: TextAlign.left, style: bold),
                  ),
                ],
              ),
              const Divider(color: ink, thickness: 0.6, height: 8),
              for (final ln in r.lines)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('${ln.seq}. ${ln.name}', style: bold),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              ln.barcode ?? ln.itemCode ?? '',
                              style: base.copyWith(fontSize: 10),
                            ),
                          ),
                          SizedBox(
                            width: 52,
                            child: Text(ln.qtyLabel, textAlign: TextAlign.center),
                          ),
                          SizedBox(
                            width: 52,
                            child: Text(
                              _money(ln.unitPrice),
                              textAlign: TextAlign.center,
                            ),
                          ),
                          SizedBox(
                            width: 60,
                            child: Text(
                              _money(ln.lineTotal),
                              textAlign: TextAlign.left,
                              style: bold,
                            ),
                          ),
                        ],
                      ),
                      if (ln.discount > 0.004)
                        Text(
                          'خصم / عرض: -${_money(ln.discount)}',
                          style: base.copyWith(fontSize: 11),
                        ),
                    ],
                  ),
                ),
              sep(),
              kv('عدد الأصناف', '${r.lineCount}'),
              kv('إجمالي الكمية', r.qtyTotal.toStringAsFixed(3)),
              kv('الإجمالي', _money(r.subtotal)),
              if (r.discounts > 0.004) kv('الخصومات', '-${_money(r.discounts)}'),
              if (r.vat != null) kv('ض.ق.م', _money(r.vat!)),
              if (r.rounding.abs() > 0.004) kv('التقريب', _money(r.rounding)),
              const SizedBox(height: 4),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                decoration: BoxDecoration(border: Border.all(color: ink)),
                child: kv(
                  'الصافي',
                  _money(r.netTotal),
                  style: bold.copyWith(fontSize: 16),
                ),
              ),
              const SizedBox(height: 4),
              for (final p in r.payments) kv(p.method, _money(p.paid)),
              if (r.payments.length > 1) kv('المدفوع', _money(r.tendered)),
              kv('الباقي', _money(r.change)),
              if (r.footerLines.isNotEmpty) sep(),
              for (final line in r.footerLines)
                Text(line, textAlign: TextAlign.center),
              const SizedBox(height: 6),
              Text(
                r.invoiceCode,
                textAlign: TextAlign.center,
                style: base.copyWith(fontSize: 10),
              ),
              if (r.invoiceCode.trim().isNotEmpty) ...[
                const SizedBox(height: 4),
                Center(
                  child: Container(
                    key: const Key('system-receipt-barcode'),
                    color: Colors.white,
                    // Quiet zones so scanners lock on.
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 4,
                    ),
                    child: BarcodeWidget(
                      barcode: Barcode.code128(),
                      data: r.invoiceCode.trim(),
                      width: 230,
                      height: 46,
                      drawText: false,
                      errorBuilder: (context, error) => const SizedBox(),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 80mm thermal PDF mirroring [FujitsuSystemReceiptView].
abstract final class FujitsuSystemReceiptPdf {
  static const contentWidth = 64 * PdfPageFormat.mm;

  static const pageFormat = PdfPageFormat(
    80 * PdfPageFormat.mm,
    double.infinity,
    marginLeft: 1 * PdfPageFormat.mm,
    marginRight: 12 * PdfPageFormat.mm,
    marginTop: 2 * PdfPageFormat.mm,
    marginBottom: 4 * PdfPageFormat.mm,
  );

  static Future<Uint8List> buildBytes(FujitsuSystemReceipt r) async {
    final font = await PdfGoogleFonts.cairoRegular();
    final boldFont = await PdfGoogleFonts.cairoBold();
    final theme = pw.ThemeData.withFont(base: font, bold: boldFont);
    final base = pw.TextStyle(font: font, fontSize: 8);
    final bold = pw.TextStyle(font: boldFont, fontSize: 8);

    pw.Widget sep() => pw.Padding(
          padding: const pw.EdgeInsets.symmetric(vertical: 2),
          child: pw.Divider(thickness: 0.4, color: PdfColors.grey700),
        );
    pw.Widget kv(String k, String v, {pw.TextStyle? style}) => pw.Row(
          children: [
            pw.Text(k, style: style ?? base),
            pw.SizedBox(width: 4),
            pw.Expanded(
              child: pw.Text(
                v,
                textAlign: pw.TextAlign.left,
                style: style ?? bold,
              ),
            ),
          ],
        );
    pw.Widget cell(String text, double width,
            {pw.TextStyle? style, pw.TextAlign align = pw.TextAlign.center}) =>
        pw.SizedBox(
          width: width,
          child: pw.Text(text, style: style ?? base, textAlign: align),
        );

    final doc = pw.Document(theme: theme);
    doc.addPage(
      pw.Page(
        pageFormat: pageFormat,
        textDirection: pw.TextDirection.rtl,
        theme: theme,
        build: (context) => pw.Center(
          child: pw.ConstrainedBox(
            constraints: const pw.BoxConstraints(maxWidth: contentWidth),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                pw.Text(
                  r.storeName,
                  textAlign: pw.TextAlign.center,
                  style: bold.copyWith(fontSize: 11),
                ),
                if (r.branchName != null)
                  pw.Text(r.branchName!,
                      textAlign: pw.TextAlign.center, style: bold),
                for (final line in r.headerLines)
                  pw.Text(line, textAlign: pw.TextAlign.center, style: base),
                sep(),
                kv('رقم الفاتورة', '${r.receiptNo}'),
                if (r.terminal != null) kv('الجهاز', '${r.terminal}'),
                if (r.cashierLabel.isNotEmpty) kv('الكاشير', r.cashierLabel),
                kv('التاريخ', r.dateLabel),
                if (r.customerLabel != null) kv('العميل', r.customerLabel!),
                sep(),
                pw.Row(
                  children: [
                    pw.Expanded(child: pw.Text('الصنف', style: bold)),
                    cell('كمية', 34, style: bold),
                    cell('سعر', 34, style: bold),
                    cell('إجمالي', 40, style: bold, align: pw.TextAlign.left),
                  ],
                ),
                pw.Divider(thickness: 0.6, height: 4),
                for (final ln in r.lines)
                  pw.Padding(
                    padding: const pw.EdgeInsets.only(bottom: 2),
                    child: pw.Column(
                      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                      children: [
                        pw.Text('${ln.seq}. ${ln.name}', style: bold),
                        pw.Row(
                          children: [
                            pw.Expanded(
                              child: pw.Text(
                                ln.barcode ?? ln.itemCode ?? '',
                                style: base.copyWith(fontSize: 6.5),
                              ),
                            ),
                            cell(ln.qtyLabel, 34),
                            cell(_money(ln.unitPrice), 34),
                            cell(_money(ln.lineTotal), 40,
                                style: bold, align: pw.TextAlign.left),
                          ],
                        ),
                        if (ln.discount > 0.004)
                          pw.Text(
                            'خصم / عرض: -${_money(ln.discount)}',
                            style: base.copyWith(fontSize: 7),
                          ),
                      ],
                    ),
                  ),
                sep(),
                kv('عدد الأصناف', '${r.lineCount}'),
                kv('إجمالي الكمية', r.qtyTotal.toStringAsFixed(3)),
                kv('الإجمالي', _money(r.subtotal)),
                if (r.discounts > 0.004)
                  kv('الخصومات', '-${_money(r.discounts)}'),
                if (r.vat != null) kv('ض.ق.م', _money(r.vat!)),
                if (r.rounding.abs() > 0.004)
                  kv('التقريب', _money(r.rounding)),
                pw.SizedBox(height: 2),
                pw.Container(
                  padding: const pw.EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 3,
                  ),
                  decoration: pw.BoxDecoration(border: pw.Border.all(width: 1)),
                  child: kv(
                    'الصافي',
                    _money(r.netTotal),
                    style: bold.copyWith(fontSize: 11),
                  ),
                ),
                pw.SizedBox(height: 2),
                for (final p in r.payments) kv(p.method, _money(p.paid)),
                if (r.payments.length > 1) kv('المدفوع', _money(r.tendered)),
                kv('الباقي', _money(r.change)),
                if (r.footerLines.isNotEmpty) sep(),
                for (final line in r.footerLines)
                  pw.Text(line, textAlign: pw.TextAlign.center, style: base),
                pw.SizedBox(height: 3),
                pw.Text(
                  r.invoiceCode,
                  textAlign: pw.TextAlign.center,
                  style: base.copyWith(fontSize: 6.5),
                ),
                if (r.invoiceCode.trim().isNotEmpty) ...[
                  pw.SizedBox(height: 2),
                  pw.Center(
                    child: pw.Padding(
                      padding: const pw.EdgeInsets.symmetric(
                        horizontal: 4 * PdfPageFormat.mm,
                        vertical: 1 * PdfPageFormat.mm,
                      ),
                      child: pw.BarcodeWidget(
                        barcode: Barcode.code128(),
                        data: r.invoiceCode.trim(),
                        width: 54 * PdfPageFormat.mm,
                        height: 11 * PdfPageFormat.mm,
                        drawText: false,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return doc.save();
  }

  static Future<void> print(FujitsuSystemReceipt r) async {
    final bytes = await buildBytes(r);
    await Printing.layoutPdf(
      onLayout: (_) async => bytes,
      name: 'فاتورة-${r.receiptNo}',
      format: const PdfPageFormat(
        72 * PdfPageFormat.mm,
        double.infinity,
        marginAll: 0,
      ),
      forceCustomPrintPaper: true,
    );
  }
}
