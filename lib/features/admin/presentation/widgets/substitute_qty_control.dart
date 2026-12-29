import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/app_palette.dart';
import '../../domain/entities/admin_order.dart';
import '../../domain/substitute_quantity.dart';

int requestedItemQty(AdminOrderItem item) => item.isWeighted
    ? item.weightInGrams!
    : (item.quantity < 1 ? 1 : item.quantity);

/// − n + stepper for pieces, or weight presets for weighted items.
class SubstituteQtyControl extends StatelessWidget {
  const SubstituteQtyControl({
    super.key,
    required this.keyPrefix,
    required this.value,
    required this.weighted,
    required this.onChanged,
    this.min = 1,
    this.max = 999,
  });

  final String keyPrefix;
  final int value;
  final bool weighted;
  final ValueChanged<int> onChanged;
  final int min;
  final int max;

  int get _step => weighted ? 25 : 1;

  void _set(int next) => onChanged(next.clamp(min, max));

  Future<void> _type(BuildContext context) async {
    final controller = TextEditingController(text: '$value');
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(weighted ? 'الوزن بالجرام' : 'الكمية'),
        content: TextField(
          key: Key('$keyPrefix-input'),
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          onSubmitted: (v) => Navigator.pop(ctx, int.tryParse(v)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, int.tryParse(controller.text)),
            child: const Text('تم'),
          ),
        ],
      ),
    );
    if (picked != null) _set(picked);
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    Widget button(String suffix, IconData icon, int? next) => IconButton(
          key: Key('$keyPrefix-$suffix'),
          visualDensity: VisualDensity.compact,
          constraints: const BoxConstraints.tightFor(width: 32, height: 32),
          padding: EdgeInsets.zero,
          onPressed: next == null ? null : () => _set(next),
          icon: Icon(icon, size: 18),
        );
    final stepper = Container(
      decoration: BoxDecoration(
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        textDirection: TextDirection.ltr,
        children: [
          button('minus', Icons.remove_rounded,
              value > min ? value - _step : null),
          InkWell(
            key: Key('$keyPrefix-value'),
            onTap: () => _type(context),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Text(
                itemQtyNumber(value, weighted: weighted),
                style: const TextStyle(fontWeight: FontWeight.w900),
              ),
            ),
          ),
          button('plus', Icons.add_rounded, value < max ? value + _step : null),
        ],
      ),
    );
    if (!weighted) return stepper;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        stepper,
        for (final grams in substituteWeightPresets)
          if (grams >= min && grams <= max)
            ChoiceChip(
              key: Key('$keyPrefix-w$grams'),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              label: Text(
                formatItemQty(grams, weighted: true),
                style: const TextStyle(fontSize: 11.5),
              ),
              selected: value == grams,
              onSelected: (_) => _set(grams),
            ),
      ],
    );
  }
}
