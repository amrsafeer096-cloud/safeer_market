import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/presentation/widgets/shelf_label_layout.dart';

void main() {
  test('preset grids stay inside the A4 printable area', () {
    for (final preset in [
      ShelfSizePreset.eight,
      ShelfSizePreset.ten,
      ShelfSizePreset.twelve,
      ShelfSizePreset.fifteen,
    ]) {
      final grid = shelfSheetGrid(preset: preset);
      expect(grid.cols, preset.cols);
      expect(grid.rows, preset.rows);
      final right = grid.originXmm +
          grid.cols * grid.tagWmm +
          (grid.cols - 1) * grid.gapMm;
      final bottom = grid.originYmm +
          grid.rows * grid.tagHmm +
          (grid.rows - 1) * grid.gapMm;
      expect(grid.originXmm, greaterThanOrEqualTo(shelfMarginMm - 0.05));
      expect(right, lessThanOrEqualTo(shelfA4WidthMm - shelfMarginMm + 0.05));
      expect(bottom, lessThanOrEqualTo(shelfA4HeightMm - shelfMarginMm + 0.05));
    }
    final eight = shelfSheetGrid(preset: ShelfSizePreset.eight);
    expect(eight.tagWmm / 10, closeTo(9.5, 0.4));
    expect(eight.tagHmm / 10, closeTo(6.8, 0.4));
  });

  test('custom 5 × 4 cm fits 18 complete tags on A4', () {
    final grid = shelfSheetGrid(
      preset: ShelfSizePreset.custom,
      customWidthCm: 5,
      customHeightCm: 4,
      header: true,
    );
    expect(grid.cols, 3);
    expect(grid.rows, 6);
    expect(grid.perSheet, 18);
    expect(grid.tagWmm, closeTo(50, 0.05));
    expect(grid.tagHmm, closeTo(40, 0.05));
    final bottom = grid.originYmm +
        grid.rows * grid.tagHmm +
        (grid.rows - 1) * grid.gapMm;
    expect(bottom, lessThanOrEqualTo(shelfA4HeightMm - shelfMarginMm + 0.05));
    expect(grid.originYmm, greaterThanOrEqualTo(shelfMarginMm + shelfHeaderMm - 0.05));
  });

  test('custom 8 × 5 cm computes a fitting grid', () {
    final grid = shelfSheetGrid(
      preset: ShelfSizePreset.custom,
      customWidthCm: 8,
      customHeightCm: 5,
    );
    expect(grid.cols, greaterThanOrEqualTo(2));
    expect(grid.rows, greaterThanOrEqualTo(4));
    expect(grid.tagWmm, lessThanOrEqualTo(80.1));
    expect(grid.tagHmm, lessThanOrEqualTo(50.1));
  });

  test('department sheets start on a new page', () {
    final sheets = shelfPaginate(
      ['a', 'a', 'b'],
      8,
      newSheetPerDept: true,
      deptOf: (v) => v,
    );
    expect(sheets, hasLength(2));
    expect(sheets.first.whereType<String>(), ['a', 'a']);
    expect(sheets.last.whereType<String>(), ['b']);
  });
}
