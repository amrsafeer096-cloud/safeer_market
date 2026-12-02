import 'dart:typed_data';

import 'package:barcode/barcode.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../domain/prep_receipt.dart';

/// Compact thermal «إيصال تحضير طلب توصيل» PDF.
///
/// Physical roll is 80mm; drivers often expose ~72mm and clip the right edge.
/// Heavy right / tiny left margins shift the ~64mm content column leftward so
/// RTL first glyphs and box borders stay inside the printable area.
abstract final class PrepReceiptPdf {
  /// Physical 80mm roll width (`PdfPageFormat.roll80`).
  static const pageWidth = 80 * PdfPageFormat.mm;

  /// Drawable column inside the margined page (~64mm).
  static const contentWidth = 64 * PdfPageFormat.mm;

  static const marginLeft = 1 * PdfPageFormat.mm;
  static const marginRight = 12 * PdfPageFormat.mm;
  static const marginTop = 2 * PdfPageFormat.mm;
  static const marginBottom = 4 * PdfPageFormat.mm;

  /// QR sized to stay well inside the 68mm column.
  static const _qrSize = 88.0;

  static final pageFormat = PdfPageFormat(
    pageWidth,
    double.infinity,
    marginLeft: marginLeft,
    marginRight: marginRight,
    marginTop: marginTop,
    marginBottom: marginBottom,
  );

  static String _money(num value) => value.toStringAsFixed(2);

  static Future<Uint8List> buildBytes(PrepReceipt receipt) async {
    final font = await PdfGoogleFonts.cairoRegular();
    final bold = await PdfGoogleFonts.cairoBold();
    final theme = pw.ThemeData.withFont(base: font, bold: bold);
    final when = DateFormat('dd/MM/yyyy hh:mm a').format(receipt.createdAt);
    final orderNo = receipt.fujitsuOrderId ?? receipt.receiptNumber;

    final doc = pw.Document(theme: theme);
    doc.addPage(
      pw.Page(
        pageFormat: pageFormat,
        textDirection: pw.TextDirection.rtl,
        theme: theme,
        build: (context) {
          pw.Widget thinSep() => pw.Padding(
                padding: const pw.EdgeInsets.symmetric(vertical: 3),
                child: pw.Divider(thickness: 0.5, color: PdfColors.grey500),
              );

          final blocks = <pw.Widget>[
            pw.Center(
              child: pw.Text(
                'إيصال تحضير طلب توصيل',
                style: pw.TextStyle(font: bold, fontSize: 11),
              ),
            ),
            pw.Center(
              child: pw.Text(
                receipt.storeName,
                style: pw.TextStyle(font: bold, fontSize: 10),
              ),
            ),
            pw.SizedBox(height: 4),
            pw.Center(
              child: pw.BarcodeWidget(
                barcode: Barcode.qrCode(),
                data: receipt.cashierQrPayload,
                width: _qrSize,
                height: _qrSize,
                drawText: false,
              ),
            ),
            pw.SizedBox(height: 3),
            if (receipt.isAppOrder)
              pw.Container(
                width: double.infinity,
                padding: const pw.EdgeInsets.symmetric(vertical: 3),
                color: PdfColors.black,
                child: pw.Center(
                  child: pw.Text(
                    receipt.orderSourceLabel,
                    style: pw.TextStyle(
                      font: bold,
                      fontSize: 8.5,
                      color: PdfColors.white,
                    ),
                  ),
                ),
              )
            else
              pw.Center(
                child: pw.Text(
                  receipt.orderSourceLabel,
                  style: pw.TextStyle(font: bold, fontSize: 8.5),
                ),
              ),
            thinSep(),
            // Row 1: order no + datetime
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Expanded(
                  flex: 3,
                  child: pw.Text(
                    orderNo,
                    style: pw.TextStyle(font: bold, fontSize: 13),
                  ),
                ),
                pw.SizedBox(width: 4),
                pw.Flexible(
                  flex: 2,
                  child: pw.Text(
                    when,
                    style: pw.TextStyle(font: font, fontSize: 7.5),
                    textAlign: pw.TextAlign.left,
                    maxLines: 2,
                  ),
                ),
              ],
            ),
            pw.SizedBox(height: 2),
            // Row 2: taker + preparer
            pw.Row(
              children: [
                pw.Expanded(
                  child: pw.Text(
                    'المتلقي: ${receipt.takerName ?? '—'}',
                    style: pw.TextStyle(font: bold, fontSize: 9),
                  ),
                ),
                pw.SizedBox(width: 4),
                pw.Expanded(
                  child: pw.Text(
                    'المحضر: ${receipt.preparerName ?? '—'}',
                    style: pw.TextStyle(font: bold, fontSize: 9),
                    textAlign: pw.TextAlign.left,
                  ),
                ),
              ],
            ),
            pw.SizedBox(height: 2),
            // Row 3: customer + phone + payment
            pw.Text(
              '${receipt.customerName ?? '—'}  •  ${receipt.phonesLabel}  •  ${receipt.paymentLabel}',
              style: pw.TextStyle(font: bold, fontSize: 9),
            ),
            pw.SizedBox(height: 2),
            // Row 4: address (max ~2 lines visually)
            pw.Text(
              receipt.address ?? '—',
              maxLines: 2,
              style: pw.TextStyle(font: bold, fontSize: 10),
            ),
            thinSep(),
          ];

          final sectionBg = PdfColor.fromInt(0xFFEFEFEF);
          for (final group in receipt.groupedByCategory) {
            final section = group.key;
            final sectionItems = group.value;
            blocks.add(
              pw.Container(
                width: double.infinity,
                margin: const pw.EdgeInsets.only(top: 2, bottom: 2),
                padding: const pw.EdgeInsets.symmetric(
                  horizontal: 4,
                  vertical: 2.5,
                ),
                decoration: pw.BoxDecoration(
                  color: sectionBg,
                  border: const pw.Border(
                    top: pw.BorderSide(width: 0.4, color: PdfColors.grey500),
                    bottom: pw.BorderSide(width: 0.4, color: PdfColors.grey500),
                  ),
                ),
                child: pw.Text(
                  '$section (${sectionItems.length})',
                  style: pw.TextStyle(font: bold, fontSize: 10),
                ),
              ),
            );

            for (final item in sectionItems) {
              blocks.add(
                pw.Padding(
                  padding: const pw.EdgeInsets.only(bottom: 3),
                  child: pw.Column(
                    crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                    children: [
                      pw.Row(
                        crossAxisAlignment: pw.CrossAxisAlignment.start,
                        children: [
                          pw.Container(
                            padding: const pw.EdgeInsets.symmetric(
                              horizontal: 3,
                              vertical: 2,
                            ),
                            decoration: pw.BoxDecoration(
                              border: pw.Border.all(width: 0.8),
                              borderRadius: pw.BorderRadius.circular(2),
                            ),
                            child: pw.Text(
                              item.quantityLabel,
                              style: pw.TextStyle(font: bold, fontSize: 9.5),
                              maxLines: 1,
                            ),
                          ),
                          pw.SizedBox(width: 3),
                          pw.Expanded(
                            child: pw.Text(
                              item.productName,
                              style: pw.TextStyle(font: bold, fontSize: 10.5),
                            ),
                          ),
                          pw.SizedBox(width: 3),
                          pw.Text(
                            _money(item.lineTotal),
                            style: pw.TextStyle(font: bold, fontSize: 9.5),
                            maxLines: 1,
                          ),
                        ],
                      ),
                      if ((item.barcode?.trim().isNotEmpty ?? false) ||
                          item.stockLabel != null)
                        pw.Padding(
                          padding: const pw.EdgeInsets.only(top: 1),
                          child: pw.Text(
                            [
                              if (item.barcode?.trim().isNotEmpty ?? false)
                                item.barcode!.trim(),
                              if (item.stockLabel != null)
                                'المخزون: ${item.stockLabel}',
                            ].join('  •  '),
                            style: pw.TextStyle(
                              font: font,
                              fontSize: 7.5,
                              color: PdfColors.grey800,
                            ),
                          ),
                        ),
                      if (item.trimmedNotes case final note?)
                        pw.Padding(
                          padding: const pw.EdgeInsets.only(top: 1),
                          child: pw.Text(
                            'ملاحظة: $note',
                            style: pw.TextStyle(font: bold, fontSize: 8),
                          ),
                        ),
                      pw.Divider(thickness: 0.3, color: PdfColors.grey400),
                    ],
                  ),
                ),
              );
            }
          }

          blocks.addAll([
            pw.SizedBox(height: 2),
            pw.Container(
              width: double.infinity,
              padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 5),
              decoration: pw.BoxDecoration(
                border: pw.Border.all(width: 1),
                borderRadius: pw.BorderRadius.circular(3),
              ),
              child: pw.Column(
                children: [
                  pw.Row(
                    children: [
                      pw.Expanded(
                        child: pw.Text(
                          'عدد الأصناف: ${receipt.itemCount}',
                          style: pw.TextStyle(font: bold, fontSize: 9),
                        ),
                      ),
                      pw.Flexible(
                        child: pw.Text(
                          'التوصيل: ${_money(receipt.deliveryFee)}',
                          style: pw.TextStyle(font: bold, fontSize: 9),
                          textAlign: pw.TextAlign.left,
                          maxLines: 1,
                        ),
                      ),
                    ],
                  ),
                  pw.SizedBox(height: 3),
                  pw.Row(
                    children: [
                      pw.Expanded(
                        child: pw.Text(
                          'الإجمالي',
                          style: pw.TextStyle(font: bold, fontSize: 12),
                        ),
                      ),
                      pw.Text(
                        _money(receipt.totalAmount),
                        style: pw.TextStyle(font: bold, fontSize: 13),
                        maxLines: 1,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            pw.SizedBox(height: 4),
            pw.Center(
              child: pw.Text(
                'امسح الـ QR على الكاشير',
                style: pw.TextStyle(font: bold, fontSize: 8),
              ),
            ),
          ]);

          // Center the column inside the page; stretch children to content width.
          return pw.Center(
            child: pw.ConstrainedBox(
              constraints: const pw.BoxConstraints(maxWidth: contentWidth),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                children: blocks,
              ),
            ),
          );
        },
      ),
    );
    return doc.save();
  }

  static Future<void> print(PrepReceipt receipt) async {
    final bytes = await buildBytes(receipt);
    // Match CSS intent `@page { size: 72mm auto; margin: 0 }` while the PDF
    // itself is authored on an 80mm canvas with L4/R7 safety margins already
    // baked in — printers clip less of the right edge this way.
    await Printing.layoutPdf(
      onLayout: (_) async => bytes,
      name: 'إيصال-${receipt.receiptNumber}',
      format: const PdfPageFormat(
        72 * PdfPageFormat.mm,
        double.infinity,
        marginAll: 0,
      ),
      forceCustomPrintPaper: true,
    );
  }

  static Future<void> share(PrepReceipt receipt) async {
    final bytes = await buildBytes(receipt);
    await Printing.sharePdf(
      bytes: bytes,
      filename: 'prep_receipt_${receipt.receiptNumber}.pdf',
    );
  }
}
