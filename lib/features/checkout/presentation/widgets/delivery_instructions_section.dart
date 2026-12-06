import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../orders/domain/delivery_instructions.dart';
import '../providers/checkout_providers.dart';

/// Navy used for text, icons, borders, and the selected card background.
const _navy = Color(0xFF1B3664);
const _onNavy = Color(0xFFFFFFFF);

const _cardHeight = 96.0;
const _iconSize = 24.0;

/// Talabat-style multi-select delivery instructions for checkout.
///
/// Each card references its `Icons.*` constant literally (no `IconData`
/// built at runtime) so the web/APK icon tree-shaker keeps every glyph.
class DeliveryInstructionsSection extends ConsumerWidget {
  const DeliveryInstructionsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(checkoutDeliveryInstructionsProvider);
    final save = ref.watch(saveDeliveryInstructionsForAddressProvider);
    final notifier = ref.read(checkoutDeliveryInstructionsProvider.notifier);

    Widget card(String label, Icon Function(Color color) icon) {
      return Expanded(
        child: _InstructionCard(
          label: label,
          iconBuilder: icon,
          selected: selected.contains(label),
          onTap: () => notifier.toggle(label),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: _cardHeight,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              card(
                DeliveryInstructions.callOnArrival,
                (color) => Icon(
                  Icons.phone_in_talk_outlined,
                  size: _iconSize,
                  color: color,
                ),
              ),
              const SizedBox(width: 6),
              card(
                DeliveryInstructions.doNotRing,
                (color) => Icon(
                  Icons.notifications_off_outlined,
                  size: _iconSize,
                  color: color,
                ),
              ),
              const SizedBox(width: 6),
              card(
                DeliveryInstructions.leaveAtReception,
                (color) => Icon(
                  Icons.room_service_outlined,
                  size: _iconSize,
                  color: color,
                ),
              ),
              const SizedBox(width: 6),
              card(
                DeliveryInstructions.ringTheBell,
                (color) => Icon(
                  Icons.notifications_active_outlined,
                  size: _iconSize,
                  color: color,
                ),
              ),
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
                activeColor: _navy,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                side: const BorderSide(color: _navy, width: 1.6),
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
    required this.iconBuilder,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final Icon Function(Color color) iconBuilder;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final foreground = selected ? _onNavy : _navy;
    return Material(
      color: selected ? _navy : _onNavy,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: _navy, width: selected ? 1.5 : 1),
          ),
          child: Stack(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    SizedBox(
                      height: _iconSize,
                      width: _iconSize,
                      child: Center(child: iconBuilder(foreground)),
                    ),
                    const SizedBox(height: 8),
                    // Fixed two-line slot keeps all four cards aligned.
                    SizedBox(
                      height: 26,
                      child: Center(
                        child: Text(
                          label,
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: foreground,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            height: 1.2,
                          ),
                        ),
                      ),
                    ),
                  ],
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
        color: _onNavy,
        shape: BoxShape.circle,
      ),
      child: const Icon(Icons.check_rounded, size: 12, color: _navy),
    );
  }
}
