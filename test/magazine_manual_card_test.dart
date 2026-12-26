import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/data/magazine_project_store.dart';
import 'package:safeer_market/features/admin/presentation/widgets/magazine_program_sources.dart';
import 'package:safeer_market/features/admin/data/promo_program_service.dart';
import 'package:safeer_market/features/admin/presentation/widgets/promotional_magazine_generator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_magazine_projects.dart';

PromoProgramLine _line(String barcode, int page) => PromoProgramLine(
      barcode: barcode,
      name: 'صنف $barcode',
      retailPrice: 20,
      offerPrice: 15,
      pageNumber: page,
    );

void main() {
  late MemoryMagazineProjects repo;
  setUp(() {
    repo = MemoryMagazineProjects();
    MagazineProjectRepository.debugOverride = repo;
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => MagazineProjectRepository.debugOverride = null);

  testWidgets('manual card joins the page without moving saved cards',
      (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late BuildContext home;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        home = context;
        return Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () => showPromotionalMagazineGenerator(
                context,
                products: const [],
                programs: [
                  MagazineProgramSource(
                    id: 'a',
                    description: 'عروض',
                    fujitsuPromId: 1,
                    pageCount: 2,
                    pageNames: const {1: 'حلواني', 2: 'فارغة'},
                    lines: [
                      for (var i = 0; i < 4; i++) _line('a-1-$i', 1),
                    ],
                  ),
                ],
              ),
              child: const Text('open'),
            ),
          ),
        );
      }),
    ));

    Future<void> settle([int frames = 16]) async {
      for (var i = 0; i < frames; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
    }

    await tester.tap(find.text('open'));
    await settle();

    Rect box(String id) => tester.getRect(find.byKey(ValueKey('flyer-card-$id')));
    final before = {for (var i = 0; i < 4; i++) 'a-1-$i': box('a-1-$i')};

    await tester.tap(find.byKey(const Key('studio-tab-2')));
    await settle(4);
    await tester.tap(find.byKey(const Key('layer-add-manual')));
    await settle(4);
    expect(find.byKey(const Key('manual-card-dialog')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('manual-name-field')), 'جبن يدوي');
    await tester.enterText(find.byKey(const Key('manual-offer-field')), '١٢٫٥');
    await tester.enterText(find.byKey(const Key('manual-old-field')), '18');
    await tester.tap(find.byKey(const Key('manual-weight-250 جم')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('manual-card-add')));
    await settle(6);

    expect(find.text('جبن يدوي'), findsWidgets);
    final manual = find.byWidgetPredicate((w) {
      final key = w.key;
      return key is ValueKey<String> &&
          key.value.startsWith('flyer-card-manual_');
    });
    expect(manual, findsOneWidget);
    for (final e in before.entries) {
      final now = box(e.key);
      expect(now.left, closeTo(e.value.left, 0.5), reason: e.key);
      expect(now.top, closeTo(e.value.top, 0.5), reason: e.key);
      expect(now.width, closeTo(e.value.width, 0.5), reason: e.key);
      expect(now.height, closeTo(e.value.height, 0.5), reason: e.key);
    }
    expect(find.byKey(const Key('studio-tab-body-2')), findsOneWidget);
    expect(find.byKey(const Key('manual-offer-field-${''}')), findsNothing);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(4);
    expect(manual, findsNothing);
    for (final e in before.entries) {
      expect(box(e.key).left, closeTo(e.value.left, 0.5));
    }

    // Blank program page: the manual card is the only card.
    await tester.tap(find.byKey(const Key('studio-page-row-1')));
    await settle(4);
    await tester.tap(find.byKey(const Key('studio-tab-1')));
    await settle(3);
    await tester.tap(find.byKey(const Key('studio-add-manual-items')));
    await settle(4);
    await tester.enterText(
        find.byKey(const Key('manual-name-field')), 'صنف الصفحة الفارغة');
    await tester.enterText(find.byKey(const Key('manual-offer-field')), '9');
    await tester.tap(find.byKey(const Key('manual-card-add')));
    await settle(6);
    expect(find.text('صنف الصفحة الفارغة'), findsWidgets);
    expect(
      find.byWidgetPredicate((w) {
        final key = w.key;
        return key is ValueKey<String> &&
            key.value.startsWith('flyer-card-manual_');
      }),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('project-save')));
    await settle(8);
    expect(repo.rows, hasLength(1));
    final projectId = repo.rows.keys.single;
    final studio =
        repo.rows[projectId]!['state_json']['studio'] as Map<String, dynamic>;
    final overrides = studio['itemOverrides'] as Map;
    final manualIds = [
      for (final id in overrides.keys)
        if ('$id'.startsWith('manual_')) '$id',
    ];
    expect(manualIds, isNotEmpty);
    expect(overrides[manualIds.first]['isManualItem'], isTrue);
    expect(studio['orderedProductIds'], isNot(contains(manualIds.first)));

    await tester.tap(find.byTooltip('رجوع').first);
    await settle(12);
    // Unsaved? Save already happened after the blank-page add, then no edits.
    if (find.byKey(const Key('studio-exit-dialog')).evaluate().isNotEmpty) {
      await tester.tap(find.text('خروج بدون حفظ'));
      await settle(8);
    }

    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      home = context;
      return const Scaffold(body: SizedBox());
    })));
    unawaitedOpen(home, projectId);
    await settle();
    expect(find.text('صنف الصفحة الفارغة'), findsWidgets);
    expect(find.byKey(const ValueKey('flyer-card-a-1-0')), findsNothing);
    await tester.tap(find.byKey(const Key('studio-page-row-0')));
    await settle(4);
    expect(find.byKey(const ValueKey('flyer-card-a-1-0')), findsOneWidget);
  });
}

void unawaitedOpen(BuildContext context, String id) {
  openMagazineProject(context, id);
}
