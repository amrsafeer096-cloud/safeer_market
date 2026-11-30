import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/constants/app_currency.dart';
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
      final receipt = await loadInvoicePreview(
        Supabase.instance.client,
        widget.orderId,
      );
      if (!mounted) return;
      setState(() {
        _receipt = receipt;
        _loading = false;
      });
      if (widget.autoSharePng && !_autoStarted) {
        _autoStarted = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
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
    final image = await boundary.toImage(pixelRatio: 3.0);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return bytes?.buffer.asUint8List();
  }

  Future<void> _sharePng({bool closeAfter = false}) async {
    final receipt = _receipt;
    if (receipt == null || _busy) return;
    setState(() => _busy = true);
    try {
      // Let the frame paint the card before capturing.
      await Future<void>.delayed(const Duration(milliseconds: 80));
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
          maxWidth: 520,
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
      padding: const EdgeInsets.all(12),
      child: Center(
        child: RepaintBoundary(
          key: _cardKey,
          child: _ShareOrderCard(receipt: _receipt!),
        ),
      ),
    );
  }
}

class _ShareOrderCard extends StatelessWidget {
  const _ShareOrderCard({required this.receipt});

  final PrepReceipt receipt;

  static const blue = Color(0xFF1D4ED8);
  static const red = Color(0xFFDC2626);

  @override
  Widget build(BuildContext context) {
    final when = DateFormat('dd/MM/yyyy hh:mm a').format(receipt.createdAt);
    final orderNo = receipt.fujitsuOrderId ?? receipt.receiptNumber;

    return Container(
      width: 440,
      color: Colors.white,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFEFF6FF),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: blue.withValues(alpha: 0.45)),
            ),
            child: Column(
              children: [
                const Text(
                  'سفير ماركت',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w900,
                    color: blue,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'يسرُّنا مشاركتك الطلب الخاص بك يوم $when',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'رقم الطلب: $orderNo',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w900,
                    color: red,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFCBD5E1)),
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
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          const Text(
            'أصناف الطلب',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w900,
              color: blue,
            ),
          ),
          const SizedBox(height: 8),
          Container(
            decoration: BoxDecoration(
              border: Border.all(color: const Color(0xFFCBD5E1)),
              borderRadius: BorderRadius.circular(10),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                Container(
                  color: blue.withValues(alpha: 0.1),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                  child: const Row(
                    children: [
                      SizedBox(
                          width: 26,
                          child: Text('#',
                              style: TextStyle(fontWeight: FontWeight.w900))),
                      Expanded(
                          flex: 3,
                          child: Text('الصنف',
                              style: TextStyle(fontWeight: FontWeight.w900))),
                      Expanded(
                          child: Text('الكمية',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontWeight: FontWeight.w900))),
                      Expanded(
                          child: Text('السعر',
                              textAlign: TextAlign.end,
                              style: TextStyle(fontWeight: FontWeight.w900))),
                      Expanded(
                          child: Text('الإجمالي',
                              textAlign: TextAlign.end,
                              style: TextStyle(fontWeight: FontWeight.w900))),
                    ],
                  ),
                ),
                for (var i = 0; i < receipt.items.length; i++) ...[
                  if (i > 0)
                    const Divider(height: 1, color: Color(0xFFE2E8F0)),
                  Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 26,
                          child: Text(
                            '${i + 1}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w900,
                              color: blue,
                            ),
                          ),
                        ),
                        Expanded(
                          flex: 3,
                          child: Text(
                            receipt.items[i].productName,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            receipt.items[i].quantityLabel,
                            textAlign: TextAlign.center,
                            style:
                                const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            AppCurrency.of(receipt.items[i].unitPrice),
                            textAlign: TextAlign.end,
                            style:
                                const TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            AppCurrency.of(receipt.items[i].lineTotal),
                            textAlign: TextAlign.end,
                            style:
                                const TextStyle(fontWeight: FontWeight.w900),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFEFF6FF),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: blue.withValues(alpha: 0.4)),
            ),
            child: Column(
              children: [
                _sum('إجمالي المنتجات', AppCurrency.of(receipt.itemsTotal)),
                _sum('رسوم التوصيل', AppCurrency.of(receipt.deliveryFee)),
                const Divider(height: 14),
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
