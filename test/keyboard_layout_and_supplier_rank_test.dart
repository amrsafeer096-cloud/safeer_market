import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/core/utils/keyboard_layout_converter.dart';
import 'package:safeer_market/features/admin/data/promo_program_service.dart';
import 'package:safeer_market/features/admin/domain/product_search_filter.dart';
import 'package:safeer_market/features/admin/presentation/widgets/magazine_program_sources.dart';

void main() {
  group('keyboard layout', () {
    test('English keys typed for Arabic words', () {
      expect(keyboardLayoutAlternate('pg,hkd'), 'حلواني');
      expect(keyboardLayoutAlternate(';,;d'), 'كوكي');
      expect(keyboardLayoutAlternate('bfk'), 'لابن');
      expect(keyboardLayoutAlternate('Hp'), 'أح');
    });

    test('Arabic keys typed for English words', () {
      expect(keyboardLayoutAlternate('ؤخؤش'), 'coca');
      expect(keyboardLayoutAlternate('حثحسه'), 'pepsi');
    });

    test('numbers, barcodes, mixed text and one letter are left alone', () {
      expect(keyboardLayoutAlternate('6223001234567'), isNull);
      expect(keyboardLayoutAlternate('٦٢٢٣'), isNull);
      expect(keyboardLayoutAlternate('pepsi حلو'), isNull);
      expect(keyboardLayoutAlternate('a'), isNull);
    });

    test('search matches the original or the converted query', () {
      expect(arabicSearchContains('بسكويت حلواني 100 جم', 'pg,hkd'), isTrue);
      expect(arabicSearchContains('Coca Cola 1L', 'coca'), isTrue);
      expect(arabicSearchContains('Coca Cola 1L', 'ؤخؤش'), isTrue);
      expect(arabicSearchContains('جبنة', 'pg,hkd'), isFalse);
    });
  });

  group('supplier ranking', () {
    final all = [
      for (final no in [524, 7, 521, 52, 1520, 520, 3, 522])
        PromoSupplierOption(supplierNo: no, name: 'مورد $no'),
      const PromoSupplierOption(supplierNo: 900, name: 'شركة 52 للتوريدات'),
    ];

    test('exact number first, then prefixes ascending, then contains', () {
      final ranked = rankSupplierOptions(all, '52');
      expect(
        [for (final s in ranked) s.supplierNo],
        [52, 520, 521, 522, 524, 1520, 900],
      );
    });

    test('Arabic digits and leading zeros', () {
      expect(rankSupplierOptions(all, '٥٢').first.supplierNo, 52);
      expect(rankSupplierOptions(all, '052').first.supplierNo, 52);
      expect(isExactSupplierNumber(all[3], '٥٢'), isTrue);
    });

    test('text search uses either keyboard layout', () {
      const options = [
        PromoSupplierOption(supplierNo: 2, name: 'حلواني اخوان'),
        PromoSupplierOption(supplierNo: 1, name: 'شركة جهينة'),
      ];
      expect(
        [for (final s in rankSupplierOptions(options, 'pg,hkd')) s.supplierNo],
        [2],
      );
    });
  });

  group('magazine programs', () {
    PromoProgramLine line(String barcode, int page) => PromoProgramLine(
          barcode: barcode,
          name: barcode,
          retailPrice: 10,
          offerPrice: 8,
          pageNumber: page,
        );

    test('pages follow program order and keep names and origins', () {
      final bundle = combineMagazinePrograms([
        MagazineProgramSource(
          id: 'a',
          description: 'عروض الجبن',
          fujitsuPromId: 1715,
          pageCount: 2,
          lines: [line('1', 2), line('2', 1)],
          pageNames: const {1: 'جبن'},
        ),
        MagazineProgramSource(
          id: 'b',
          description: 'حلواني',
          fujitsuPromId: 1718,
          lines: [line('3', 1), line('1', 1)],
          pageNotes: const {1: 'خلفية حمراء'},
        ),
      ]);
      expect([for (final p in bundle.products) p.id], ['2', '1', '3']);
      expect(bundle.pageOf, {'2': 1, '1': 2, '3': 3});
      expect(bundle.pageNames, {1: 'جبن'});
      expect(bundle.pageNotes, {3: 'خلفية حمراء'});
      expect(bundle.pageOrigins[3], 'برنامج #1718 • ص 1');
      expect(bundle.skippedDuplicates, 1);
    });

    test('one program keeps its own page numbers and no origin badges', () {
      final bundle = combineMagazinePrograms([
        MagazineProgramSource(
          id: 'a',
          description: 'x',
          lines: [line('1', 3)],
        ),
      ]);
      expect(bundle.pageOf, {'1': 3});
      expect(bundle.pageOrigins, isEmpty);
    });

    test('a 14-item page stays one page in item order', () {
      final bundle = combineMagazinePrograms([
        MagazineProgramSource(
          id: 'a',
          description: 'x',
          pageCount: 2,
          lines: [
            for (var i = 0; i < 14; i++) line('p1-$i', 1),
            line('p2-0', 2),
          ],
        ),
      ]);
      expect(
        [for (final p in bundle.products) p.id].take(14),
        [for (var i = 0; i < 14; i++) 'p1-$i'],
      );
      expect(bundle.pageOf.values.where((p) => p == 1).length, 14);
      expect(bundle.pageOf['p2-0'], 2);
    });

    Map<String, dynamic> row(List<Map<String, dynamic>> items) => {
          'id': 'x',
          'description': 'd',
          'status': 'draft',
          'draft_payload': {'items': items},
        };
    Map<String, dynamic> item(String barcode, [int? page]) => {
          'barcode': barcode,
          'name': barcode,
          'retail_price': 10,
          'offer_price': 8,
          if (page != null) 'page_number': page,
        };

    test('saved page numbers are kept as-is', () {
      final snap = PromoProgramSnapshot.fromRow(row([
        for (var i = 0; i < 20; i++) item('$i', i < 15 ? 1 : 2),
      ]));
      expect(snap.lines.where((l) => l.pageNumber == 1).length, 15);
      expect(snap.pageCount, 2);
    });

    test('legacy programs without pages keep add order on full pages', () {
      final snap = PromoProgramSnapshot.fromRow(row([
        for (var i = 0; i < 26; i++) item('$i'),
      ]));
      expect([for (final l in snap.lines) l.barcode],
          [for (var i = 0; i < 26; i++) '$i']);
      expect([for (final l in snap.lines) l.pageNumber],
          [for (var i = 0; i < 26; i++) i ~/ 12 + 1]);
      expect(snap.pageCount, 3);
    });
  });
}
