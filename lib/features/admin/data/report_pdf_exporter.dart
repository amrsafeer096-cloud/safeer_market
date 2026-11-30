import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:intl/intl.dart' hide TextDirection;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../domain/reports.dart';

/// Unified professional Arabic RTL PDF builder for dashboard reports.
abstract final class ReportPdfExporter {
  static const _brand = 'سفير ماركت';
  static final _accent = PdfColor.fromInt(0xFF0F766E);
  static final _accentSoft = PdfColor.fromInt(0xFFE6F4F2);
  static final _headerBg = PdfColor.fromInt(0xFF134E4A);
  static final _zebra = PdfColor.fromInt(0xFFF8FAFC);
  static final _border = PdfColor.fromInt(0xFFCBD5E1);

  static Future<Uint8List> buildBytes(ReportTable table) async {
    final font = await PdfGoogleFonts.cairoRegular();
    final bold = await PdfGoogleFonts.cairoBold();
    final theme = pw.ThemeData.withFont(base: font, bold: bold);

    final doc = pw.Document(theme: theme);
    final generatedAt =
        DateFormat('yyyy-MM-dd HH:mm').format(DateTime.now());
    final landscape = table.columns.length > 6;
    final pageFormat =
        landscape ? PdfPageFormat.a4.landscape : PdfPageFormat.a4;

    doc.addPage(
      pw.MultiPage(
        pageFormat: pageFormat,
        margin: const pw.EdgeInsets.fromLTRB(22, 20, 22, 24),
        textDirection: pw.TextDirection.rtl,
        theme: theme,
        header: (context) => _buildHeader(
          bold: bold,
          font: font,
          table: table,
          generatedAt: generatedAt,
          showTableHeader: context.pageNumber > 1 && table.columns.isNotEmpty,
        ),
        footer: (context) => pw.Container(
          alignment: pw.Alignment.center,
          padding: const pw.EdgeInsets.only(top: 8),
          decoration: pw.BoxDecoration(
            border: pw.Border(top: pw.BorderSide(color: _border, width: 0.6)),
          ),
          child: pw.Text(
            '$_brand  •  صفحة ${context.pageNumber} من ${context.pagesCount}',
            style: pw.TextStyle(
              font: font,
              fontSize: 9,
              color: PdfColors.grey600,
            ),
            textAlign: pw.TextAlign.center,
          ),
        ),
        build: (context) => [
          if (table.summary.isNotEmpty) ...[
            _summaryStrip(table.summary, bold: bold, font: font),
            pw.SizedBox(height: 12),
          ],
          if (table.columns.isNotEmpty)
            _dataTable(table, bold: bold, font: font)
          else
            pw.Text(
              'لا توجد أعمدة في هذا التقرير',
              style: pw.TextStyle(font: font, fontSize: 11),
            ),
        ],
      ),
    );

    return doc.save();
  }

  static pw.Widget _buildHeader({
    required pw.Font bold,
    required pw.Font font,
    required ReportTable table,
    required String generatedAt,
    required bool showTableHeader,
  }) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: pw.BoxDecoration(
            color: _accentSoft,
            borderRadius: pw.BorderRadius.circular(8),
            border: pw.Border.all(color: _accent, width: 0.8),
          ),
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      _brand,
                      style: pw.TextStyle(
                        font: bold,
                        fontSize: 18,
                        color: _headerBg,
                      ),
                    ),
                    pw.SizedBox(height: 2),
                    pw.Text(
                      table.title,
                      style: pw.TextStyle(
                        font: bold,
                        fontSize: 13,
                        color: _accent,
                      ),
                    ),
                    if (table.periodLabel != null &&
                        table.periodLabel!.trim().isNotEmpty) ...[
                      pw.SizedBox(height: 2),
                      pw.Text(
                        'الفترة: ${table.periodLabel}',
                        style: pw.TextStyle(
                          font: font,
                          fontSize: 10,
                          color: PdfColors.grey700,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              pw.Text(
                'تاريخ التوليد\n$generatedAt',
                style: pw.TextStyle(
                  font: font,
                  fontSize: 9,
                  color: PdfColors.grey700,
                  lineSpacing: 2,
                ),
                textAlign: pw.TextAlign.left,
              ),
            ],
          ),
        ),
        pw.SizedBox(height: 10),
        if (showTableHeader) ...[
          _tableHeaderRow(table.columns, bold: bold),
          pw.SizedBox(height: 4),
        ],
      ],
    );
  }

  static pw.Widget _summaryStrip(
    List<ReportStat> summary, {
    required pw.Font bold,
    required pw.Font font,
  }) {
    return pw.Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final stat in summary)
          pw.Container(
            constraints: const pw.BoxConstraints(minWidth: 110),
            padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            decoration: pw.BoxDecoration(
              color: PdfColors.white,
              borderRadius: pw.BorderRadius.circular(7),
              border: pw.Border.all(color: _border),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  stat.label,
                  style: pw.TextStyle(
                    font: font,
                    fontSize: 8.5,
                    color: PdfColors.grey700,
                  ),
                ),
                pw.SizedBox(height: 2),
                pw.Text(
                  stat.value,
                  style: pw.TextStyle(
                    font: bold,
                    fontSize: 11.5,
                    color: _headerBg,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  static pw.Widget _tableHeaderRow(
    List<ReportColumn> columns, {
    required pw.Font bold,
  }) {
    return pw.Table(
      border: pw.TableBorder.all(color: _headerBg, width: 0.4),
      children: [
        pw.TableRow(
          decoration: pw.BoxDecoration(color: _headerBg),
          children: [
            for (final c in columns)
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(
                  horizontal: 4,
                  vertical: 5,
                ),
                child: pw.Text(
                  c.label,
                  style: pw.TextStyle(
                    font: bold,
                    fontSize: 8.5,
                    color: PdfColors.white,
                  ),
                  textAlign: pw.TextAlign.center,
                ),
              ),
          ],
        ),
      ],
    );
  }

  static pw.Widget _dataTable(
    ReportTable table, {
    required pw.Font bold,
    required pw.Font font,
  }) {
    final colCount = table.columns.length;
    final widths = <int, pw.FlexColumnWidth>{
      for (var i = 0; i < colCount; i++)
        i: pw.FlexColumnWidth(
          (table.columns[i].width / 100).clamp(0.6, 3.5),
        ),
    };

    return pw.Table(
      columnWidths: widths,
      border: pw.TableBorder.all(color: _border, width: 0.4),
      children: [
        pw.TableRow(
          decoration: pw.BoxDecoration(color: _headerBg),
          children: [
            for (final c in table.columns)
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(
                  horizontal: 4,
                  vertical: 5,
                ),
                child: pw.Text(
                  c.label,
                  style: pw.TextStyle(
                    font: bold,
                    fontSize: 8.5,
                    color: PdfColors.white,
                  ),
                  textAlign: pw.TextAlign.center,
                ),
              ),
          ],
        ),
        for (var r = 0; r < table.rows.length; r++)
          pw.TableRow(
            decoration: pw.BoxDecoration(
              color: r.isOdd ? _zebra : PdfColors.white,
            ),
            children: [
              for (var c = 0; c < colCount; c++)
                pw.Padding(
                  padding: const pw.EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 4,
                  ),
                  child: pw.Text(
                    c < table.rows[r].length ? table.rows[r][c] : '',
                    style: pw.TextStyle(font: font, fontSize: 8),
                    textAlign: pw.TextAlign.center,
                  ),
                ),
            ],
          ),
      ],
    );
  }

  static String _safeFileName(String title) {
    final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    final clean = title
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceAll(RegExp(r'\s+'), '_');
    return 'safeer_${clean}_$stamp.pdf';
  }

  static Future<void> print(ReportTable table) async {
    final bytes = await buildBytes(table);
    await Printing.layoutPdf(
      onLayout: (_) async => bytes,
      name: table.title,
    );
  }

  static Future<void> share(ReportTable table) async {
    final bytes = await buildBytes(table);
    final name = _safeFileName(table.title);
    if (kIsWeb) {
      await Printing.sharePdf(bytes: bytes, filename: name);
      return;
    }
    await SharePlus.instance.share(
      ShareParams(
        files: [
          XFile.fromData(
            bytes,
            mimeType: 'application/pdf',
            name: name,
          ),
        ],
        subject: table.title,
        fileNameOverrides: [name],
      ),
    );
  }

  static Future<void> export(ReportTable table) async {
    final bytes = await buildBytes(table);
    final name = _safeFileName(table.title);
    await Printing.sharePdf(bytes: bytes, filename: name);
  }
}
