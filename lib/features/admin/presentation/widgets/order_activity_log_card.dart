import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../../core/theme/app_palette.dart';
import '../../data/order_activity_log_service.dart';

/// «سجل حركات الطلب». Renders nothing when the order has no entries.
class OrderActivityLogCard extends ConsumerWidget {
  const OrderActivityLogCard({
    super.key,
    required this.orderId,
    this.stamp = '',
  });

  final String orderId;

  /// Changes whenever the order's items change, to refetch.
  final String stamp;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final logs = ref
            .watch(orderActivityProvider((orderId: orderId, stamp: stamp)))
            .valueOrNull ??
        const <OrderActivityLog>[];
    if (logs.isEmpty) return const SizedBox.shrink();
    final palette = context.palette;
    return Container(
      key: const Key('order-activity-log'),
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.history_rounded, size: 18, color: palette.accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'سجل حركات الطلب',
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    color: palette.accent,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final log in logs) _ActivityRow(log: log),
        ],
      ),
    );
  }
}

class _ActivityRow extends StatelessWidget {
  const _ActivityRow({required this.log});

  final OrderActivityLog log;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final (String label, Color color, IconData icon) = switch (log.actionType) {
      OrderActivityType.itemAdded => (
          'إضافة',
          const Color(0xFF15803D),
          Icons.add_circle_rounded
        ),
      OrderActivityType.itemCancelled => (
          'إلغاء',
          const Color(0xFFDC2626),
          Icons.remove_circle_rounded
        ),
      OrderActivityType.itemSubstituted => (
          'تبديل',
          const Color(0xFFEA580C),
          Icons.swap_horiz_rounded
        ),
      OrderActivityType.substituteProposed => (
          'اقتراح بديل',
          const Color(0xFFD97706),
          Icons.outbox_rounded
        ),
      OrderActivityType.substituteRejected => (
          'رفض بديل',
          const Color(0xFF1E3A8A),
          Icons.block_rounded
        ),
      OrderActivityType.qtyUpdated => (
          'تعديل كمية',
          const Color(0xFF0369A1),
          Icons.tune_rounded
        ),
      _ => ('حركة', const Color(0xFF64748B), Icons.circle_outlined),
    };
    final when = log.createdAt == null
        ? ''
        : DateFormat('dd/MM hh:mm a').format(log.createdAt!);
    final role = log.actorRole.isEmpty ? '' : ' (${log.actorRole})';
    return Padding(
      key: Key('order-activity-${log.id}'),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: color.withValues(alpha: 0.4)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 13, color: color),
                const SizedBox(width: 3),
                Text(
                  label,
                  style: TextStyle(
                    color: color,
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (log.itemName.isNotEmpty)
                  Text(
                    log.itemName,
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
                    ),
                  ),
                if (log.details.isNotEmpty)
                  Text(log.details, style: const TextStyle(fontSize: 12.5)),
                Text(
                  [
                    'بواسطة ${log.actorName}$role',
                    if (when.isNotEmpty) when,
                  ].join(' • '),
                  style: TextStyle(fontSize: 11.5, color: palette.muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
