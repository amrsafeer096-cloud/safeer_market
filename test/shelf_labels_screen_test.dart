import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/data/promo_program_service.dart';
import 'package:safeer_market/features/admin/presentation/screens/shelf_labels_screen.dart';
import 'package:safeer_market/features/admin/presentation/widgets/magazine_program_sources.dart';

MagazineProgramSource _program(String id, int no, String name) {
  return MagazineProgramSource(
    id: id,
    description: name,
    fujitsuPromId: no,
    pageCount: 1,
    pageNames: const {1: 'ألبان'},
    endAt: DateTime(2027, 1, 5),
    lines: [
      PromoProgramLine(
        barcode: '$id-1',
        name: 'جبنة $name',
        retailPrice: 40,
        offerPrice: 30,
        pageNumber: 1,
        unit: 'وزن',
      ),
      PromoProgramLine(
        barcode: '$id-2',
        name: 'لبن $name',
        retailPrice: 20,
        offerPrice: 15,
        pageNumber: 1,
      ),
    ],
  );
}

void main() {
  testWidgets('shelf labels load two programs and reflow presets', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final programs = {
      'a': _program('a', 11, 'الأول'),
      'b': _program('b', 12, 'الثاني'),
    };

    await tester.pumpWidget(MaterialApp(
      home: ShelfLabelsScreen(
        deps: ShelfLabelsDeps(
          listPrograms: () async => [
            for (final p in programs.values)
              PromoProgramFilterOption(
                id: p.id,
                description: p.description,
                status: 'approved',
                fujitsuPromId: p.fujitsuPromId,
                barcodes: {for (final l in p.lines) l.barcode},
              ),
          ],
          loadProgram: (id) async => programs[id],
          fetchImages: (_, __) async => const {},
          listProjects: () async => const [],
        ),
      ),
    ));
    await tester.pump();

    await tester.tap(find.byKey(const Key('shelf-pick-programs')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('shelf-program-a')));
    await tester.tap(find.byKey(const Key('shelf-program-b')));
    await tester.tap(find.byKey(const Key('shelf-program-confirm')));
    await tester.pumpAndSettle();

    expect(find.text('جبنة الأول'), findsWidgets);
    expect(find.text('لبن الثاني'), findsWidgets);
    expect(find.textContaining('ورقة 1 من'), findsWidgets);

    await tester.tap(find.byKey(const Key('shelf-size-ten')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('shelf-size-twelve')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('shelf-size-fifteen')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('shelf-size-custom')));
    await tester.pump();
    expect(find.byKey(const Key('shelf-custom-w')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('shelf-custom-w')), '8');
    await tester.enterText(find.byKey(const Key('shelf-custom-h')), '5');
    await tester.pump();

    await tester.tap(find.byKey(const Key('shelf-template-promoRed')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('shelf-template-navy')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('shelf-template-minimal')));
    await tester.pump();
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('جبنة الأول').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('shelf-tag-editor')), findsOneWidget);
    await tester.tap(find.byKey(const Key('shelf-weight-g250')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('shelf-edit-save')));
    await tester.pumpAndSettle();
    // 30 / 4 = 7.50 on the quarter-kilo tag.
    expect(find.text('7'), findsWidgets);
    expect(find.text('250 جم'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
