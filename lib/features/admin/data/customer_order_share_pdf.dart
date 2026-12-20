import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart' hide TextDirection;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../../home/domain/entities/product.dart';
import '../domain/customer_share_totals.dart';
import '../domain/prep_receipt.dart';

/// Customer-facing shareable order card (A4-ish, not thermal).
///
/// Arabic shaping: build with `--dart-define=use_arabic=true` so the pdf
/// package uses its legacy Arabic converter (fixes ي after د/ر → ه).
abstract final class CustomerOrderSharePdf {
  static const brand = 'سفير ماركت';
  static final royal = PdfColor.fromInt(0xFF1E3A8A);
  static final blue = PdfColor.fromInt(0xFF1D4ED8);
  static final red = PdfColor.fromInt(0xFFDC2626);
  static final softBlue = PdfColor.fromInt(0xFFEFF6FF);
  static final border = PdfColor.fromInt(0xFFE2E8F0);
  static final zebra = PdfColor.fromInt(0xFFF8FAFC);
  static final muted = PdfColor.fromInt(0xFF64748B);

  static const thumbSize = 52.0;
  static const thumbPad = 4.0;

  static String _money(num v) => v.toStringAsFixed(2);

  static String fileName(PrepReceipt receipt) {
    final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    final no = (receipt.fujitsuOrderId ?? receipt.receiptNumber)
        .replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
    return 'safeer_order_$no$stamp.pdf';
  }

  static Future<Map<String, pw.ImageProvider>> _loadProductImages(
    PrepReceipt receipt,
  ) async {
    final out = <String, pw.ImageProvider>{};
    final urls = <String>{
      for (final item in receipt.items)
        if (Product.isValidImageUrl(item.imageUrl)) item.imageUrl!.trim(),
    };
    await Future.wait(urls.map((url) async {
      try {
        final res = await http
            .get(Uri.parse(url))
            .timeout(const Duration(seconds: 8));
        if (res.statusCode >= 200 &&
            res.statusCode < 300 &&
            res.bodyBytes.isNotEmpty) {
          out[url] = pw.MemoryImage(res.bodyBytes);
        }
      } catch (_) {}
    }));
    return out;
  }

  static pw.Widget _thumb(pw.ImageProvider? image) {
    final inner = thumbSize - (thumbPad * 2);
    return pw.Container(
      width: thumbSize,
      height: thumbSize,
      padding: const pw.EdgeInsets.all(thumbPad),
      decoration: pw.BoxDecoration(
        color: PdfColors.white,
        borderRadius: pw.BorderRadius.circular(10),
        border: pw.Border.all(color: border, width: 0.8),
      ),
      alignment: pw.Alignment.center,
      child: image == null
          ? pw.Container(
              width: inner * 0.42,
              height: inner * 0.42,
              decoration: pw.BoxDecoration(
                color: PdfColor.fromInt(0xFFE2E8F0),
                borderRadius: pw.BorderRadius.circular(4),
              ),
            )
          : pw.SizedBox(
              width: inner,
              height: inner,
              child: pw.Image(
                image,
                fit: pw.BoxFit.contain,
                width: inner,
                height: inner,
              ),
            ),
    );
  }

  static pw.Widget _qtyBadge(String label, pw.Font bold) {
    return pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: pw.BoxDecoration(
        color: softBlue,
        borderRadius: pw.BorderRadius.circular(12),
      ),
      child: pw.Text(
        label,
        maxLines: 1,
        style: pw.TextStyle(font: bold, fontSize: 9, color: royal),
        textAlign: pw.TextAlign.center,
      ),
    );
  }

  static Future<Uint8List> buildBytes(
    PrepReceipt receipt, {
    CustomerShareTotals? totals,
  }) async {
    final t = totals ?? CustomerShareTotals.estimate(receipt);
    final font = await PdfGoogleFonts.tajawalRegular();
    final bold = await PdfGoogleFonts.tajawalBold();
    final theme = pw.ThemeData.withFont(base: font, bold: bold);
    final when = DateFormat('dd/MM/yyyy hh:mm a').format(receipt.createdAt);
    final orderNo = receipt.fujitsuOrderId ?? receipt.receiptNumber;
    final images = await _loadProductImages(receipt);

    final doc = pw.Document(theme: theme);
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(22, 20, 22, 22),
        textDirection: pw.TextDirection.rtl,
        theme: theme,
        build: (context) => [
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.symmetric(horizontal: 18, vertical: 16),
            decoration: pw.BoxDecoration(
              color: softBlue,
              borderRadius: pw.BorderRadius.circular(14),
              border: pw.Border.all(color: blue, width: 1),
            ),
            child: pw.Column(
              children: [
                pw.Text(
                  brand,
                  style: pw.TextStyle(font: bold, fontSize: 22, color: royal),
                ),
                pw.SizedBox(height: 6),
                pw.Text(
                  'يسرنا مشاركتك الطلب الخاص بك يوم $when',
                  textAlign: pw.TextAlign.center,
                  style: pw.TextStyle(font: font, fontSize: 11),
                ),
                pw.SizedBox(height: 4),
                pw.Text(
                  'رقم الطلب: $orderNo',
                  style: pw.TextStyle(font: bold, fontSize: 12, color: red),
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 14),
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.all(12),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: border),
              borderRadius: pw.BorderRadius.circular(12),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                pw.Text(
                  receipt.customerName ?? 'عميل',
                  style: pw.TextStyle(font: bold, fontSize: 13),
                ),
                pw.SizedBox(height: 4),
                pw.Text(
                  receipt.address ?? '—',
                  style: pw.TextStyle(font: font, fontSize: 10.5, color: muted),
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 14),
          pw.Text(
            'أصناف الطلب',
            style: pw.TextStyle(font: bold, fontSize: 12, color: royal),
          ),
          pw.SizedBox(height: 8),
          pw.Container(
            decoration: pw.BoxDecoration(
              borderRadius: pw.BorderRadius.circular(12),
              border: pw.Border.all(color: border, width: 0.8),
            ),
            child: pw.ClipRRect(
              horizontalRadius: 12,
              verticalRadius: 12,
              child: pw.Table(
                border: const pw.TableBorder(),
                columnWidths: {
                  0: const pw.FixedColumnWidth(26),
                  1: const pw.FlexColumnWidth(3.6),
                  2: const pw.FixedColumnWidth(88),
                  3: const pw.FixedColumnWidth(72),
                  4: const pw.FixedColumnWidth(72),
                },
                children: [
                  pw.TableRow(
                    decoration: pw.BoxDecoration(color: royal),
                    children: [
                      for (final h in [
                        '#',
                        'الصنف',
                        'الكمية / الوزن',
                        'السعر (ج.م)',
                        'الإجمالي (ج.م)',
                      ])
                        pw.Padding(
                          padding: const pw.EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 10,
                          ),
                          child: pw.Text(
                            h,
                            style: pw.TextStyle(
                              font: bold,
                              fontSize: 8.5,
                              color: PdfColors.white,
                            ),
                            textAlign: pw.TextAlign.center,
                            maxLines: 1,
                          ),
                        ),
                    ],
                  ),
                  for (var i = 0; i < receipt.items.length; i++)
                    pw.TableRow(
                      decoration: pw.BoxDecoration(
                        color: i.isOdd ? zebra : PdfColors.white,
                      ),
                      verticalAlignment: pw.TableCellVerticalAlignment.middle,
                      children: [
                        _cell('${i + 1}', bold, color: blue),
                        pw.Padding(
                          padding: const pw.EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 8,
                          ),
                          child: pw.Row(
                            crossAxisAlignment: pw.CrossAxisAlignment.center,
                            children: [
                              _thumb(
                                Product.isValidImageUrl(
                                        receipt.items[i].imageUrl)
                                    ? images[receipt.items[i].imageUrl!.trim()]
                                    : null,
                              ),
                              pw.SizedBox(width: 8),
                              pw.Expanded(
                                child: pw.Text(
                                  receipt.items[i].productName,
                                  style: pw.TextStyle(
                                    font: bold,
                                    fontSize: 11,
                                  ),
                                  textAlign: pw.TextAlign.right,
                                ),
                              ),
                            ],
                          ),
                        ),
                        pw.Padding(
                          padding: const pw.EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 8,
                          ),
                          child: pw.Center(
                            child: _qtyBadge(
                              receipt.items[i].quantityLabel,
                              bold,
                            ),
                          ),
                        ),
                        _moneyCell(
                          _money(receipt.items[i].unitPrice),
                          font,
                        ),
                        _moneyCell(
                          _money(receipt.items[i].lineTotal),
                          bold,
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
          pw.SizedBox(height: 14),
          pw.Container(
            width: double.infinity,
            padding: const pw.EdgeInsets.all(14),
            decoration: pw.BoxDecoration(
              color: softBlue,
              borderRadius: pw.BorderRadius.circular(12),
              border: pw.Border.all(color: blue, width: 0.9),
            ),
            child: pw.Column(
              children: [
                pw.Text(
                  t.note,
                  textAlign: pw.TextAlign.center,
                  style: pw.TextStyle(
                    font: bold,
                    fontSize: 9,
                    color: t.isFinal ? royal : red,
                  ),
                ),
                pw.SizedBox(height: 6),
                _total(
                  'رسوم التوصيل',
                  '${_money(t.deliveryFee)} ج.م',
                  font,
                  bold,
                ),
                _total(
                  'الإجمالي قبل الخصم',
                  '${_money(t.grossTotal)} ج.م',
                  font,
                  bold,
                ),
                _total(
                  'الخصومات',
                  t.discounts > 0.005 ? '- ${_money(t.discounts)} ج.م' : '0.00 ج.م',
                  font,
                  bold,
                ),
                pw.SizedBox(height: 4),
                pw.Container(height: 0.8, color: blue),
                pw.SizedBox(height: 4),
                _total(
                  'الصافي النهائي المطلوب',
                  '${_money(t.netTotal)} ج.م',
                  bold,
                  bold,
                  large: true,
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return doc.save();
  }

  static pw.Widget _cell(
    String text,
    pw.Font font, {
    PdfColor? color,
  }) =>
      pw.Padding(
        padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        child: pw.Text(
          text,
          style: pw.TextStyle(font: font, fontSize: 9, color: color),
          textAlign: pw.TextAlign.center,
          maxLines: 1,
        ),
      );

  static pw.Widget _moneyCell(String text, pw.Font font) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        child: pw.Text(
          text,
          style: pw.TextStyle(font: font, fontSize: 9.5),
          textAlign: pw.TextAlign.center,
          maxLines: 1,
        ),
      );

  static pw.Widget _total(
    String label,
    String value,
    pw.Font font,
    pw.Font bold, {
    bool large = false,
  }) =>
      pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 3),
        child: pw.Row(
          children: [
            pw.Expanded(
              child: pw.Text(
                label,
                style: pw.TextStyle(
                  font: large ? bold : font,
                  fontSize: large ? 12 : 10,
                ),
              ),
            ),
            pw.Text(
              value,
              style: pw.TextStyle(
                font: bold,
                fontSize: large ? 13 : 10,
                color: large ? red : blue,
              ),
              maxLines: 1,
            ),
          ],
        ),
      );

  static Future<void> print(PrepReceipt receipt, {Uint8List? bytes}) async {
    final data = bytes ?? await buildBytes(receipt);
    await Printing.layoutPdf(
      onLayout: (_) async => data,
      name: fileName(receipt),
    );
  }

  static Future<void> share(PrepReceipt receipt, {Uint8List? bytes}) async {
    final data = bytes ?? await buildBytes(receipt);
    final name = fileName(receipt);
    if (kIsWeb) {
      await Printing.sharePdf(bytes: data, filename: name);
      return;
    }
    await SharePlus.instance.share(
      ShareParams(
        files: [
          XFile.fromData(data, mimeType: 'application/pdf', name: name),
        ],
        subject: 'طلب $brand',
        fileNameOverrides: [name],
      ),
    );
  }
}
