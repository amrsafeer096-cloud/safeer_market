import 'package:flutter/material.dart';

import '../../../../core/theme/app_colors.dart';
import '../../domain/delivery_instructions.dart';

IconData deliveryInstructionIcon(String label) => switch (label) {
      DeliveryInstructions.callOnArrival => Icons.phone_in_talk_outlined,
      DeliveryInstructions.doNotRing => Icons.notifications_off_outlined,
      DeliveryInstructions.leaveAtReception => Icons.desk_outlined,
      DeliveryInstructions.ringTheBell => Icons.notifications_active_outlined,
      _ => Icons.info_outline_rounded,
    };

/// Navy chips for the instructions saved on an order.
class DeliveryInstructionChips extends StatelessWidget {
  const DeliveryInstructionChips({
    super.key,
    required this.instructions,
    this.compact = false,
  });

  final List<String> instructions;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final items = DeliveryInstructions.normalize(instructions);
    if (items.isEmpty) return const SizedBox.shrink();

    return Padding(
      key: const Key('order-delivery-instructions'),
      padding: EdgeInsets.only(top: compact ? 6 : 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'تعليمات التوصيل',
            style: TextStyle(
              fontSize: compact ? 11 : 12,
              fontWeight: FontWeight.w800,
              color: AppColors.primary,
            ),
          ),
          SizedBox(height: compact ? 4 : 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final label in items)
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 8 : 10,
                    vertical: compact ? 4 : 5,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: AppColors.primary.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        deliveryInstructionIcon(label),
                        size: compact ? 14 : 16,
                        color: AppColors.primary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: compact ? 11.5 : 13,
                          fontWeight: FontWeight.w800,
                          color: AppColors.primaryDark,
                          height: 1.2,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
