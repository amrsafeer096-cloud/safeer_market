import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../orders/domain/delivery_instructions.dart';
import '../../../orders/presentation/widgets/delivery_instruction_chips.dart';
import '../providers/checkout_providers.dart';

/// Talabat-style multi-select delivery instructions for checkout.
class DeliveryInstructionsSection extends ConsumerWidget {
  const DeliveryInstructionsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(checkoutDeliveryInstructionsProvider);
    final save = ref.watch(saveDeliveryInstructionsForAddressProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 88,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < DeliveryInstructions.labels.length; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                Expanded(
                  child: _InstructionCard(
                    label: DeliveryInstructions.labels[i],
                    icon: deliveryInstructionIcon(DeliveryInstructions.labels[i]),
                    selected: selected.contains(DeliveryInstructions.labels[i]),
                    onTap: () => ref
                        .read(checkoutDeliveryInstructionsProvider.notifier)
                        .toggle(DeliveryInstructions.labels[i]),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 4),
        InkWell(
          onTap: () {
            ref.read(saveDeliveryInstructionsForAddressProvider.notifier).state =
                !save;
          },
          borderRadius: BorderRadius.circular(8),
          child: Row(
            children: [
              Checkbox(
                value: save,
                activeColor: AppColors.primary,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                side: const BorderSide(color: AppColors.primary, width: 1.6),
                onChanged: (value) {
                  ref
                      .read(saveDeliveryInstructionsForAddressProvider.notifier)
                      .state = value ?? false;
                },
              ),
              const Expanded(
                child: Text(
                  'استخدم تعليماتي لهذا العنوان في المرة القادمة',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    height: 1.3,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _InstructionCard extends StatelessWidget {
  const _InstructionCard({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final foreground = selected ? AppColors.onPrimary : AppColors.primary;
    return SizedBox.expand(
      child: Material(
        color: selected ? AppColors.primary : AppColors.card,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Ink(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: AppColors.primary,
                width: selected ? 1.5 : 1,
              ),
            ),
            child: Stack(
              children: [
                Center(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(icon, size: 20, color: foreground),
                        const SizedBox(height: 4),
                        Text(
                          label,
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: foreground,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            height: 1.15,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (selected)
                  const PositionedDirectional(
                    top: 4,
                    start: 4,
                    child: _CheckBadge(),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CheckBadge extends StatelessWidget {
  const _CheckBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 16,
      height: 16,
      decoration: const BoxDecoration(
        color: AppColors.onPrimary,
        shape: BoxShape.circle,
      ),
      child: const Icon(
        Icons.check_rounded,
        size: 12,
        color: AppColors.primary,
      ),
    );
  }
}
