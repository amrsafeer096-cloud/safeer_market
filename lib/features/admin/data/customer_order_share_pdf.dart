import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:intl/intl.dart' hide TextDirection;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../domain/prep_receipt.dart';

/// Customer-facing shareable order card (A4-ish, not thermal).
abstract final class CustomerOrderSharePdf {
  static const brand = 'سفير ماركت';
  static final blue = PdfColor.fromInt(0xFF1D4ED8);
  static final red = PdfColor.fromInt(0xFFDC2626);
  static final softBlue = PdfColor.fromInt(0xFFEFF6FF);
  static final border = PdfColor.fromInt(0xFFCBD5E1);
  static final zebra = PdfColor.fromInt(0xFFF8FAFC);

  static String _money(num v) => v.toStringAsFixed(2);

  static Future<Uint8List> buildBytes(PrepReceipt receipt) async {
    final font = await PdfGoogleFonts.cairoRegular();
    final bold = await PdfGoogleFonts.cairoBold();
    final theme = pw.ThemeData.withFont(base: font, bold: bold);
    final when = DateFormat('dd/MM/yyyy hh:mm a').format(receipt.createdAt);
    final orderNo = receipt.fujitsuOrderId ?? receipt.receiptNumber;

    final doc = pw.Document(theme: theme);
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        textDirection: pw.TextDirection.rtl,
        theme: theme,
        build: (context) => [
          pw.Container(
            padding: const pw.EdgeInsets.all(16),
            decoration: pw.BoxDecoration(
              color: softBlue,
              borderRadius: pw.BorderRadius.circular(12),
              border: pw.Border.all(color: blue, width: 1),
            ),
            child: pw.Column(
              children: [
                pw.Text(
                  brand,
                  style: pw.TextStyle(font: bold, fontSize: 22, color: blue),
                ),
                pw.SizedBox(height: 6),
                pw.Text(
                  'يسرُّنا مشاركتك الطلب الخاص بك يوم $when',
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
            padding: const pw.EdgeInsets.all(12),
            decoration: pw.BoxDecoration(
              border: pw.Border.all(color: border),
              borderRadius: pw.BorderRadius.circular(10),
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
                  style: pw.TextStyle(font: font, fontSize: 10.5),
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 14),
          pw.Text(
            'أصناف الطلب',
            style: pw.TextStyle(font: bold, fontSize: 12, color: blue),
          ),
          pw.SizedBox(height: 6),
          pw.Table(
            border: pw.TableBorder.all(color: border, width: 0.5),
            columnWidths: {
              0: const pw.FixedColumnWidth(28),
              1: const pw.FlexColumnWidth(3),
              2: const pw.FlexColumnWidth(1.3),
              3: const pw.FlexColumnWidth(1.2),
              4: const pw.FlexColumnWidth(1.2),
            },
            children: [
              pw.TableRow(
                decoration: pw.BoxDecoration(color: blue),
                children: [
                  for (final h in [
                    '#',
                    'الصنف',
                    'الكمية / الوزن',
                    'سعر الوحدة',
                    'الإجمالي',
                  ])
                    pw.Padding(
                      padding: const pw.EdgeInsets.symmetric(
                          horizontal: 4, vertical: 6),
                      child: pw.Text(
                        h,
                        style: pw.TextStyle(
                            font: bold, fontSize: 9, color: PdfColors.white),
                        textAlign: pw.TextAlign.center,
                      ),
                    ),
                ],
              ),
              for (var i = 0; i < receipt.items.length; i++)
                pw.TableRow(
                  decoration: pw.BoxDecoration(
                    color: i.isOdd ? zebra : PdfColors.white,
                  ),
                  children: [
                    _cell('${i + 1}', font),
                    _cell(receipt.items[i].productName, font, start: true),
                    _cell(receipt.items[i].quantityLabel, font),
                    _cell(_money(receipt.items[i].unitPrice), font),
                    _cell(_money(receipt.items[i].lineTotal), bold),
                  ],
                ),
            ],
          ),
          pw.SizedBox(height: 14),
          pw.Container(
            padding: const pw.EdgeInsets.all(12),
            decoration: pw.BoxDecoration(
              color: softBlue,
              borderRadius: pw.BorderRadius.circular(10),
              border: pw.Border.all(color: blue, width: 0.8),
            ),
            child: pw.Column(
              children: [
                _total('إجمالي المنتجات', _money(receipt.itemsTotal), font, bold),
                _total('رسوم التوصيل', _money(receipt.deliveryFee), font, bold),
                pw.Divider(color: blue, thickness: 0.6),
                _total(
                  'الإجمالي النهائي',
                  _money(receipt.totalAmount),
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

  static pw.Widget _cell(String text, pw.Font font, {bool start = false}) =>
      pw.Padding(
        padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 5),
        child: pw.Text(
          text,
          style: pw.TextStyle(font: font, fontSize: 8.5),
          textAlign: start ? pw.TextAlign.right : pw.TextAlign.center,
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
            ),
          ],
        ),
      );

  static String _name(PrepReceipt receipt) {
    final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    final no = (receipt.fujitsuOrderId ?? receipt.receiptNumber)
        .replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
    return 'safeer_order_$no$stamp.pdf';
  }

  static Future<void> share(PrepReceipt receipt) async {
    final bytes = await buildBytes(receipt);
    final name = _name(receipt);
    if (kIsWeb) {
      await Printing.sharePdf(bytes: bytes, filename: name);
      return;
    }
    await SharePlus.instance.share(
      ShareParams(
        files: [
          XFile.fromData(bytes, mimeType: 'application/pdf', name: name),
        ],
        subject: 'طلب $brand',
        fileNameOverrides: [name],
      ),
    );
  }
}
