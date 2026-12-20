import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:pasteboard/pasteboard.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:syncfusion_flutter_pdfviewer/pdfviewer.dart';

import '../../../../core/web/web_file_download.dart';
import '../../../../core/web/web_image_clipboard.dart';
import '../../../home/domain/entities/product.dart';
import '../../../home/presentation/widgets/safeer_watermark.dart';
import '../../data/customer_order_share_pdf.dart';
import '../../data/invoice_lookup_service.dart';
import '../../domain/customer_share_totals.dart';
import '../../domain/prep_receipt.dart';
import 'fujitsu_system_receipt_view.dart';

enum _ShareMode { png, pdf }

/// [live] with its lines replaced by the finalized cashier lines (exact
/// weights, prices and discounts). The delivery service line is left out —
/// it is shown as «رسوم التوصيل». Photos / sections come from [live].
PrepReceipt receiptFromFinalInvoice(
  PrepReceipt live,
  FujitsuSystemReceipt invoice,
) {
  String digits(String? v) => (v ?? '').replaceAll(RegExp(r'\D'), '');
  final byBarcode = <String, PrepReceiptItem>{
    for (final item in live.items)
      if (digits(item.barcode).isNotEmpty) digits(item.barcode): item,
  };
  PrepReceiptItem? match(FujitsuReceiptLine line) {
    final code = digits(line.barcode);
    if (code.isEmpty) return null;
    final exact = byBarcode[code];
    if (exact != null) return exact;
    // Scale labels carry the PLU in the first 7 digits.
    if (code.length >= 12 && code.startsWith('2')) {
      final plu = code.substring(0, 7);
      for (final entry in byBarcode.entries) {
        if (entry.key.startsWith(plu)) return entry.value;
      }
    }
    return null;
  }

  final items = <PrepReceiptItem>[
    for (final line in invoice.productLines)
      () {
        final source = match(line);
        final weighted = line.isWeight || line.qty != line.qty.roundToDouble();
        final effective = line.qty == 0 ? line.unitPrice : line.lineTotal / line.qty;
        return PrepReceiptItem(
          productName: line.name.isEmpty
              ? (source?.productName ?? 'صنف')
              : line.name,
          barcode: line.barcode,
          quantity: weighted ? 1 : line.qty.round(),
          weightInGrams: weighted ? (line.qty * 1000).round() : null,
          isWeightBased: weighted,
          unitPrice: effective,
          lineTotal: line.lineTotal,
          // Keeps the enrich step from inventing a shelf-price discount.
          listPrice: line.discount > 0.005 ? line.unitPrice : effective,
          unit: weighted ? null : source?.unit,
          pieces: source?.pieces ?? 1,
          categoryName: source?.categoryName ?? '',
          imageUrl: source?.imageUrl,
          stockQuantity: source?.stockQuantity,
        );
      }(),
  ];
  return live.copyWith(items: items);
}

/// Share customer order — opens an in-app preview first (no auto download).
Future<void> showCustomerOrderShareSheet(
  BuildContext context, {
  required String orderId,
}) async {
  final choice = await showModalBottomSheet<_ShareMode>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const ListTile(
            title: Text(
              'مشاركة طلب العميل',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
          ListTile(
            key: const Key('share-order-png'),
            leading:
                const Icon(Icons.image_rounded, color: Color(0xFF1D4ED8)),
            title: const Text('مشاركة كصورة (PNG)'),
            onTap: () => Navigator.pop(ctx, _ShareMode.png),
          ),
          ListTile(
            key: const Key('share-order-pdf'),
            leading: const Icon(Icons.picture_as_pdf_rounded,
                color: Color(0xFFDC2626)),
            title: const Text('مشاركة كملف PDF'),
            onTap: () => Navigator.pop(ctx, _ShareMode.pdf),
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (choice == null || !context.mounted) return;

  await showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (_) => _CustomerOrderShareDialog(
      orderId: orderId,
      mode: choice,
    ),
  );
}

class _CustomerOrderShareDialog extends StatefulWidget {
  const _CustomerOrderShareDialog({
    required this.orderId,
    required this.mode,
  });

  final String orderId;
  final _ShareMode mode;

  @override
  State<_CustomerOrderShareDialog> createState() =>
      _CustomerOrderShareDialogState();
}

class _CustomerOrderShareDialogState extends State<_CustomerOrderShareDialog> {
  final _cardKey = GlobalKey();
  PrepReceipt? _receipt;
  CustomerShareTotals? _totals;
  Uint8List? _pdfBytes;
  Object? _error;
  var _loading = true;
  var _busy = false;
  var _imagesReady = false;

  bool get _isPng => widget.mode == _ShareMode.png;

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _pngName(PrepReceipt receipt) {
    final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
    final no = (receipt.fujitsuOrderId ?? receipt.receiptNumber)
        .replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
    return 'safeer_order_${no}_$stamp.png';
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<void> _preloadImages(PrepReceipt receipt) async {
    final urls = <String>{
      for (final item in receipt.items)
        if (Product.isValidImageUrl(item.imageUrl)) item.imageUrl!.trim(),
    };
    // The watermark must be decoded before the card is rasterized.
    try {
      await precacheImage(const AssetImage(SafeerWatermark.asset), context);
    } catch (_) {}
    if (urls.isEmpty || !mounted) {
      _imagesReady = true;
      return;
    }
    final dpr = MediaQuery.devicePixelRatioOf(context);
    await Future.wait(urls.map((url) async {
      try {
        final provider = ResizeImage.resizeIfNeeded(
          ProductImageMemCache.memWidth(68, dpr),
          null,
          CachedNetworkImageProvider(url, maxWidth: 280),
        );
        await precacheImage(provider, context);
      } catch (_) {}
    }));
    if (mounted) _imagesReady = true;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _imagesReady = false;
      _pdfBytes = null;
    });
    try {
      final live = await loadInvoicePreview(
        Supabase.instance.client,
        widget.orderId,
      );
      FujitsuSystemReceipt? invoice;
      try {
        invoice = await fetchFujitsuSystemReceipt(widget.orderId);
      } catch (_) {
        invoice = null;
      }
      final receipt =
          invoice == null ? live : receiptFromFinalInvoice(live, invoice);
      final totals = invoice == null
          ? CustomerShareTotals.estimate(live)
          : CustomerShareTotals(
              isFinal: true,
              invoiceCode: invoice.invoiceCode,
              deliveryFee: invoice.deliveryGross,
              grossTotal: invoice.subtotal,
              discounts: invoice.discounts,
              netTotal: invoice.netTotal,
            );
      if (!mounted) return;

      if (_isPng) {
        setState(() {
          _receipt = receipt;
          _totals = totals;
          _loading = false;
        });
        await _preloadImages(receipt);
        if (mounted) setState(() {});
        return;
      }

      final pdf =
          await CustomerOrderSharePdf.buildBytes(receipt, totals: totals);
      if (!mounted) return;
      setState(() {
        _receipt = receipt;
        _totals = totals;
        _pdfBytes = pdf;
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

  Future<Uint8List?> _capturePng() async {
    final boundary =
        _cardKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return null;
    await Future<void>.delayed(const Duration(milliseconds: 40));
    final image = await boundary.toImage(pixelRatio: 3.0);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return bytes?.buffer.asUint8List();
  }

  Future<Uint8List> _requirePng() async {
    final receipt = _receipt;
    if (receipt == null) throw Exception('لا توجد بيانات');
    if (!_imagesReady) await _preloadImages(receipt);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final png = await _capturePng();
    if (png == null || png.isEmpty) {
      throw Exception('تعذّر التقاط الصورة');
    }
    return png;
  }

  Future<void> _copyPng() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final png = await _requirePng();
      var ok = false;
      if (kIsWeb) {
        ok = await copyImageBlobToWebClipboard(png);
      }
      if (!ok) {
        await Pasteboard.writeImage(png);
        ok = true;
      }
      _toast(ok ? 'تم نسخ الصورة' : 'تعذّر نسخ الصورة');
    } catch (error) {
      _toast('تعذّر نسخ الصورة: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _downloadPng() async {
    final receipt = _receipt;
    if (receipt == null || _busy) return;
    setState(() => _busy = true);
    try {
      final png = await _requirePng();
      final name = _pngName(receipt);
      final ok = await downloadBytesToDevice(
        png,
        filename: name,
        mimeType: 'image/png',
      );
      if (!ok) {
        // Fallback: share sheet / save picker.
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
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sharePng() async {
    final receipt = _receipt;
    if (receipt == null || _busy) return;
    setState(() => _busy = true);
    try {
      final png = await _requirePng();
      final name = _pngName(receipt);
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile.fromData(png, mimeType: 'image/png', name: name)],
          fileNameOverrides: [name],
          text: 'طلب سفير ماركت',
        ),
      );
    } catch (error) {
      _toast('تعذّرت المشاركة: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _downloadPdf() async {
    final receipt = _receipt;
    final bytes = _pdfBytes;
    if (receipt == null || bytes == null || _busy) return;
    setState(() => _busy = true);
    try {
      final name = CustomerOrderSharePdf.fileName(receipt);
      final ok = await downloadBytesToDevice(
        bytes,
        filename: name,
        mimeType: 'application/pdf',
      );
      if (!ok) {
        await CustomerOrderSharePdf.share(receipt, bytes: bytes);
      }
      _toast('تم تحميل PDF');
    } catch (error) {
      _toast('تعذّر تحميل PDF: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _printPdf() async {
    final receipt = _receipt;
    final bytes = _pdfBytes;
    if (receipt == null || bytes == null || _busy) return;
    setState(() => _busy = true);
    try {
      await CustomerOrderSharePdf.print(receipt, bytes: bytes);
    } catch (error) {
      _toast('تعذّرت الطباعة: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sharePdf() async {
    final receipt = _receipt;
    final bytes = _pdfBytes;
    if (receipt == null || bytes == null || _busy) return;
    setState(() => _busy = true);
    try {
      await CustomerOrderSharePdf.share(receipt, bytes: bytes);
    } catch (error) {
      _toast('تعذّرت المشاركة: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: _isPng ? 820 : 720,
          maxHeight: size.height * 0.94,
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _isPng
                          ? 'معاينة صورة الطلب'
                          : 'معاينة ملف PDF',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            if (_busy) const LinearProgressIndicator(minHeight: 2),
            Expanded(child: _body()),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 12),
                child: _actions(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _actions() {
    final enabled = !_busy && _receipt != null && _error == null && !_loading;
    if (_isPng) {
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        alignment: WrapAlignment.center,
        children: [
          FilledButton.icon(
            key: const Key('share-order-copy-png'),
            onPressed: enabled ? _copyPng : null,
            icon: const Icon(Icons.copy_rounded),
            label: const Text('نسخ الصورة'),
          ),
          OutlinedButton.icon(
            key: const Key('share-order-download-png'),
            onPressed: enabled ? _downloadPng : null,
            icon: const Icon(Icons.download_rounded),
            label: const Text('تحميل الصورة'),
          ),
          OutlinedButton.icon(
            key: const Key('share-order-share-png'),
            onPressed: enabled ? _sharePng : null,
            icon: const Icon(Icons.share_rounded),
            label: const Text('مشاركة'),
          ),
        ],
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: WrapAlignment.center,
      children: [
        FilledButton.icon(
          key: const Key('share-order-download-pdf'),
          onPressed: enabled && _pdfBytes != null ? _downloadPdf : null,
          icon: const Icon(Icons.download_rounded),
          label: const Text('تحميل PDF'),
        ),
        OutlinedButton.icon(
          key: const Key('share-order-print-pdf'),
          onPressed: enabled && _pdfBytes != null ? _printPdf : null,
          icon: const Icon(Icons.print_rounded),
          label: const Text('طباعة'),
        ),
        OutlinedButton.icon(
          key: const Key('share-order-share-pdf'),
          onPressed: enabled && _pdfBytes != null ? _sharePdf : null,
          icon: const Icon(Icons.share_rounded),
          label: const Text('مشاركة'),
        ),
      ],
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('جاري تجهيز المعاينة...'),
          ],
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('تعذّر تحميل الطلب:\n$_error', textAlign: TextAlign.center),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('إعادة المحاولة'),
              ),
            ],
          ),
        ),
      );
    }
    if (_isPng) {
      return ColoredBox(
        color: const Color(0xFFF8FAFC),
        child: InteractiveViewer(
          constrained: false,
          minScale: 0.45,
          maxScale: 2.8,
          boundaryMargin: const EdgeInsets.all(80),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 20),
            child: RepaintBoundary(
              key: _cardKey,
              child: _ShareOrderCard(receipt: _receipt!, totals: _totals!),
            ),
          ),
        ),
      );
    }
    final bytes = _pdfBytes;
    if (bytes == null) {
      return const Center(child: Text('لا يوجد ملف PDF'));
    }
    return ClipRect(
      child: SfPdfViewer.memory(
        bytes,
        canShowScrollHead: true,
        canShowPaginationDialog: false,
        enableDoubleTapZooming: true,
      ),
    );
  }
}

/// Shared mem-cache sizing for product thumbs in the share card.
abstract final class ProductImageMemCache {
  static int memWidth(double logical, double dpr) =>
      (logical * dpr).round().clamp(96, 280);
}

class _ShareOrderCard extends StatelessWidget {
  const _ShareOrderCard({required this.receipt, required this.totals});

  final PrepReceipt receipt;
  final CustomerShareTotals totals;

  static const royal = Color(0xFF1E3A8A);
  static const blue = Color(0xFF1D4ED8);
  static const red = Color(0xFFDC2626);
  static const zebra = Color(0xFFF8FAFC);
  static const border = Color(0xFFE2E8F0);
  static const cardWidth = 760.0;

  static String _num(num v) => v.toStringAsFixed(2);

  @override
  Widget build(BuildContext context) {
    final when = DateFormat('dd/MM/yyyy hh:mm a').format(receipt.createdAt);
    final orderNo = receipt.fujitsuOrderId ?? receipt.receiptNumber;
    final dpr = MediaQuery.devicePixelRatioOf(context);

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Material(
        color: Colors.white,
        elevation: 0,
        child: Container(
          width: cardWidth,
          color: Colors.white,
          padding: const EdgeInsets.fromLTRB(22, 24, 22, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
                decoration: BoxDecoration(
                  color: const Color(0xFFEFF6FF),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: blue.withValues(alpha: 0.45)),
                ),
                child: Column(
                  children: [
                    const Text(
                      'سفير ماركت',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w900,
                        color: royal,
                        height: 1.15,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'يسرنا مشاركتك الطلب الخاص بك يوم $when',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'رقم الطلب: $orderNo',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                        color: red,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      receipt.customerName ?? 'عميل',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      receipt.address ?? '—',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              const Text(
                'أصناف الطلب',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                  color: royal,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                decoration: BoxDecoration(
                  border: Border.all(color: border),
                  borderRadius: BorderRadius.circular(14),
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    Container(
                      width: double.infinity,
                      color: royal,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 12,
                      ),
                      child: const Row(
                        children: [
                          SizedBox(
                            width: 32,
                            child: Text(
                              '#',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 5,
                            child: Text(
                              'الصنف',
                              style: TextStyle(
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 110,
                            child: Text(
                              'الكمية / الوزن',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 96,
                            child: Text(
                              'السعر (ج.م)',
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 96,
                            child: Text(
                              'الإجمالي (ج.م)',
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    for (var i = 0; i < receipt.items.length; i++)
                      Container(
                        color: i.isOdd ? zebra : Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 12,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            SizedBox(
                              width: 32,
                              child: Text(
                                '${i + 1}',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w900,
                                  color: blue,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            Expanded(
                              flex: 5,
                              child: Row(
                                children: [
                                  _ProductThumb(
                                    imageUrl: receipt.items[i].imageUrl,
                                    dpr: dpr,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      receipt.items[i].productName,
                                      textAlign: TextAlign.right,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 15,
                                        height: 1.3,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            SizedBox(
                              width: 110,
                              child: Center(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFEFF6FF),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    receipt.items[i].quantityLabel,
                                    textAlign: TextAlign.center,
                                    maxLines: 1,
                                    softWrap: false,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 12.5,
                                      color: royal,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 96,
                              child: Text(
                                _num(receipt.items[i].unitPrice),
                                textAlign: TextAlign.center,
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.visible,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 13.5,
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 96,
                              child: Text(
                                _num(receipt.items[i].lineTotal),
                                textAlign: TextAlign.center,
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.visible,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w900,
                                  fontSize: 13.5,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFFEFF6FF),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: blue.withValues(alpha: 0.4)),
                ),
                child: Column(
                  children: [
                    Text(
                      totals.note,
                      key: const Key('share-order-totals-note'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: totals.isFinal ? royal : red,
                      ),
                    ),
                    const SizedBox(height: 6),
                    _sum('رسوم التوصيل', '${_num(totals.deliveryFee)} ج.م'),
                    _sum(
                      'الإجمالي قبل الخصم',
                      '${_num(totals.grossTotal)} ج.م',
                    ),
                    _sum(
                      'الخصومات',
                      totals.discounts > 0.005
                          ? '- ${_num(totals.discounts)} ج.م'
                          : '0.00 ج.م',
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 6),
                      child: Divider(height: 1, color: blue),
                    ),
                    _sum(
                      'الصافي النهائي المطلوب',
                      '${_num(totals.netTotal)} ج.م',
                      strong: true,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sum(String label, String value, {bool strong = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontWeight: strong ? FontWeight.w900 : FontWeight.w700,
                  fontSize: strong ? 15 : 13.5,
                ),
              ),
            ),
            Text(
              value,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: strong ? 17 : 14,
                color: strong ? red : blue,
              ),
            ),
          ],
        ),
      );
}

class _ProductThumb extends StatelessWidget {
  const _ProductThumb({required this.imageUrl, required this.dpr});

  final String? imageUrl;
  final double dpr;

  static const size = 68.0;

  @override
  Widget build(BuildContext context) {
    final hasImage = Product.isValidImageUrl(imageUrl);
    return Container(
      width: size,
      height: size,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      // The watermark lives inside the RepaintBoundary that is exported, so
      // the saved / copied PNG carries it permanently.
      child: Stack(
        fit: StackFit.expand,
        children: [
          Padding(
            padding: const EdgeInsets.all(4),
            child: hasImage
                ? CachedNetworkImage(
                    imageUrl: imageUrl!.trim(),
                    fit: BoxFit.contain,
                    memCacheWidth: ProductImageMemCache.memWidth(size, dpr),
                    fadeInDuration: Duration.zero,
                    fadeOutDuration: Duration.zero,
                    placeholder: (_, __) => _fallback(),
                    errorWidget: (_, __, ___) => _fallback(),
                  )
                : _fallback(),
          ),
          if (hasImage) const SafeerWatermark(inset: 3),
        ],
      ),
    );
  }

  Widget _fallback() => Center(
        child: Icon(
          Icons.shopping_bag_outlined,
          size: 26,
          color: Colors.blueGrey.shade300,
        ),
      );
}
