import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/data/promo_program_service.dart';
import 'package:safeer_market/features/admin/presentation/widgets/magazine_program_sources.dart';
import 'package:safeer_market/features/admin/presentation/widgets/promotional_magazine_generator.dart';
import 'package:shared_preferences/shared_preferences.dart';

PromoProgramLine _line(String barcode, int page) => PromoProgramLine(
      barcode: barcode,
      name: 'صنف $barcode',
      retailPrice: 20,
      offerPrice: 15,
      pageNumber: page,
    );

MagazineProgramSource _program(
  String id,
  int no,
  String desc,
  Map<int, int> itemsPerPage,
  Map<int, String> names,
) {
  return MagazineProgramSource(
    id: id,
    description: desc,
    fujitsuPromId: no,
    pageCount: itemsPerPage.length,
    pageNames: names,
    pageNotes: const {1: 'خلفية حمراء'},
    startAt: DateTime(2026, 12, 20),
    endAt: DateTime(2026, 12, 31),
    lines: [
      for (final e in itemsPerPage.entries)
        for (var i = 0; i < e.value; i++) _line('$id-${e.key}-$i', e.key),
    ],
  );
}

void main() {
  testWidgets('studio keeps program pages 1:1 with a clean two-panel layout',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () => showPromotionalMagazineGenerator(
                context,
                products: const [],
                programs: [
                  _program('a', 1715, 'عروض الحلواني', {1: 12, 2: 8},
                      {1: 'حلواني', 2: 'أطياب'}),
                  _program('b', 1716, 'عروض الألبان', {1: 15}, {1: 'ألبان'}),
                ],
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(tester.takeException(), isNull);
    // Programs picker is visible at the top of the right rail.
    expect(find.byKey(const Key('magazine-program-add')), findsOneWidget);
    expect(find.text('اختيار برامج العروض'), findsOneWidget);
    expect(find.textContaining('1. #1715'), findsOneWidget);
    expect(find.textContaining('2. #1716'), findsOneWidget);

    // Exactly three pages, one per program page, items kept together.
    expect(find.byKey(const Key('studio-page-row-0')), findsOneWidget);
    expect(find.byKey(const Key('studio-page-row-2')), findsOneWidget);
    expect(find.byKey(const Key('studio-page-row-3')), findsNothing);
    expect(find.text('حلواني (12 صنف)'), findsOneWidget);
    expect(find.text('أطياب (8 صنف)'), findsOneWidget);
    expect(find.text('ألبان (15 صنف)'), findsOneWidget);

    // No automatic «قسم: …» banner and no duplicated layout controls.
    expect(find.textContaining('قسم:'), findsNothing);
    expect(find.byKey(const Key('studio-grid-buttons')), findsOneWidget);
    expect(find.text('تخطيط الشبكة'), findsNothing);
    expect(find.text('إعدادات المجلة العامة'), findsNothing);
    expect(find.byKey(const Key('magazine-designer-note')), findsOneWidget);

    // «الأصناف» lists only the 12 items of the active page.
    await tester.tap(find.byKey(const Key('studio-tab-1')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('12 كارت • 12 صنف'), findsOneWidget);
    expect(find.byKey(const Key('studio-split-two')), findsOneWidget);
    await tester.tap(find.descendant(
      of: find.byKey(const Key('studio-items-list')),
      matching: find.text('صنف a-1-0'),
    ));
    await tester.pump(const Duration(milliseconds: 300));

    // «التحرير» shows the card editor in accordions.
    await tester.tap(find.byKey(const Key('studio-tab-2')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('1. الاسم والوصف'), findsOneWidget);
    expect(find.text('4. حجم الكارت'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Picker dialog opens with the current programs ticked.
    await tester.tap(find.byKey(const Key('magazine-program-add')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('اختيار برامج العروض'), findsNWidgets(2));
    expect(find.text('تطبيق'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
