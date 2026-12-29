import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/constants/app_currency.dart';
import '../../../../core/theme/app_palette.dart';
import '../../data/invoice_lookup_service.dart';
import '../../data/invoice_pdf.dart';
import '../../data/order_fujitsu_invoice_service.dart';
import '../../domain/prep_receipt.dart';
import 'order_activity_log_card.dart';
import 'order_invoice_actions.dart';

/// Receipt-style invoice preview for التقارير — **no QR** (not scannable).
Future<void> showInvoicePreviewSheet(
  BuildContext context, {
  required String orderId,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (_) => _InvoicePreviewDialog(orderId: orderId),
  );
}

class _InvoicePreviewDialog extends StatefulWidget {
  const _InvoicePreviewDialog({required this.orderId});

  final String orderId;

  @override
  State<_InvoicePreviewDialog> createState() => _InvoicePreviewDialogState();
}

class _InvoicePreviewDialogState extends State<_InvoicePreviewDialog> {
  PrepReceipt? _receipt;
  Map<String, dynamic>? _order;
  Object? _error;
  var _loading = true;
  var _pdfBusy = false;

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
    unawaited(_loadOrder());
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
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  Future<void> _loadOrder() async {
    try {
      final order = await loadOrderWithInvoice(widget.orderId);
      if (mounted) setState(() => _order = order);
    } catch (_) {}
  }

  Future<void> _runPdf(
    Future<void> Function(PrepReceipt) action,
    String okMessage,
  ) async {
    final receipt = _receipt;
    if (receipt == null || _pdfBusy) return;
    setState(() => _pdfBusy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action(receipt);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(okMessage)));
    } catch (error) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text('تعذّر إنشاء PDF الفاتورة: $error'),
          backgroundColor: const Color(0xFFD32F2F),
        ));
    } finally {
      if (mounted) setState(() => _pdfBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 720;

    return Dialog(
      insetPadding: EdgeInsets.symmetric(
        horizontal: wide ? 48 : 12,
        vertical: wide ? 24 : 12,
      ),
      backgroundColor: palette.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 720,
          maxHeight: size.height * 0.92,
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'فاتورة سفير ماركت',
                      key: const Key('invoice-preview-title'),
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w900,
                        color: palette.accent,
                      ),
                    ),
                  ),
                  if (_receipt != null) ...[
                    IconButton(
                      tooltip: 'طباعة',
                      key: const Key('invoice-print'),
                      onPressed: _pdfBusy
                          ? null
                          : () => _runPdf(
                                InvoicePdf.print,
                                'تم فتح نافذة الطباعة',
                              ),
                      icon: const Icon(Icons.print_rounded),
                    ),
                    IconButton(
                      tooltip: 'تصدير PDF',
                      key: const Key('invoice-export-pdf'),
                      onPressed: _pdfBusy
                          ? null
                          : () => _runPdf(
                                InvoicePdf.export,
                                'تم تجهيز PDF الفاتورة',
                              ),
                      icon: const Icon(Icons.picture_as_pdf_rounded),
                    ),
                    IconButton(
                      tooltip: 'مشاركة PDF',
                      key: const Key('invoice-share-pdf'),
                      onPressed: _pdfBusy
                          ? null
                          : () => _runPdf(
                                InvoicePdf.share,
                                'جاهز للمشاركة',
                              ),
                      icon: const Icon(Icons.share_rounded),
                    ),
                  ],
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            if (_pdfBusy) const LinearProgressIndicator(minHeight: 2),
            Expanded(child: _body(palette)),
            if (_receipt != null)
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton.icon(
                        key: const Key('invoice-print-btn'),
                        onPressed: _pdfBusy
                            ? null
                            : () => _runPdf(
                                  InvoicePdf.print,
                                  'تم فتح نافذة الطباعة',
                                ),
                        icon: const Icon(Icons.print_rounded, size: 18),
                        label: const Text('طباعة'),
                      ),
                      FilledButton.tonalIcon(
                        key: const Key('invoice-export-btn'),
                        onPressed: _pdfBusy
                            ? null
                            : () => _runPdf(
                                  InvoicePdf.export,
                                  'تم تجهيز PDF الفاتورة',
                                ),
                        icon: const Icon(Icons.picture_as_pdf_rounded, size: 18),
                        label: const Text('تصدير / مشاركة PDF'),
                      ),
                      OutlinedButton.icon(
                        key: const Key('invoice-share-btn'),
                        onPressed: _pdfBusy
                            ? null
                            : () => _runPdf(
                                  InvoicePdf.share,
                                  'جاهز للمشاركة',
                                ),
                        icon: const Icon(Icons.share_rounded, size: 18),
                        label: const Text('مشاركة'),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _body(AppPalette palette) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('تعذّر تحميل الفاتورة:\n$_error',
                  textAlign: TextAlign.center),
              const SizedBox(height: 12),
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

    final r = _receipt!;
    final when = DateFormat('dd/MM/yyyy hh:mm a').format(r.createdAt);
    final orderNo = r.fujitsuOrderId ?? r.receiptNumber;

    return ListView(
      key: const Key('invoice-preview-body'),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
      children: [
        Text(
          r.storeName,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 20,
            color: palette.accent,
          ),
        ),
        Text(
          r.branchName,
          textAlign: TextAlign.center,
          style: TextStyle(color: palette.muted, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: palette.accent.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: palette.accent.withValues(alpha: 0.25)),
          ),
          child: Column(
            children: [
              _kv('رقم الطلب', orderNo),
              _kv('التاريخ والوقت', when),
              _kv('العميل', r.customerName ?? '—'),
              _kv('الموبايل', r.phonesLabel),
              _kv('العنوان', r.address ?? '—'),
              _kv('المتلقي', r.takerName ?? '—'),
              _kv('المحضر', r.preparerName ?? '—'),
              _kv('الطيار', r.driverName ?? '—'),
              _kv('طريقة الدفع', r.paymentLabel),
            ],
          ),
        ),
        if (_order != null) ...[
          const SizedBox(height: 12),
          Container(
            key: const Key('invoice-preview-pos'),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: palette.card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: palette.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'فاتورة السيستم (فوجيتسو)',
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    color: palette.accent,
                  ),
                ),
                const SizedBox(height: 8),
                OrderInvoiceActions(order: _order!, report: true),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        Text(
          'أصناف الطلب',
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 15,
            color: palette.accent,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          decoration: BoxDecoration(
            border: Border.all(color: palette.border),
            borderRadius: BorderRadius.circular(10),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              Container(
                color: palette.accent.withValues(alpha: 0.1),
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: const Row(
                  children: [
                    SizedBox(
                      width: 28,
                      child: Text('#',
                          style: TextStyle(fontWeight: FontWeight.w900)),
                    ),
                    Expanded(
                      flex: 3,
                      child: Text('الصنف',
                          style: TextStyle(fontWeight: FontWeight.w900)),
                    ),
                    Expanded(
                      child: Text('الكمية',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontWeight: FontWeight.w900)),
                    ),
                    Expanded(
                      child: Text('السعر',
                          textAlign: TextAlign.end,
                          style: TextStyle(fontWeight: FontWeight.w900)),
                    ),
                    Expanded(
                      child: Text('الإجمالي',
                          textAlign: TextAlign.end,
                          style: TextStyle(fontWeight: FontWeight.w900)),
                    ),
                  ],
                ),
              ),
              for (var i = 0; i < r.items.length; i++) ...[
                if (i > 0) Divider(height: 1, color: palette.border),
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 28,
                        child: Text(
                          '${i + 1}',
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            color: palette.accent,
                          ),
                        ),
                      ),
                      Expanded(
                        flex: 3,
                        child: Text(
                          r.items[i].productName,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          r.items[i].quantityLabel,
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          AppCurrency.of(r.items[i].unitPrice),
                          textAlign: TextAlign.end,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          AppCurrency.of(r.items[i].lineTotal),
                          textAlign: TextAlign.end,
                          style: const TextStyle(fontWeight: FontWeight.w900),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        OrderActivityLogCard(orderId: widget.orderId),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: palette.background,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: palette.border),
          ),
          child: Column(
            children: [
              _kv('إجمالي الأصناف', AppCurrency.of(r.itemsTotal)),
              _kv('رسوم التوصيل', AppCurrency.of(r.deliveryFee)),
              const Divider(height: 16),
              _kv('الإجمالي النهائي', AppCurrency.of(r.totalAmount),
                  strong: true),
            ],
          ),
        ),
      ],
    );
  }

  Widget _kv(String label, String value, {bool strong = false}) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '$label: ',
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: strong ? 14.5 : 13,
                color: strong ? null : null,
              ),
            ),
            Expanded(
              child: Text(
                value,
                style: TextStyle(
                  fontWeight: strong ? FontWeight.w900 : FontWeight.w600,
                  fontSize: strong ? 15 : 13,
                ),
              ),
            ),
          ],
        ),
      );
}
