import 'package:flutter/material.dart';

import '../../domain/entities/admin_order.dart';
import '../../domain/order_item_categories.dart';

/// «المنتجات المطلوبة للتجهيز» split into department sections.
class OrderItemCategoryList extends StatelessWidget {
  const OrderItemCategoryList({
    super.key,
    required this.items,
    required this.checkedIds,
    required this.itemBuilder,
  });

  final List<AdminOrderItem> items;
  final Set<String> checkedIds;
  final Widget Function(AdminOrderItem item) itemBuilder;

  @override
  Widget build(BuildContext context) {
    final groups = groupOrderItemsByCategory(items);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final group in groups) ...[
          _DepartmentHeader(
            key: ValueKey('dept-${group.category}'),
            group: group,
            checkedIds: checkedIds,
          ),
          for (final item in group.items) itemBuilder(item),
        ],
      ],
    );
  }
}

class _DepartmentHeader extends StatelessWidget {
  const _DepartmentHeader({
    super.key,
    required this.group,
    required this.checkedIds,
  });

  final OrderItemCategoryGroup group;
  final Set<String> checkedIds;

  @override
  Widget build(BuildContext context) {
    final checked = group.checkedCount(checkedIds);
    final total = group.totalCount;
    final done = group.isComplete(checkedIds);
    return Container(
      margin: const EdgeInsets.only(top: 6, bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: done ? const Color(0xFFDCFCE7) : const Color(0xFFEEF3FA),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: done ? const Color(0xFF16A34A) : const Color(0xFFCBD5E1),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.category_rounded,
            size: 18,
            color: done ? const Color(0xFF15803D) : const Color(0xFF0F2A4A),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              group.category,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 14,
                color: done ? const Color(0xFF14532D) : const Color(0xFF0F2A4A),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Container(
            key: ValueKey('dept-progress-${group.category}'),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: done ? const Color(0xFF16A34A) : const Color(0xFFFFF7ED),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: done ? const Color(0xFF15803D) : const Color(0xFFF59E0B),
              ),
            ),
            child: Text(
              done ? '✓ $checked / $total' : '$checked / $total',
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 12,
                color: done ? Colors.white : const Color(0xFF9A3412),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
