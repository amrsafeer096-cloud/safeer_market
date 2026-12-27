/// A4 shelf-tag imposition. Sizes are millimetres on a 210 × 297 mm sheet.
library;

enum ShelfSizePreset {
  eight('متوسط شيك — 8 في الورقة (A4)', 2, 4),
  ten('صغير / شريط رف — 10 في الورقة (A4)', 2, 5),
  twelve('مضغوط — 12 في الورقة (A4)', 3, 4),
  fifteen('مضغوط جداً — 15 في الورقة (A4)', 3, 5),
  custom('مقاس مخصص (سم)', 0, 0);

  const ShelfSizePreset(this.label, this.cols, this.rows);
  final String label;
  final int cols;
  final int rows;
}

class ShelfSheetGrid {
  const ShelfSheetGrid({
    required this.cols,
    required this.rows,
    required this.tagWmm,
    required this.tagHmm,
    required this.originXmm,
    required this.originYmm,
    required this.gapMm,
  });

  final int cols;
  final int rows;
  final double tagWmm;
  final double tagHmm;
  final double originXmm;
  final double originYmm;
  final double gapMm;

  int get perSheet => cols * rows;
}

const shelfA4WidthMm = 210.0;
const shelfA4HeightMm = 297.0;
const shelfMarginMm = 6.0;
const shelfGapMm = 2.5;

/// Fits [preset] on A4. Custom sizes are clamped to the printable area and
/// the column / row counts are computed from the requested centimetres.
ShelfSheetGrid shelfSheetGrid({
  required ShelfSizePreset preset,
  double customWidthCm = 8,
  double customHeightCm = 5,
  bool header = false,
}) {
  final top = header ? 11.0 : shelfMarginMm;
  final printableW = shelfA4WidthMm - shelfMarginMm * 2;
  final printableH = shelfA4HeightMm - top - shelfMarginMm;

  int cols;
  int rows;
  double tagW;
  double tagH;
  if (preset == ShelfSizePreset.custom) {
    tagW = (customWidthCm * 10).clamp(30.0, printableW);
    tagH = (customHeightCm * 10).clamp(28.0, printableH);
    cols = ((printableW + shelfGapMm) / (tagW + shelfGapMm)).floor().clamp(1, 6);
    rows = ((printableH + shelfGapMm) / (tagH + shelfGapMm)).floor().clamp(1, 10);
    // Shrink the tag if the requested size cannot sit in the computed grid.
    final fitW = (printableW - (cols - 1) * shelfGapMm) / cols;
    final fitH = (printableH - (rows - 1) * shelfGapMm) / rows;
    if (tagW > fitW) tagW = fitW;
    if (tagH > fitH) tagH = fitH;
  } else {
    cols = preset.cols;
    rows = preset.rows;
    tagW = (printableW - (cols - 1) * shelfGapMm) / cols;
    tagH = (printableH - (rows - 1) * shelfGapMm) / rows;
  }

  final gridW = cols * tagW + (cols - 1) * shelfGapMm;
  final gridH = rows * tagH + (rows - 1) * shelfGapMm;
  return ShelfSheetGrid(
    cols: cols,
    rows: rows,
    tagWmm: tagW,
    tagHmm: tagH,
    originXmm: (shelfA4WidthMm - gridW) / 2,
    originYmm: top + (printableH - gridH) / 2,
    gapMm: shelfGapMm,
  );
}

/// Splits [tags] into sheets. When [newSheetPerDept] is set, a department
/// change starts a fresh sheet so each department prints on its own pages.
List<List<T?>> shelfPaginate<T>(
  List<T> tags,
  int perSheet, {
  required bool newSheetPerDept,
  required String Function(T tag) deptOf,
}) {
  if (perSheet < 1) return const [];
  final sheets = <List<T?>>[];
  var current = <T?>[];
  String? dept;
  void flush() {
    if (current.isEmpty) return;
    while (current.length < perSheet) {
      current.add(null);
    }
    sheets.add(current);
    current = <T?>[];
  }

  for (final tag in tags) {
    final nextDept = deptOf(tag);
    if (newSheetPerDept && dept != null && nextDept != dept && current.isNotEmpty) {
      flush();
    }
    dept = nextDept;
    current.add(tag);
    if (current.length == perSheet) flush();
  }
  flush();
  return sheets;
}
