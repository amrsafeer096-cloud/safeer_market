/// Shared weighted-item classification. Keep in step with `sync_direct.py`
/// and `local_hub/hub/weighted_item.py`.
library;

/// Whole words only: «ثاوزند» and «فروزن» contain «وزن» but are piece items.
final _weightedName = RegExp(
  r'(?:^|[\s\-/(),.+])(?:وزن|بالوزن|سائب|سايب)(?:$|[\s\-/(),.+])',
);

/// In-store scale items: 23 + 5-digit PLU + 00000 + check digit.
final _scaleBarcode = RegExp(r'^23\d{5}00000\d$');

final _cartonCode = RegExp(r'^ك\s*[*×xX]\s*(\d+)$');

/// Fujitsu `sys_unit` code for كيلوجرام.
const weightUnitCode = 2001;

const _weightUnits = {
  'وزن',
  'بالوزن',
  'الوزن',
  'كيلو',
  'كجم',
  'كيلوجرام',
  'كيلوغرام',
  'kg',
  'kgs',
  'kilo',
  'kilogram',
};

bool isWeightedProductName(String? name) =>
    name != null && _weightedName.hasMatch(name);

bool isWeightUnit(String? unit, {int? unitCode}) =>
    unitCode == weightUnitCode ||
    (unit != null && _weightUnits.contains(unit.trim().toLowerCase()));

bool isScaleBarcode(String? barcode) =>
    barcode != null && _scaleBarcode.hasMatch(barcode.trim());

/// Whether a product is sold by weight.
///
/// [flagged] is the synced `is_weight_based`. When it is known, the name is
/// not consulted, so a non-weighted database row stays a piece item.
bool isWeightedItem({
  required String? name,
  String? barcode,
  String? unit,
  int? unitCode,
  int pieces = 1,
  bool? flagged,
}) {
  if (pieces > 1) return false;
  final carton = _cartonCode.firstMatch(unit?.trim() ?? '');
  if (carton != null && (int.tryParse(carton.group(1)!) ?? 0) > 1) {
    return false;
  }
  if (flagged == true ||
      isWeightUnit(unit, unitCode: unitCode) ||
      isScaleBarcode(barcode)) {
    return true;
  }
  if (flagged == false) return false;
  return isWeightedProductName(name);
}

/// Reads `is_weight_based`; null when the row does not carry it.
bool? parseWeightFlag(Object? value) => switch (value) {
      final bool flag => flag,
      final num flag => flag != 0,
      final String flag => switch (flag.trim().toLowerCase()) {
          'true' || '1' || 't' => true,
          'false' || '0' || 'f' => false,
          _ => null,
        },
      _ => null,
    };
