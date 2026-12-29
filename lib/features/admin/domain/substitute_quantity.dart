/// Quantity helpers for substitutes and the activity log.
///
/// Values are in the item's own unit: pieces, or grams when weighted.
library;

const substituteWeightPresets = <int>[125, 250, 500, 1000];

String formatItemQty(num value, {required bool weighted}) {
  final n = value.round();
  if (!weighted) return '$n قطعة';
  if (n >= 1000) {
    final kg = n / 1000;
    final text = kg == kg.roundToDouble()
        ? kg.toStringAsFixed(0)
        : kg.toStringAsFixed(3).replaceFirst(RegExp(r'0+$'), '');
    return '$text كجم';
  }
  return '$n جم';
}

String itemQtyNumber(num value, {required bool weighted}) =>
    weighted ? formatItemQty(value, weighted: true) : '${value.round()}';

bool isValidAvailableQty(num available, num requested) =>
    available >= 0 && available < requested;

/// Default substitute quantity for [missing] of the original item.
int defaultSubstituteQty({
  required num missing,
  required bool originalWeighted,
  required bool substituteWeighted,
}) {
  if (originalWeighted == substituteWeighted) {
    final n = missing.round();
    return n > 0 ? n : (substituteWeighted ? 250 : 1);
  }
  return substituteWeighted ? 250 : 1;
}

double substituteLineTotal(double unitPrice, num qty,
    {required bool weighted}) {
  final total = weighted ? unitPrice * qty / 1000 : unitPrice * qty;
  return (total * 100).roundToDouble() / 100;
}
