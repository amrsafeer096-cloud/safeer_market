import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/backend/hub_backend.dart';
import '../../../../core/constants/app_currency.dart';
import '../../../../core/theme/app_palette.dart';
import '../../data/invoice_lookup_service.dart';
import '../../data/prep_receipt_pdf.dart';
import '../../domain/prep_receipt.dart';

/// Same receipt (and cashier QR payload) that «طباعة إيصال التحضير» prints.
Future<PrepReceipt> fetchPrepReceipt(String orderId) async {
  final client = Supabase.instance.client;
  final hub = HubApi.instance;
  Object? raw;
  var fromHub = false;
  if (hub.usable && hub.cloudKnownOffline) {
    raw = await hub.get('/api/orders/$orderId/receipt');
    fromHub = true;
  } else {
    try {
      raw = await client.rpc(
        'get_order_prep_receipt',
        params: {'p_order_id': orderId},
      );
    } catch (error) {
      if (!hub.usable || !looksLikeNetworkError(error)) rethrow;
      raw = await hub.get('/api/orders/$orderId/receipt');
      fromHub = true;
    }
  }
  if (raw is! Map) {
    throw Exception('استجابة غير متوقعة من السيرفر');
  }
  final receipt = PrepReceipt.fromJson(Map<String, dynamic>.from(raw));
  if (fromHub) return receipt;
  return enrichPrepReceiptProductMeta(client, receipt);
}

/// Opens the prep receipt (preview + print / share) for [orderId].
Future<void> showPrepReceiptSheet(
  BuildContext context, {
  required String orderId,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _PrepReceiptSheet(orderId: orderId),
  );
}

class _PrepReceiptSheet extends ConsumerStatefulWidget {
  const _PrepReceiptSheet({required this.orderId});

  final String orderId;

  @override
  ConsumerState<_PrepReceiptSheet> createState() => _PrepReceiptSheetState();
}

class _PrepReceiptSheetState extends ConsumerState<_PrepReceiptSheet> {
  PrepReceipt? _receipt;
  Object? _error;
  var _loading = true;
  var _busy = false;
  var _pollingFujitsu = false;
  var _posItemsPending = false;
  Timer? _pollTimer;
  var _pollAttempts = 0;

  static const _maxPollAttempts = 15; // ~30s at 2s interval
  static const _pollInterval = Duration(seconds: 2);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  /// Live receipt straight from `order_items` (never the cached copy).
  Future<PrepReceipt> _fetchReceipt() => fetchPrepReceipt(widget.orderId);

  /// True while an edit is open or the bridge has not yet rebuilt the POS
  /// order lines after the last edit — a QR scanned now would load stale items.
  Future<bool> _fetchPosItemsPending() async {
    final Map<String, dynamic>? row;
    try {
      row = await Supabase.instance.client
          .from('orders')
          .select(
            'fujitsu_order_id, items_updated_at, fujitsu_items_synced_at, '
            'is_being_edited',
          )
          .eq('id', widget.orderId)
          .maybeSingle();
    } catch (_) {
      return false;
    }
    if (row == null) return false;
    if (row['is_being_edited'] == true) return true;
    final fujitsuId = row['fujitsu_order_id']?.toString().trim() ?? '';
    if (fujitsuId.isEmpty) return false;
    final updated =
        DateTime.tryParse(row['items_updated_at']?.toString() ?? '');
    if (updated == null) return false;
    final synced =
        DateTime.tryParse(row['fujitsu_items_synced_at']?.toString() ?? '');
    return synced == null || synced.isBefore(updated);
  }

  bool _needsWait(PrepReceipt receipt) =>
      (receipt.waitingFujitsu && !receipt.hasFujitsuIds) || _posItemsPending;

  Future<void> _load({bool fromPoll = false}) async {
    if (!fromPoll) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final results = await Future.wait<Object>([
        _fetchReceipt(),
        _fetchPosItemsPending(),
      ]);
      if (!mounted) return;
      final receipt = results[0] as PrepReceipt;
      setState(() {
        _receipt = receipt;
        _posItemsPending = results[1] as bool;
        _loading = false;
        _error = null;
      });
      _maybeStartFujitsuPoll(receipt);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  void _maybeStartFujitsuPoll(PrepReceipt receipt) {
    if (!_needsWait(receipt)) {
      _pollTimer?.cancel();
      _pollTimer = null;
      _pollingFujitsu = false;
      return;
    }
    if (_pollTimer != null) return;
    _pollingFujitsu = true;
    _pollAttempts = 0;
    _pollTimer = Timer.periodic(_pollInterval, (_) async {
      if (!mounted) {
        _pollTimer?.cancel();
        return;
      }
      _pollAttempts++;
      if (_pollAttempts > _maxPollAttempts) {
        _pollTimer?.cancel();
        _pollTimer = null;
        if (mounted) setState(() => _pollingFujitsu = false);
        return;
      }
      await _load(fromPoll: true);
      final current = _receipt;
      if (current != null && !_needsWait(current)) {
        _pollTimer?.cancel();
        _pollTimer = null;
        if (mounted) setState(() => _pollingFujitsu = false);
      }
    });
  }

  /// Re-fetches the receipt right before acting so edits made after the sheet
  /// opened are always printed / encoded in the QR.
  Future<void> _run(Future<void> Function(PrepReceipt) action) async {
    if (_receipt == null) return;
    setState(() => _busy = true);
    try {
      final results = await Future.wait<Object>([
        _fetchReceipt(),
        _fetchPosItemsPending(),
      ]);
      if (!mounted) return;
      final receipt = results[0] as PrepReceipt;
      setState(() {
        _receipt = receipt;
        _posItemsPending = results[1] as bool;
      });
      if (_needsWait(receipt)) {
        _pollAttempts = 0;
        _maybeStartFujitsuPoll(receipt);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('جاري تحديث الأصناف على الكاشير... انتظر لحظات'),
          ),
        );
        return;
      }
      await action(receipt);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('تعذّر إنشاء الإيصال: $error'),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final height = MediaQuery.sizeOf(context).height * 0.92;
    final canPrint = _receipt != null &&
        !_receipt!.waitingFujitsu &&
        !_posItemsPending &&
        _receipt!.qrPayload.isNotEmpty;

    return SizedBox(
      height: height,
      child: Material(
        color: palette.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        child: Column(
          children: [
            const SizedBox(height: 8),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: palette.border,
                borderRadius: BorderRadius.circular(99),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'إيصال تحضير طلب توصيل',
                      style:
                          TextStyle(fontSize: 17, fontWeight: FontWeight.w900),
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
                        key: const Key('prep-receipt-print'),
                        onPressed: (_busy || !canPrint)
                            ? null
                            : () => _run(PrepReceiptPdf.print),
                        icon: const Icon(Icons.print_rounded),
                        label: const Text('طباعة'),
                      ),
                      OutlinedButton.icon(
                        key: const Key('prep-receipt-share'),
                        onPressed: (_busy || !canPrint)
                            ? null
                            : () => _run(PrepReceiptPdf.share),
                        icon: const Icon(Icons.share_rounded),
                        label: const Text('مشاركة PDF'),
                      ),
                      OutlinedButton.icon(
                        key: const Key('prep-receipt-copy-qr'),
                        onPressed: (_busy || !canPrint)
                            ? null
                            : () => _run((receipt) async {
                                  await Clipboard.setData(ClipboardData(
                                      text: receipt.cashierQrPayload));
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                        content:
                                            Text('تم نسخ بيانات الـ QR')),
                                  );
                                }),
                        icon: const Icon(Icons.qr_code_2_rounded),
                        label: const Text('نسخ QR'),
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
              Text('تعذّر تحميل الإيصال:\n$_error',
                  textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('إعادة المحاولة'),
              ),
              const SizedBox(height: 8),
              Text(
                'شغّل في Supabase:\n20261124010000_fujitsu_order_sync.sql',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: palette.muted),
              ),
            ],
          ),
        ),
      );
    }
    final r = _receipt!;
    final itemsSyncing = !r.waitingFujitsu && _posItemsPending;
    if (r.waitingFujitsu || itemsSyncing) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 36,
                height: 36,
                child: CircularProgressIndicator(strokeWidth: 3),
              ),
              const SizedBox(height: 20),
              Text(
                itemsSyncing
                    ? 'جاري تحديث الأصناف على الكاشير...'
                    : 'جاري تسجيل الطلب على الكاشير...',
                textAlign: TextAlign.center,
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              Text(
                !_pollingFujitsu
                    ? 'أعد المحاولة بعد تشغيل جسر المزامنة'
                    : itemsSyncing
                        ? 'تم تعديل الطلب — الطباعة متاحة بعد مزامنة الأصناف'
                        : 'انتظار رقم الطلب من فوجيتسو',
                textAlign: TextAlign.center,
                style: TextStyle(color: palette.muted),
              ),
              if (r.fujitsuSyncError != null &&
                  r.receiptNumber.trim().isEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  r.fujitsuSyncError!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.red.shade700,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: () {
                  _pollTimer?.cancel();
                  _pollTimer = null;
                  _pollAttempts = 0;
                  _load();
                },
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('تحديث'),
              ),
            ],
          ),
        ),
      );
    }

    final when = DateFormat('dd/MM/yyyy hh:mm a').format(r.createdAt);
    final qr = r.cashierQrPayload;
    final orderNo = r.fujitsuOrderId ?? r.receiptNumber;

    // Preview mirrors the thermal PDF: ~64mm content, shifted left (wide right pad).
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 260),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(4, 8, 28, 20),
          children: [
            const Text(
              'إيصال تحضير طلب توصيل',
              textAlign: TextAlign.center,
              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15),
            ),
            Text(
              r.storeName,
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14),
            ),
            const SizedBox(height: 4),
            Center(
              child: QrImageView(
                data: qr,
                size: 84,
                backgroundColor: Colors.white,
                padding: const EdgeInsets.all(3),
              ),
            ),
            const SizedBox(height: 3),
            if (r.isAppOrder)
              Container(
                width: double.infinity,
                color: Colors.black,
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Text(
                  r.orderSourceLabel,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    fontSize: 10.5,
                  ),
                ),
              )
            else
              Text(
                r.orderSourceLabel,
                textAlign: TextAlign.center,
                style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 10.5),
              ),
            const Divider(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      orderNo,
                      maxLines: 1,
                      style: const TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 15,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  when,
                  maxLines: 1,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 10,
                    color: palette.muted,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 3),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'المتلقي: ${r.takerName ?? '—'}',
                    style: const TextStyle(
                        fontWeight: FontWeight.w800, fontSize: 11.5),
                  ),
                ),
                Expanded(
                  child: Text(
                    'المحضر: ${r.preparerName ?? '—'}',
                    textAlign: TextAlign.end,
                    style: const TextStyle(
                        fontWeight: FontWeight.w800, fontSize: 11.5),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 3),
            Text(
              '${r.customerName ?? '—'}  •  ${r.phonesLabel}  •  ${r.paymentLabel}',
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 11.5),
            ),
            const SizedBox(height: 3),
            Text(
              r.address ?? '—',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 12.5,
                height: 1.2,
              ),
            ),
            if (r.deliveryInstructionsLine case final instructions?)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  instructions,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 11,
                    height: 1.2,
                  ),
                ),
              ),
            if (r.trimmedAdminNote case final note?) ...[
              const SizedBox(height: 4),
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.amber.shade50,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.orange.shade700, width: 1.2),
                ),
                child: Text(
                  'ملحوظة: $note',
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 12,
                    color: Colors.orange.shade900,
                  ),
                ),
              ),
            ],
            const Divider(height: 10),
            for (final group in r.groupedByCategory) ...[
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(top: 3, bottom: 1),
                padding:
                    const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                decoration: BoxDecoration(
                  color: const Color(0xFFEFEFEF),
                  border: Border(
                    top: BorderSide(color: palette.border, width: 0.7),
                    bottom: BorderSide(color: palette.border, width: 0.7),
                  ),
                ),
                child: Text(
                  '${group.key} (${group.value.length})',
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 11.5,
                  ),
                ),
              ),
              for (final item in group.value) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        item.productName,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 12.5,
                          height: 1.15,
                        ),
                      ),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 4, vertical: 1),
                            decoration: BoxDecoration(
                              border: Border.all(
                                  color: palette.border, width: 1),
                              borderRadius: BorderRadius.circular(3),
                            ),
                            child: Text(
                              item.quantityLabel,
                              style: const TextStyle(
                                fontWeight: FontWeight.w900,
                                fontSize: 11,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              [
                                if (item.barcode?.trim().isNotEmpty ?? false)
                                  item.barcode!.trim(),
                                if (item.stockLabel != null)
                                  'مخ:${item.stockLabel}',
                              ].join(' • '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w700,
                                color: Colors.grey.shade800,
                              ),
                            ),
                          ),
                          if (item.hasDiscount)
                            Padding(
                              padding:
                                  const EdgeInsetsDirectional.only(end: 4),
                              child: Text(
                                '[عرض]',
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.red.shade800,
                                ),
                              ),
                            ),
                          if (item.listLineTotal case final list?)
                            Padding(
                              padding:
                                  const EdgeInsetsDirectional.only(end: 4),
                              child: Text(
                                AppCurrency.of(list),
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.grey.shade600,
                                  decoration: TextDecoration.lineThrough,
                                ),
                              ),
                            ),
                          Text(
                            AppCurrency.of(item.lineTotal),
                            style: const TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (item.trimmedNotes case final note?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 1, right: 2),
                    child: Text(
                      'ملاحظة: $note',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 10.5,
                        color: Colors.amber.shade900,
                      ),
                    ),
                  ),
                Divider(height: 4, thickness: 0.6, color: palette.border),
              ],
            ],
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                border: Border.all(color: Colors.black, width: 1.3),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'عدد الأصناف: ${r.itemCount}',
                          style: const TextStyle(
                              fontWeight: FontWeight.w900, fontSize: 12.5),
                        ),
                      ),
                      Text(
                        'التوصيل: ${AppCurrency.of(r.deliveryFee)}',
                        style: const TextStyle(
                            fontWeight: FontWeight.w900, fontSize: 12.5),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'الإجمالي',
                          style: TextStyle(
                              fontWeight: FontWeight.w900, fontSize: 16),
                        ),
                      ),
                      Text(
                        AppCurrency.of(r.totalAmount),
                        style: const TextStyle(
                            fontWeight: FontWeight.w900, fontSize: 18),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'امسح الـ QR على الكاشير',
              textAlign: TextAlign.center,
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}
