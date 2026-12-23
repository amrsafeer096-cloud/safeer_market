import '../../../core/utils/keyboard_layout_converter.dart';

/// Funnel modes for staff product search («تلقي الطلبات» / «تعديل الطلب»).
enum ProductSearchFilterMode {
  /// Only products with positive stock (default, current behavior).
  inStock,

  /// Every product, including zero / negative stock.
  allItems,

  /// Only products with zero or negative stock.
  outOfStock,

  /// Only products with an active `discount_price` offer.
  /// Kept for «تعديل الطلب» dropdown; تلقي الطلبات uses [offersOnly] instead.
  offers;

  String get label => switch (this) {
        inStock => 'المخزون الفعلي',
        allItems => 'كل الأصناف',
        outOfStock => 'الغير متوفر',
        offers => 'العروض',
      };

  bool get isDefault => this == inStock;

  /// Stock scope chips (excludes the legacy combined «العروض» mode).
  bool get isStockScope =>
      this == inStock || this == allItems || this == outOfStock;
}

/// Normalize Arabic (and Latin) text for substring search: alef variants,
/// teh marbuta, alef maqsura, tatweel stripped; Latin lowercased.
String normalizeArabicSearch(String input) {
  final lower = input.trim().toLowerCase();
  if (lower.isEmpty) return lower;
  final out = StringBuffer();
  for (final unit in lower.runes) {
    final ch = String.fromCharCode(unit);
    if (ch == '\u0640') continue; // tatweel ـ
    out.write(switch (ch) {
      'أ' || 'إ' || 'آ' || 'ٱ' => 'ا',
      'ة' => 'ه',
      'ى' => 'ي',
      'ؤ' => 'و',
      'ئ' => 'ي',
      _ => ch,
    });
  }
  return out.toString();
}

/// True when [haystack] contains [needle] after [normalizeArabicSearch], or
/// the same keystrokes typed on the other keyboard layout (`pg,hkd` finds
/// «حلواني»).
bool arabicSearchContains(String haystack, String needle) {
  final needles = _normalizedNeedles(needle);
  if (needles.isEmpty) return true;
  final h = normalizeArabicSearch(haystack);
  for (final n in needles) {
    if (h.contains(n)) return true;
  }
  return false;
}

String? _lastNeedle;
List<String> _lastNeedles = const [];

/// Normalized [needle] plus its keyboard-layout alternate; empty when blank.
/// Memoized because list filters call this once per row with the same needle.
List<String> _normalizedNeedles(String needle) {
  if (identical(needle, _lastNeedle) || needle == _lastNeedle) {
    return _lastNeedles;
  }
  final n = normalizeArabicSearch(needle);
  final List<String> out;
  if (n.isEmpty) {
    out = const [];
  } else {
    final alt = keyboardLayoutAlternate(needle);
    final altN = alt == null ? '' : normalizeArabicSearch(alt);
    out = altN.isEmpty || altN == n ? [n] : [n, altN];
  }
  _lastNeedle = needle;
  _lastNeedles = out;
  return out;
}
