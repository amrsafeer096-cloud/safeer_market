import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../../core/theme/app_palette.dart';
import '../../data/preparer_orders_service.dart';
import '../../domain/daily_order_number.dart';
import '../../domain/entities/admin_order.dart';
import '../../domain/prep_time.dart';
import '../../domain/staff_session.dart';
import 'order_detail_panels.dart';

/// «طلباتي»: only the signed-in preparer's own orders.
class PreparerMyOrdersView extends ConsumerWidget {
  const PreparerMyOrdersView({
    super.key,
    required this.staff,
    required this.onOpen,
    this.liveOrders = const [],
    this.selectedId,
    this.customerNameOf,
  });

  final StaffSession staff;
  final ValueChanged<Map<String, dynamic>> onOpen;
  final List<Map<String, dynamic>> liveOrders;
  final String? selectedId;
  final String? Function(Map<String, dynamic> order)? customerNameOf;

  Future<void> _pickPeriod(
    BuildContext context,
    WidgetRef ref,
    MyOrdersPeriod period,
  ) async {
    final notifier = ref.read(myOrdersPeriodProvider.notifier);
    if (period == MyOrdersPeriod.custom) {
      final now = DateTime.now();
      final picked = await showDatePicker(
        context: context,
        initialDate: notifier.state.custom ?? now,
        firstDate: DateTime(2023),
        lastDate: now,
      );
      if (picked == null || !context.mounted) return;
      notifier.state = (period: period, custom: picked);
      return;
    }
    notifier.state = (period: period, custom: null);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final status = ref.watch(myOrdersStatusProvider);
    final (:period, :custom) = ref.watch(myOrdersPeriodProvider);
    final range = myOrdersRange(period, custom: custom);
    final key = (staffId: staff.id, range: range);
    final async = ref.watch(preparerOrdersProvider(key));

    // Live rows win so status changes show immediately.
    final byId = <String, Map<String, dynamic>>{
      for (final o in async.valueOrNull ?? const <Map<String, dynamic>>[])
        '${o['id']}': o,
    };
    for (final o in liveOrders) {
      final id = '${o['id']}';
      final stored = byId[id];
      final merged = {...?stored, ...o};
      if (stored != null) {
        merged['daily_order_number'] ??= stored['daily_order_number'];
        merged['cancelled_preparer_name'] ??= stored['cancelled_preparer_name'];
      }
      if (orderBelongsToPreparer(merged, staff) &&
          inMyOrdersRange(merged, range)) {
        byId[id] = merged;
      } else {
        byId.remove(id);
      }
    }
    final orders = [
      for (final o in byId.values)
        if (orderBelongsToPreparer(o, staff)) o,
    ]..sort((a, b) => '${b['created_at']}'.compareTo('${a['created_at']}'));

    final userIds = {
      for (final o in orders)
        if ('${o['customer_name'] ?? ''}'.trim().isEmpty &&
            o['user_id'] != null &&
            customerNameOf?.call(o) == null)
          '${o['user_id']}',
    }.toList()
      ..sort();
    final profiles = userIds.isEmpty
        ? const <String, OrderCustomer>{}
        : ref.watch(myOrdersCustomersProvider(userIds.join(','))).valueOrNull ??
            const <String, OrderCustomer>{};

    final counts = {for (final s in MyOrdersStatus.values) s: 0};
    counts[MyOrdersStatus.all] = orders.length;
    for (final o in orders) {
      final s = myOrderStatusOf(o);
      counts[s] = counts[s]! + 1;
    }
    final visible = status == MyOrdersStatus.all
        ? orders
        : [
            for (final o in orders)
              if (myOrderStatusOf(o) == status) o
          ];
    final running =
        counts[MyOrdersStatus.preparing]! + counts[MyOrdersStatus.delivery]!;

    return Column(
      key: const Key('my-orders-view'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          color: palette.card,
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'سجل أوردراتي — ${staff.name}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        color: palette.accent,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'تحديث',
                    visualDensity: VisualDensity.compact,
                    onPressed: () =>
                        ref.invalidate(preparerOrdersProvider(key)),
                    icon: const Icon(Icons.refresh_rounded, size: 20),
                  ),
                ],
              ),
              Container(
                key: const Key('my-orders-summary'),
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: palette.accent.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'إجمالي: ${orders.length} | '
                  'مكتمل: ${counts[MyOrdersStatus.completed]} | '
                  'جاري: $running | '
                  'ملغي: ${counts[MyOrdersStatus.cancelled]}',
                  style: const TextStyle(
                      fontWeight: FontWeight.w800, fontSize: 12.5),
                ),
              ),
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final p in MyOrdersPeriod.values)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 6),
                        child: ChoiceChip(
                          key: Key('my-orders-period-${p.name}'),
                          visualDensity: VisualDensity.compact,
                          label: Text(
                            p == MyOrdersPeriod.custom &&
                                    period == p &&
                                    custom != null
                                ? DateFormat('dd/MM/yyyy').format(custom)
                                : p.label,
                            style: const TextStyle(fontSize: 12),
                          ),
                          selected: period == p,
                          onSelected: (_) => _pickPeriod(context, ref, p),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final s in MyOrdersStatus.values)
                    ChoiceChip(
                      key: Key('my-orders-status-${s.name}'),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      label: Text(
                        '${s.label} (${counts[s]})',
                        style: const TextStyle(fontSize: 12),
                      ),
                      selected: status == s,
                      onSelected: (_) =>
                          ref.read(myOrdersStatusProvider.notifier).state = s,
                    ),
                ],
              ),
            ],
          ),
        ),
        if (async.isLoading) const LinearProgressIndicator(minHeight: 2),
        if (async.hasError)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
              'تعذّر تحميل سجل أوردراتك',
              style: TextStyle(color: Colors.red.shade700, fontSize: 12),
            ),
          ),
        Expanded(
          child: visible.isEmpty
              ? Center(
                  child: Text(
                    async.isLoading ? '' : 'لا توجد أوردرات لك في هذه الفترة',
                    style: TextStyle(
                        color: palette.muted, fontWeight: FontWeight.w700),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(10),
                  itemCount: visible.length,
                  itemBuilder: (context, i) =>
                      _card(context, visible[i], profiles),
                ),
        ),
      ],
    );
  }

  Widget _card(BuildContext context, Map<String, dynamic> order,
      Map<String, OrderCustomer> profiles) {
    final palette = context.palette;
    final id = '${order['id']}';
    final selected = id == selectedId;
    final name = customerNameOf?.call(order) ??
        profiles['${order['user_id']}']?.fullName ??
        '${order['customer_name'] ?? ''}'.trim();
    final at = DateTime.tryParse('${order['created_at'] ?? ''}')?.toLocal();
    final payment = '${order['payment_method'] ?? ''}'.trim();
    final daily = storedDailyOrderNumber(order);
    final number = daily != null
        ? '#$daily'
        : '#${id.length > 6 ? id.substring(0, 6) : id}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected ? palette.accent.withValues(alpha: 0.08) : palette.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: selected ? palette.accent : palette.border,
            width: selected ? 2 : 1,
          ),
        ),
        child: InkWell(
          key: Key('my-order-$id'),
          borderRadius: BorderRadius.circular(12),
          onTap: () => onOpen(order),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      number,
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 16,
                        color: palette.accent,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        name.isEmpty ? 'عميل' : name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                    DashboardStatusBadge(status: '${order['status'] ?? ''}'),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (at != null)
                      Text(
                        DateFormat('dd/MM hh:mm a').format(at),
                        style: TextStyle(fontSize: 12, color: palette.muted),
                      ),
                    if (payment.isNotEmpty) PaymentMethodBadge(method: payment),
                    Text(
                      '${orderItemCount(order)} صنف',
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
