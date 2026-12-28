import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/constants/app_currency.dart';
import '../../../../core/network/supabase_providers.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../../core/widgets/barcode_scan_icon.dart';
import '../../domain/daily_order_number.dart';
import '../../domain/entities/order_status.dart';
import '../providers/staff_session_providers.dart';
import 'order_source_badge.dart';

/// Today's orders for the logged-in taker (by `taker_name`).
final takerTodayOrdersProvider =
    StreamProvider.autoDispose<List<Map<String, dynamic>>>((ref) {
  final staff = ref.watch(staffSessionProvider);
  final name = staff?.name.trim() ?? '';
  if (name.isEmpty) {
    return Stream.value(const []);
  }
  final client = ref.watch(supabaseClientProvider);

  Future<List<Map<String, dynamic>>> fetch() async {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day).toUtc();

    Future<List<Map<String, dynamic>>> query(String columns) async {
      final rows = await client
          .from('orders')
          .select(columns)
          .eq('taker_name', name)
          .gte('created_at', start.toIso8601String())
          .order('created_at', ascending: false)
          .limit(100);
      return List<Map<String, dynamic>>.from(rows as List);
    }

    // Prefer updated_at for the live timer; fall back if the column is absent.
    const withUpdated =
        'id, status, created_at, updated_at, prep_completed_at, '
        'customer_name, customer_phone, taker_name, driver_name, preparer_name, '
        'delivery_fee, total_amount, address_details, payment_method, '
        'fujitsu_order_id, delivery_area, order_source, daily_order_number';
    const withoutUpdated =
        'id, status, created_at, prep_completed_at, '
        'customer_name, customer_phone, taker_name, driver_name, preparer_name, '
        'delivery_fee, total_amount, address_details, payment_method, '
        'fujitsu_order_id, delivery_area, order_source';
    try {
      final rows = await query(withUpdated);
      fillMissingDailyOrderNumbers(rows);
      return rows;
    } catch (error) {
      final message = '$error'.toLowerCase();
      if (message.contains('updated_at') ||
          message.contains('daily_order_number')) {
        debugPrint(
            'طلبات اليوم: falling back to columns without daily number');
        final rows = await query(withoutUpdated);
        fillMissingDailyOrderNumbers(rows);
        return rows;
      }
      rethrow;
    }
  }

  final controller =
      StreamController<List<Map<String, dynamic>>>.broadcast();
  var closed = false;

  Future<void> push() async {
    try {
      final rows = await fetch();
      if (!closed && !controller.isClosed) controller.add(rows);
    } catch (error, stack) {
      debugPrint('طلبات اليوم fetch failed: $error');
      developer.log(
        'طلبات اليوم fetch failed',
        name: 'PhoneOrderTodayPanel',
        error: error,
        stackTrace: stack,
      );
      if (!closed && !controller.isClosed) {
        controller.addError(error, stack);
      }
    }
  }

  unawaited(push());
  final poll = Timer.periodic(const Duration(seconds: 5), (_) => push());

  final channel = client.channel('phone-order-today-$name');
  channel
      .onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'orders',
        callback: (_) => push(),
      )
      .subscribe();

  ref.onDispose(() {
    closed = true;
    poll.cancel();
    unawaited(client.removeChannel(channel));
    unawaited(controller.close());
  });

  return controller.stream;
});

/// Right-side «طلبات اليوم» for the logged-in taker.
class PhoneOrderTodayPanel extends ConsumerWidget {
  const PhoneOrderTodayPanel({
    super.key,
    this.width = defaultWidth,
    this.onHide,
  });

  static const defaultWidth = 200.0;

  /// Panel width (resizable from the receive-orders split layout).
  final double width;

  /// Collapses this column so the main Reception workspace can expand.
  final VoidCallback? onHide;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final orders = ref.watch(takerTodayOrdersProvider);

    return Material(
      color: palette.card,
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 6, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'طلبات اليوم',
                      key: const Key('phone-order-today-title'),
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 14,
                        color: palette.accent,
                      ),
                    ),
                  ),
                  if (onHide != null)
                    IconButton(
                      key: const Key('phone-order-today-hide'),
                      tooltip: 'إخفاء طلبات اليوم',
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 32,
                      ),
                      onPressed: onHide,
                      icon: Icon(
                        Icons.view_sidebar_outlined,
                        size: 20,
                        color: palette.muted,
                      ),
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: orders.when(
                loading: () =>
                    const Center(child: CircularProgressIndicator()),
                error: (error, _) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(
                      'تعذّر التحميل\n$error',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: palette.muted, fontSize: 11),
                    ),
                  ),
                ),
                data: (list) {
                  if (list.isEmpty) {
                    return Center(
                      child: Text(
                        'لا طلبات اليوم',
                        style:
                            TextStyle(color: palette.muted, fontSize: 12),
                      ),
                    );
                  }
                  return ListView.separated(
                    key: const Key('phone-order-today-list'),
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    itemCount: list.length,
                    separatorBuilder: (_, __) =>
                        Divider(height: 1, color: palette.border),
                    itemBuilder: (context, i) =>
                        _TodayOrderCard(order: list[i]),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TodayOrderCard extends StatelessWidget {
  const _TodayOrderCard({required this.order});

  final Map<String, dynamic> order;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final status = OrderStatus.normalize('${order['status'] ?? ''}');
    final name = (order['customer_name'] ?? 'عميل').toString().trim();
    final phone = (order['customer_phone'] ?? '').toString().trim();
    final label = todayStatusLabel(status);
    final color = todayStatusColor(status);
    final id = '${order['id']}';

    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: Key('phone-order-today-$id'),
        onTap: () => showTodayOrderInspection(context, orderId: id),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                dailyOrderBadge(order),
                style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12),
              ),
              Text(
                name.isEmpty ? 'عميل' : name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12),
              ),
              if (phone.isNotEmpty)
                Text(
                  phone,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: palette.muted),
                ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: color.withValues(alpha: 0.35)),
                    ),
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        color: color,
                      ),
                    ),
                  ),
                  if ('${order['order_source'] ?? ''}' == 'external') ...[
                    const SizedBox(width: 4),
                    OrderSourceBadge(
                      orderSource: 'external',
                      compact: true,
                    ),
                  ],
                  const Spacer(),
                  _StatusElapsedTimer(order: order),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

String todayStatusLabel(String status) => switch (status) {
      'pending' => 'انتظار',
      'preparing' => 'تحضير',
      'ready_for_delivery' => 'جاهز',
      'out_for_delivery' => 'توصيل',
      'delivered' => 'تم',
      'cancelled' => 'ملغي',
      _ => status,
    };

Color todayStatusColor(String status) => switch (status) {
      'pending' => Colors.blueGrey,
      'preparing' => Colors.orange,
      'ready_for_delivery' => Colors.purple,
      'out_for_delivery' => Colors.blue,
      'delivered' => Colors.green,
      'cancelled' => Colors.red,
      _ => Colors.grey,
    };

/// Live MM:SS / HH:MM from last status change (`updated_at` preferred).
class _StatusElapsedTimer extends StatefulWidget {
  const _StatusElapsedTimer({required this.order});

  final Map<String, dynamic> order;

  @override
  State<_StatusElapsedTimer> createState() => _StatusElapsedTimerState();
}

class _StatusElapsedTimerState extends State<_StatusElapsedTimer> {
  Timer? _tick;
  String? _lastStatus;
  DateTime? _statusChangedAt;

  @override
  void initState() {
    super.initState();
    _lastStatus =
        OrderStatus.normalize('${widget.order['status'] ?? ''}');
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didUpdateWidget(covariant _StatusElapsedTimer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final status =
        OrderStatus.normalize('${widget.order['status'] ?? ''}');
    if (_lastStatus != null && _lastStatus != status) {
      _statusChangedAt = DateTime.now();
    }
    _lastStatus = status;
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  DateTime _anchor() {
    if (_statusChangedAt != null) return _statusChangedAt!;

    final status = OrderStatus.normalize('${widget.order['status'] ?? ''}');
    DateTime? parse(Object? raw) => DateTime.tryParse('$raw')?.toLocal();

    final updated = parse(widget.order['updated_at']);
    if (updated != null) return updated;
    if (status == OrderStatus.readyForDelivery.value) {
      final prep = parse(widget.order['prep_completed_at']);
      if (prep != null) return prep;
    }
    return parse(widget.order['created_at']) ?? DateTime.now();
  }

  String _format(Duration d) {
    final total = d.inSeconds.clamp(0, 99 * 3600);
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    if (h > 0) {
      return '${h.toString().padLeft(2, '0')}:'
          '${m.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:'
        '${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final elapsed = DateTime.now().difference(_anchor());
    return Text(
      _format(elapsed),
      key: Key('today-timer-${widget.order['id']}'),
      style: const TextStyle(
        fontFeatures: [FontFeature.tabularFigures()],
        fontWeight: FontWeight.w900,
        fontSize: 12,
        fontFamily: 'monospace',
      ),
    );
  }
}

Future<void> showTodayOrderInspection(
  BuildContext context, {
  required String orderId,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => _TodayOrderInspectionDialog(orderId: orderId),
  );
}

class _TodayOrderInspectionDialog extends ConsumerStatefulWidget {
  const _TodayOrderInspectionDialog({required this.orderId});

  final String orderId;

  @override
  ConsumerState<_TodayOrderInspectionDialog> createState() =>
      _TodayOrderInspectionDialogState();
}

class _TodayOrderInspectionDialogState
    extends ConsumerState<_TodayOrderInspectionDialog> {
  Map<String, dynamic>? _order;
  List<Map<String, dynamic>> _items = const [];
  Object? _error;
  var _loading = true;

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
      final client = ref.read(supabaseClientProvider);
      final order = await client
          .from('orders')
          .select(
            'id, status, created_at, updated_at, prep_completed_at, '
            'customer_name, customer_phone, taker_name, preparer_name, '
            'driver_name, delivery_fee, total_amount, address_details, '
            'payment_method, fujitsu_order_id, delivery_area',
          )
          .eq('id', widget.orderId)
          .maybeSingle();
      final items = await client
          .from('order_items')
          .select(
            'id, quantity, price_at_time, weight_in_grams, '
            'products(name, barcode)',
          )
          .eq('order_id', widget.orderId);
      if (!mounted) return;
      setState(() {
        _order = order == null ? null : Map<String, dynamic>.from(order);
        _items = [
          for (final row in items as List)
            Map<String, dynamic>.from(row as Map),
        ];
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  String _paymentLabel(String? raw) => switch ((raw ?? '').toLowerCase()) {
        'cash' || 'cash_on_delivery' => 'نقدي',
        'visa_on_delivery' => 'فيزا عند الاستلام',
        'card' || 'visa' => 'فيزا أونلاين',
        'instapay' => 'إنستا باي',
        'paid_in_store' => 'مدفوع في المحل',
        _ => (raw?.trim().isNotEmpty ?? false) ? raw!.trim() : '—',
      };

  String _dash(Object? value) {
    final text = value?.toString().trim();
    return (text == null || text.isEmpty) ? '—' : text;
  }

  double _lineTotal(Map<String, dynamic> item) {
    final price = (item['price_at_time'] as num?)?.toDouble() ?? 0;
    final qty = (item['quantity'] as num?)?.toDouble() ?? 1;
    final grams = item['weight_in_grams'];
    if (grams is num && grams > 0) return price;
    return price * qty;
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final dateFmt = DateFormat('dd/MM/yyyy hh:mm a');
    final order = _order;
    final media = MediaQuery.sizeOf(context);
    final dialogWidth = media.width >= 1000
        ? 920.0
        : media.width >= 700
            ? media.width * 0.88
            : media.width * 0.96;
    final dialogHeight = media.height * 0.86;

    final deliveryFee = (order?['delivery_fee'] as num?)?.toDouble() ?? 0;
    final grandTotal = (order?['total_amount'] as num?)?.toDouble() ?? 0;
    final itemsTotal = _items.fold<double>(0, (sum, row) => sum + _lineTotal(row));

    return Dialog(
      key: const Key('phone-order-today-inspection'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: dialogWidth,
          maxHeight: dialogHeight,
          minWidth: media.width < 600 ? 0 : 560,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'تفاصيل طلب اليوم',
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 18,
                        color: palette.onSurface,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'إغلاق',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? Center(
                            child:
                                Text('$_error', textAlign: TextAlign.center))
                        : order == null
                            ? const Center(child: Text('الطلب غير موجود'))
                            : ListView(
                                children: [
                                  _SummaryGrid(
                                    cells: [
                                      (
                                        'العميل',
                                        _dash(order['customer_name']),
                                      ),
                                      (
                                        'التليفون',
                                        _dash(order['customer_phone']),
                                      ),
                                      (
                                        'العنوان',
                                        _dash(order['address_details']),
                                      ),
                                      (
                                        'المنطقة',
                                        _dash(order['delivery_area']),
                                      ),
                                      (
                                        'الحالة',
                                        todayStatusLabel(
                                          OrderStatus.normalize(
                                            '${order['status'] ?? ''}',
                                          ),
                                        ),
                                      ),
                                      (
                                        'وقت الطلب',
                                        dateFmt.format(
                                          DateTime.tryParse(
                                                      '${order['created_at']}')
                                                  ?.toLocal() ??
                                              DateTime.now(),
                                        ),
                                      ),
                                      (
                                        'المتلقي',
                                        _dash(order['taker_name']),
                                      ),
                                      (
                                        'المحضر',
                                        _dash(order['preparer_name']),
                                      ),
                                      (
                                        'السائق',
                                        _dash(order['driver_name']),
                                      ),
                                      (
                                        'طريقة الدفع',
                                        _paymentLabel(
                                          order['payment_method']?.toString(),
                                        ),
                                      ),
                                      (
                                        'رقم فوجيتسو',
                                        _dash(order['fujitsu_order_id']),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 16),
                                  Text(
                                    'الأصناف (${_items.length})',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w900,
                                      color: palette.accent,
                                      fontSize: 15,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  _ItemsTable(items: _items),
                                  const SizedBox(height: 14),
                                  _TotalsBar(
                                    itemsTotal: itemsTotal,
                                    deliveryFee: deliveryFee,
                                    grandTotal: grandTotal > 0
                                        ? grandTotal
                                        : itemsTotal + deliveryFee,
                                  ),
                                ],
                              ),
              ),
              const SizedBox(height: 10),
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: FilledButton.icon(
                  key: const Key('phone-order-today-back'),
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.arrow_forward_rounded),
                  label: const Text('رجوع للطلب الحالي'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SummaryGrid extends StatelessWidget {
  const _SummaryGrid({required this.cells});

  final List<(String, String)> cells;

  Widget _cell(AppPalette palette, int index) {
    if (index >= cells.length) return const SizedBox.shrink();
    final (label, value) = cells[index];
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: palette.muted,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
              height: 1.25,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return LayoutBuilder(builder: (context, constraints) {
      final columns = constraints.maxWidth >= 820
          ? 4
          : constraints.maxWidth >= 560
              ? 3
              : 2;
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: palette.background,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: palette.border),
        ),
        child: Table(
          columnWidths: {
            for (var i = 0; i < columns; i++) i: const FlexColumnWidth(1),
          },
          defaultVerticalAlignment: TableCellVerticalAlignment.top,
          children: [
            for (var row = 0; row < (cells.length / columns).ceil(); row++)
              TableRow(
                children: [
                  for (var col = 0; col < columns; col++)
                    _cell(palette, row * columns + col),
                ],
              ),
          ],
        ),
      );
    });
  }
}

class _ItemsTable extends StatelessWidget {
  const _ItemsTable({required this.items});

  final List<Map<String, dynamic>> items;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    if (items.isEmpty) {
      return Text(
        'لا توجد أصناف',
        style: TextStyle(color: palette.muted, fontWeight: FontWeight.w700),
      );
    }

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(12),
      ),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: MediaQuery.sizeOf(context).width < 600
                ? MediaQuery.sizeOf(context).width - 64
                : 760,
          ),
          child: DataTable(
            headingRowHeight: 40,
            dataRowMinHeight: 44,
            dataRowMaxHeight: 64,
            headingRowColor: WidgetStatePropertyAll(
              palette.accent.withValues(alpha: 0.08),
            ),
            columns: const [
              DataColumn(
                  label: Text('الصنف',
                      style: TextStyle(fontWeight: FontWeight.w900))),
              DataColumn(
                  label: Text('الباركود',
                      style: TextStyle(fontWeight: FontWeight.w900))),
              DataColumn(
                  label: Text('الكمية / الوزن',
                      style: TextStyle(fontWeight: FontWeight.w900))),
              DataColumn(
                  label: Text('سعر الوحدة',
                      style: TextStyle(fontWeight: FontWeight.w900))),
              DataColumn(
                  label: Text('الإجمالي',
                      style: TextStyle(fontWeight: FontWeight.w900))),
            ],
            rows: [
              for (final item in items) _itemDataRow(context, item),
            ],
          ),
        ),
      ),
    );
  }

  DataRow _itemDataRow(BuildContext context, Map<String, dynamic> item) {
    final palette = context.palette;
    final product = item['products'];
    final p = product is Map
        ? Map<String, dynamic>.from(product)
        : <String, dynamic>{};
    final name = '${p['name'] ?? 'منتج'}';
    final barcode = '${p['barcode'] ?? ''}'.trim();
    final grams = item['weight_in_grams'];
    final qty = item['quantity'] ?? 1;
    final qtyLabel =
        (grams is num && grams > 0) ? '${grams.round()} جم' : '× $qty';
    final unitPrice = (item['price_at_time'] as num?)?.toDouble() ?? 0;
    final lineTotal = (grams is num && grams > 0)
        ? unitPrice
        : unitPrice * ((qty as num?)?.toDouble() ?? 1);

    return DataRow(cells: [
      DataCell(SizedBox(
        width: 180,
        child: Text(
          name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
      )),
      DataCell(
        barcode.isEmpty
            ? Text('—', style: TextStyle(color: palette.muted))
            : InkWell(
                onTap: () {
                  Clipboard.setData(ClipboardData(text: barcode));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('تم نسخ الباركود'),
                      behavior: SnackBarBehavior.floating,
                      duration: Duration(seconds: 1),
                    ),
                  );
                },
                borderRadius: BorderRadius.circular(6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    BarcodeIcon(size: 14, color: palette.muted),
                    const SizedBox(width: 4),
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text(
                        barcode,
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          fontSize: 12,
                          fontFamily: 'monospace',
                          fontFeatures: const [FontFeature.tabularFigures()],
                          fontWeight: FontWeight.w800,
                          color: palette.onSurface,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(Icons.copy_rounded, size: 13, color: palette.accent),
                  ],
                ),
              ),
      ),
      DataCell(Text(qtyLabel,
          style: const TextStyle(fontWeight: FontWeight.w800))),
      DataCell(Text(AppCurrency.of(unitPrice),
          style: TextStyle(
              fontWeight: FontWeight.w800, color: palette.accent))),
      DataCell(Text(AppCurrency.of(lineTotal),
          style: const TextStyle(fontWeight: FontWeight.w900))),
    ]);
  }
}

class _TotalsBar extends StatelessWidget {
  const _TotalsBar({
    required this.itemsTotal,
    required this.deliveryFee,
    required this.grandTotal,
  });

  final double itemsTotal;
  final double deliveryFee;
  final double grandTotal;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    Widget cell(String label, String value, {bool emphasize = false}) =>
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: palette.muted,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                value,
                style: TextStyle(
                  fontSize: emphasize ? 16 : 14,
                  fontWeight: FontWeight.w900,
                  color: emphasize ? palette.accent : palette.onSurface,
                ),
              ),
            ],
          ),
        );

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: palette.accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.accent.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          cell('إجمالي الأصناف', AppCurrency.of(itemsTotal)),
          cell('رسوم التوصيل', AppCurrency.of(deliveryFee)),
          cell('الإجمالي النهائي', AppCurrency.of(grandTotal),
              emphasize: true),
        ],
      ),
    );
  }
}
