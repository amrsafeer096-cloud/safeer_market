import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/constants/app_currency.dart';
import '../../../home/domain/entities/product.dart';
import '../../data/customer_order_share_pdf.dart';
import '../../data/invoice_lookup_service.dart';
import '../../domain/prep_receipt.dart';

/// Share customer order as a polished PNG / PDF card (not thermal).
Future<void> showCustomerOrderShareSheet(
  BuildContext context, {
  required String orderId,
}) async {
  final choice = await showModalBottomSheet<String>(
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
            onTap: () => Navigator.pop(ctx, 'png'),
          ),
          ListTile(
            key: const Key('share-order-pdf'),
            leading: const Icon(Icons.picture_as_pdf_rounded,
                color: Color(0xFFDC2626)),
            title: const Text('مشاركة كملف PDF'),
            onTap: () => Navigator.pop(ctx, 'pdf'),
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (choice == null || !context.mounted) return;

  if (choice == 'pdf') {
    try {
      final receipt = await loadInvoicePreview(
        Supabase.instance.client,
        orderId,
      );
      await CustomerOrderSharePdf.share(receipt);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم تجهيز ملف PDF للمشاركة')),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('تعذّر مشاركة PDF: $error'),
          backgroundColor: Colors.red,
        ),
      );
    }
    return;
  }

  await showDialog<void>(
    context: context,
    builder: (_) => _CustomerOrderShareDialog(
      orderId: orderId,
      autoSharePng: true,
    ),
  );
}

class _CustomerOrderShareDialog extends StatefulWidget {
  const _CustomerOrderShareDialog({
    required this.orderId,
    this.autoSharePng = false,
  });

  final String orderId;
  final bool autoSharePng;

  @override
  State<_CustomerOrderShareDialog> createState() =>
      _CustomerOrderShareDialogState();
}

class _CustomerOrderShareDialogState extends State<_CustomerOrderShareDialog> {
  final _cardKey = GlobalKey();
  PrepReceipt? _receipt;
  Object? _error;
  var _loading = true;
  var _busy = false;
  var _autoStarted = false;
  var _imagesReady = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _preloadImages(PrepReceipt receipt) async {
    final urls = <String>{
      for (final item in receipt.items)
        if (Product.isValidImageUrl(item.imageUrl)) item.imageUrl!.trim(),
    };
    if (urls.isEmpty || !mounted) {
      _imagesReady = true;
      return;
    }
    final dpr = MediaQuery.devicePixelRatioOf(context);
    await Future.wait(urls.map((url) async {
      try {
        final provider = ResizeImage.resizeIfNeeded(
          ProductImageMemCache.memWidth(42, dpr),
          null,
          CachedNetworkImageProvider(url, maxWidth: 180),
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
    });
    try {
      final receipt = await loadInvoicePreview(
        Supabase.instance.client,
        widget.orderId,
      );
      if (!mounted) return;
      setState(() {
        _receipt = receipt;
        _loading = false;
      });
      await _preloadImages(receipt);
      if (!mounted) return;
      setState(() {});
      if (widget.autoSharePng && !_autoStarted) {
        _autoStarted = true;
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          // Two frames so thumbnails paint after precache.
          await Future<void>.delayed(const Duration(milliseconds: 120));
          if (mounted) _sharePng(closeAfter: true);
        });
      }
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
    // Wait until layout settles so the brand header is not clipped.
    await Future<void>.delayed(const Duration(milliseconds: 40));
    final image = await boundary.toImage(pixelRatio: 3.0);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return bytes?.buffer.asUint8List();
  }

  Future<void> _sharePng({bool closeAfter = false}) async {
    final receipt = _receipt;
    if (receipt == null || _busy) return;
    setState(() => _busy = true);
    try {
      if (!_imagesReady) await _preloadImages(receipt);
      // Let Flutter's text engine paint Arabic correctly via RepaintBoundary.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final png = await _capturePng();
      if (png == null || png.isEmpty) {
        throw Exception('تعذّر التقاط الصورة');
      }
      final stamp = DateFormat('yyyyMMdd_HHmm').format(DateTime.now());
      final no = (receipt.fujitsuOrderId ?? receipt.receiptNumber)
          .replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
      final name = 'safeer_order_${no}_$stamp.png';
      await SharePlus.instance.share(
        ShareParams(
          files: [
            XFile.fromData(png, mimeType: 'image/png', name: name),
          ],
          fileNameOverrides: [name],
          text: 'طلب سفير ماركت #$no',
        ),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم تجهيز الصورة للمشاركة')),
      );
      if (closeAfter && mounted) Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('تعذّر مشاركة الصورة: $error'),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 540,
          maxHeight: size.height * 0.92,
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'مشاركة طلب العميل',
                      style:
                          TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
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
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                child: FilledButton.icon(
                  key: const Key('share-order-png-again'),
                  onPressed: (_receipt == null || _busy)
                      ? null
                      : () => _sharePng(),
                  icon: const Icon(Icons.image_rounded),
                  label: Text(_busy ? 'جاري التجهيز...' : 'مشاركة كصورة (PNG)'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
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
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
      child: Center(
        child: RepaintBoundary(
          key: _cardKey,
          child: _ShareOrderCard(receipt: _receipt!),
        ),
      ),
    );
  }
}

/// Shared mem-cache sizing for 42px product thumbs in the share card.
abstract final class ProductImageMemCache {
  static int memWidth(double logical, double dpr) =>
      (logical * dpr).round().clamp(64, 180);
}

class _ShareOrderCard extends StatelessWidget {
  const _ShareOrderCard({required this.receipt});

  final PrepReceipt receipt;

  static const royal = Color(0xFF1E3A8A);
  static const blue = Color(0xFF1D4ED8);
  static const red = Color(0xFFDC2626);
  static const zebra = Color(0xFFF8FAFC);
  static const border = Color(0xFFE2E8F0);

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
          width: 460,
          color: Colors.white,
          // Extra top padding so RepaintBoundary capture never clips brand.
          padding: const EdgeInsets.fromLTRB(18, 22, 18, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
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
                        fontSize: 24,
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
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'رقم الطلب: $orderNo',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w900,
                        color: red,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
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
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      receipt.address ?? '—',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'أصناف الطلب',
                style: TextStyle(
                  fontSize: 14,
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
                        horizontal: 10,
                        vertical: 10,
                      ),
                      child: const Row(
                        children: [
                          SizedBox(
                            width: 28,
                            child: Text(
                              '#',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          Expanded(
                            flex: 4,
                            child: Text(
                              'الصنف',
                              style: TextStyle(
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              'الكمية',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              'السعر',
                              textAlign: TextAlign.end,
                              style: TextStyle(
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              'الإجمالي',
                              textAlign: TextAlign.end,
                              style: TextStyle(
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                                fontSize: 12,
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
                          horizontal: 10,
                          vertical: 9,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            SizedBox(
                              width: 28,
                              child: Text(
                                '${i + 1}',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w900,
                                  color: blue,
                                ),
                              ),
                            ),
                            Expanded(
                              flex: 4,
                              child: Row(
                                children: [
                                  _ProductThumb(
                                    imageUrl: receipt.items[i].imageUrl,
                                    dpr: dpr,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      receipt.items[i].productName,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13,
                                        height: 1.25,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: Center(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFDBEAFE),
                                    borderRadius: BorderRadius.circular(99),
                                  ),
                                  child: Text(
                                    receipt.items[i].quantityLabel,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                      fontSize: 11.5,
                                      color: royal,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                AppCurrency.of(receipt.items[i].unitPrice),
                                textAlign: TextAlign.end,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 12.5,
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                AppCurrency.of(receipt.items[i].lineTotal),
                                textAlign: TextAlign.end,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w900,
                                  fontSize: 12.5,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFEFF6FF),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: blue.withValues(alpha: 0.4)),
                ),
                child: Column(
                  children: [
                    _sum('إجمالي المنتجات', AppCurrency.of(receipt.itemsTotal)),
                    _sum('رسوم التوصيل', AppCurrency.of(receipt.deliveryFee)),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 6),
                      child: Divider(height: 1, color: blue),
                    ),
                    _sum(
                      'الإجمالي النهائي',
                      AppCurrency.of(receipt.totalAmount),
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
                  fontSize: strong ? 14.5 : 13,
                ),
              ),
            ),
            Text(
              value,
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: strong ? 16 : 13.5,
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

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 42,
      height: 42,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Product.isValidImageUrl(imageUrl)
          ? CachedNetworkImage(
              imageUrl: imageUrl!.trim(),
              fit: BoxFit.cover,
              memCacheWidth: ProductImageMemCache.memWidth(42, dpr),
              fadeInDuration: Duration.zero,
              fadeOutDuration: Duration.zero,
              placeholder: (_, __) => _fallback(),
              errorWidget: (_, __, ___) => _fallback(),
            )
          : _fallback(),
    );
  }

  Widget _fallback() => ColoredBox(
        color: const Color(0xFFF1F5F9),
        child: Icon(
          Icons.shopping_bag_outlined,
          size: 20,
          color: Colors.blueGrey.shade300,
        ),
      );
}
