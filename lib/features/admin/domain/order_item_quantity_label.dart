/// Shared packing / weight quantity badge text for prep receipt + order status.
String orderItemQuantityLabel({
  required int quantity,
  required bool isWeightBased,
  int? weightInGrams,
  String? unit,
  int pieces = 1,
}) {
  final grams = weightInGrams ?? 0;
  final u = (unit ?? '').trim();
  final packFromUnit = _piecesPerCarton(u);
  final pack = pieces > 1 ? pieces : (packFromUnit ?? 0);
  // Packs are never sold by weight — even if the flag/name says وزن.
  final weighted = (isWeightBased || grams > 0) && pack <= 1 && grams > 0;

  if (weighted) {
    if (grams % 1000 == 0) {
      final kg = grams ~/ 1000;
      return kg == 1 ? '1 كجم وزن' : '$kg كجم وزن';
    }
    if (grams > 1000) {
      final kilos = grams / 1000.0;
      var text = kilos.toStringAsFixed(3);
      text = text.replaceFirst(RegExp(r'0+$'), '');
      text = text.replaceFirst(RegExp(r'\.$'), '');
      return '$text كجم وزن';
    }
    return '$grams جم وزن';
  }

  if (pack > 1) {
    if (packFromUnit != null) return '$quantity كرتونة ($pack)';
    if (u.isNotEmpty) {
      // Already descriptive («علبة 12 قطعة») or Arabic pack word.
      if (RegExp(r'\d').hasMatch(u) ||
          u.contains('علبة') ||
          u.contains('علبه') ||
          u.contains('كرتون') ||
          u.contains('باكو') ||
          u.contains('باكت')) {
        return '$quantity $u';
      }
      return '$quantity $u ($pack)';
    }
    return '$quantity علبة $pack قطعة';
  }

  if (u.isEmpty || _looksLikeWeightUnit(u)) return '$quantity قطعة';
  return '$quantity $u';
}

final _cartonCode = RegExp(r'^ك\s*[*×xX]\s*(\d+)$');

int? _piecesPerCarton(String unit) {
  final match = _cartonCode.firstMatch(unit.trim());
  final count = match == null ? null : int.tryParse(match.group(1)!);
  return count == null || count <= 0 ? null : count;
}

bool _looksLikeWeightUnit(String unit) {
  final u = unit.toLowerCase();
  return u.contains('كجم') ||
      u.contains('كيلو') ||
      u.contains('جرام') ||
      u.contains('وزن') ||
      u.contains('kg') ||
      u.contains('gram');
}
