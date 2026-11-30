import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:intl/intl.dart' hide TextDirection;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../domain/prep_receipt.dart';

/// Customer-facing invoice PDF (no QR) for reports — RTL Arabic.
abstract final class InvoicePdf {
  static const _brand = 'سفير ماركت';
  static final _accent = PdfColor.fromInt(0xFF0F766E);
  static final _headerBg = PdfColor.fromInt(0xFF134E4A);
  static final _soft = PdfColor.fromInt(0xFFE6F4F2);
  static final _border = PdfColor.fromInt(0xFFCBD5E1);
  static final _zebra = PdfColor.fromInt(0xFFF8FAFC);

  static String _money(num value) => value.toStringAsFixed(2);

  static Future<Uint8List> buildBytes(PrepReceipt receipt) async {
    final font = await PdfGoogleFonts.cairoRegular();
    final bold = await PdfGoogleFonts.cairoBold();
    final theme = pw.ThemeData.withFont(base: font, bold: bold);
    final when = DateFormat('dd/MM/yyyy hh:mm a').format(receipt.createdAt);
    final orderNo = receipt.fujitsuOrderId ?? receipt.receiptNumber;
    final generatedAt =
        DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now());

    final doc = pw.Document(theme: theme);
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(28, 24, 28, 28),
        textDirection: pw.TextDirection.rtl,
        theme: theme,
        header: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Container(
              padding: const pw.EdgeInsets.all(14),
              decoration: pw.BoxDecoration(
                color: _soft,
                borderRadius: pw.BorderRadius.circular(10),
                border: pw.Border.all(color: _accent, width: 0.9),
              ),
              child: pw.Column(
                children: [
                  pw.Text(
                    _brand,
                    style: pw.TextStyle(
                      font: bold,
                      fontSize: 20,
                      color: _headerBg,
                    ),
                  ),
                  pw.SizedBox(height: 2),
                  pw.Text(
                    'فاتورة طلب توصيل',
                    style: pw.TextStyle(
                      font: bold,
                      fontSize: 13,
                      color: _accent,
                    ),
                  ),
                  pw.SizedBox(height: 4),
                  pw.Text(
                    'رقم الطلب: $orderNo',
                    style: pw.TextStyle(font: bold, fontSize: 11),
                  ),
                ],
              ),
            ),
            pw.SizedBox(height: 10),
          ],
        ),
        footer: (context) => pw.Text(
          '$_brand  •  $generatedAt  •  صفحة ${context.pageNumber}/${context.pagesCount}',
          style: pw.TextStyle(
            font: font,
            fontSize: 9,
            color: PdfColors.grey600,
          ),
          textAlign: pw.TextAlign.center,
        ),
        build: (context) {
          pw.Widget kv(String label, String value) => pw.Padding(
                padding: const pw.EdgeInsets.only(bottom: 4),
                child: pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.SizedBox(
                      width: 95,
                      child: pw.Text(
                        '$label:',
                        style: pw.TextStyle(font: bold, fontSize: 10),
                      ),
                    ),
                    pw.Expanded(
                      child: pw.Text(
                        value,
                        style: pw.TextStyle(font: font, fontSize: 10),
                      ),
                    ),
                  ],
                ),
              );

          final itemRows = <pw.TableRow>[
            pw.TableRow(
              decoration: pw.BoxDecoration(color: _headerBg),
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
                      horizontal: 5,
                      vertical: 6,
                    ),
                    child: pw.Text(
                      h,
                      style: pw.TextStyle(
                        font: bold,
                        fontSize: 9,
                        color: PdfColors.white,
                      ),
                      textAlign: pw.TextAlign.center,
                    ),
                  ),
              ],
            ),
            for (var i = 0; i < receipt.items.length; i++)
              pw.TableRow(
                decoration: pw.BoxDecoration(
                  color: i.isOdd ? _zebra : PdfColors.white,
                ),
                children: [
                  _cell('${i + 1}', font),
                  _cell(receipt.items[i].productName, font, alignStart: true),
                  _cell(receipt.items[i].quantityLabel, font),
                  _cell(
                    '${_money(receipt.items[i].unitPrice)}'
                    '${receipt.items[i].isWeightBased ? ' /كجم' : ''}',
                    font,
                  ),
                  _cell(_money(receipt.items[i].lineTotal), bold),
                ],
              ),
          ];

          return [
            pw.Container(
              padding: const pw.EdgeInsets.all(10),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(color: _border),
                borderRadius: pw.BorderRadius.circular(8),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                children: [
                  kv('التاريخ والوقت', when),
                  kv('العميل', receipt.customerName ?? '—'),
                  kv('الموبايل', receipt.phonesLabel),
                  kv('العنوان', receipt.address ?? '—'),
                  kv('المتلقي', receipt.takerName ?? '—'),
                  kv('المحضر', receipt.preparerName ?? '—'),
                  kv('الطيار', receipt.driverName ?? '—'),
                  kv('طريقة الدفع', receipt.paymentLabel),
                ],
              ),
            ),
            pw.SizedBox(height: 14),
            pw.Text(
              'أصناف الطلب',
              style: pw.TextStyle(font: bold, fontSize: 12, color: _headerBg),
            ),
            pw.SizedBox(height: 6),
            pw.Table(
              border: pw.TableBorder.all(color: _border, width: 0.5),
              columnWidths: {
                0: const pw.FixedColumnWidth(28),
                1: const pw.FlexColumnWidth(3.2),
                2: const pw.FlexColumnWidth(1.4),
                3: const pw.FlexColumnWidth(1.3),
                4: const pw.FlexColumnWidth(1.2),
              },
              children: itemRows,
            ),
            pw.SizedBox(height: 14),
            pw.Container(
              padding: const pw.EdgeInsets.all(12),
              decoration: pw.BoxDecoration(
                color: _soft,
                borderRadius: pw.BorderRadius.circular(8),
                border: pw.Border.all(color: _accent, width: 0.7),
              ),
              child: pw.Column(
                children: [
                  _totalLine('إجمالي الأصناف', _money(receipt.itemsTotal),
                      font: font, bold: bold),
                  _totalLine('رسوم التوصيل', _money(receipt.deliveryFee),
                      font: font, bold: bold),
                  pw.Divider(color: _accent, thickness: 0.6),
                  _totalLine(
                    'الإجمالي النهائي',
                    _money(receipt.totalAmount),
                    font: bold,
                    bold: bold,
                    large: true,
                  ),
                ],
              ),
            ),
          ];
        },
      ),
    );

    return doc.save();
  }

  static pw.Widget _cell(
    String text,
    pw.Font font, {
    bool alignStart = false,
  }) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 5),
      child: pw.Text(
        text,
        style: pw.TextStyle(font: font, fontSize: 8.5),
        textAlign: alignStart ? pw.TextAlign.right : pw.TextAlign.center,
      ),
    );
  }

  static pw.Widget _totalLine(
    String label,
    String value, {
    required pw.Font font,
    required pw.Font bold,
    bool large = false,
  }) {
    return pw.Padding(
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
              color: _headerBg,
            ),
          ),
        ],
      ),
    );
  }

  static String _fileName(PrepReceipt receipt) {
    final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    final no = (receipt.fujitsuOrderId ?? receipt.receiptNumber)
        .replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
    return 'safeer_invoice_${no}_$stamp.pdf';
  }

  static Future<void> print(PrepReceipt receipt) async {
    final bytes = await buildBytes(receipt);
    await Printing.layoutPdf(
      onLayout: (_) async => bytes,
      name: 'فاتورة ${receipt.fujitsuOrderId ?? receipt.receiptNumber}',
    );
  }

  static Future<void> share(PrepReceipt receipt) async {
    final bytes = await buildBytes(receipt);
    final name = _fileName(receipt);
    if (kIsWeb) {
      await Printing.sharePdf(bytes: bytes, filename: name);
      return;
    }
    await SharePlus.instance.share(
      ShareParams(
        files: [
          XFile.fromData(bytes, mimeType: 'application/pdf', name: name),
        ],
        subject: 'فاتورة سفير ماركت',
        fileNameOverrides: [name],
      ),
    );
  }

  static Future<void> export(PrepReceipt receipt) async {
    final bytes = await buildBytes(receipt);
    await Printing.sharePdf(bytes: bytes, filename: _fileName(receipt));
  }
}
