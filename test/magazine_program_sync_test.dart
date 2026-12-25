import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/data/magazine_project_store.dart';
import 'package:safeer_market/features/admin/data/promo_program_service.dart';
import 'package:safeer_market/features/admin/presentation/widgets/magazine_program_sources.dart';
import 'package:safeer_market/features/admin/presentation/widgets/magazine_program_sync.dart';
import 'package:safeer_market/features/admin/presentation/widgets/promotional_magazine_generator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_magazine_projects.dart';

PromoProgramLine _line(
  String barcode,
  int page, {
  double retail = 20,
  double offer = 15,
}) =>
    PromoProgramLine(
      barcode: barcode,
      name: 'صنف $barcode',
      retailPrice: retail,
      offerPrice: offer,
      pageNumber: page,
    );

MagazineProgramSource _program(
  String id,
  List<PromoProgramLine> lines, {
  int pageCount = 1,
  Map<int, String> notes = const {},
  Map<int, String> names = const {},
}) =>
    MagazineProgramSource(
      id: id,
      description: 'برنامج $id',
      lines: lines,
      pageCount: pageCount,
      pageNotes: notes,
      pageNames: names,
    );

void main() {
  group('diff engine', () {
    test('finds new pages / items / prices / notes / removals only', () {
      final current = _program('a', [
        _line('x1', 1),
        _line('x2', 1),
        _line('x3', 2),
        _line('0123', 2),
      ], pageCount: 2, notes: const {2: 'قديم'});
      final latest = _program('a', [
        _line('x1', 1, retail: 22, offer: 16),
        _line('x4', 1),
        _line('zone', 1),
        _line('123', 2),
        _line('x3', 2),
        _line('x5', 3),
        _line('x6', 3),
      ], pageCount: 3, notes: const {2: 'جديد'}, names: const {3: 'ألبان'});
      final plan = diffMagazinePrograms(
        current: [current],
        latest: [latest],
        // «zone» sits in a brand zone / price stamp: not new.
        inMagazine: {
          for (final id in ['x1', 'x2', 'x3', '0123', 'zone'])
            ...magazineItemKeys(id: id, barcode: id),
        },
        shown: {'x1', 'x2', 'x3', '0123'},
        prices: {
          for (final id in ['x1', 'x2', 'x3', '0123'])
            id: (price: 20.0, offer: 15.0),
        },
      );
      expect(plan.pages.single.page, 3);
      expect(plan.pages.single.newName, 'ألبان');
      expect([for (final l in plan.pages.single.lines) l.barcode], ['x5', 'x6']);
      // «123» is «0123» with leading zeros dropped: same item.
      expect([for (final c in plan.items) c.productId], ['x4']);
      expect([for (final c in plan.prices) c.productId], ['x1']);
      expect(plan.prices.single.oldPrice, 20);
      expect(plan.notes.single.page, 2);
      expect(plan.notes.single.newNote, 'جديد');
      expect([for (final c in plan.removed) c.productId], ['x2']);
      expect(plan.defaultSelection.any((k) => k.startsWith('removed:')),
          isFalse);

      final next = applyMagazineSync([current], plan, plan.defaultSelection);
      final program = next.single;
      expect(program.pageCount, 3);
      expect(program.pageNotes[2], 'جديد');
      expect(program.pageNames[3], 'ألبان');
      final barcodes = [for (final l in program.lines) l.barcode];
      // x2 not ticked for removal: kept. x1 has the new price, same page.
      expect(barcodes, containsAll(['x1', 'x2', 'x3', 'x4', 'x5', 'x6']));
      final x1 = program.lines.firstWhere((l) => l.barcode == 'x1');
      expect(x1.retailPrice, 22);
      expect(x1.pageNumber, 1);

      // Nothing ticked: the program list is unchanged.
      expect(identical(applyMagazineSync([current], plan, {}).single, current),
          isTrue);
    });

    test('up-to-date programs give an empty plan; failed loads are skipped',
        () {
      final a = _program('a', [_line('x1', 1)]);
      final b = _program('b', [_line('y1', 1)]);
      final plan = diffMagazinePrograms(
        current: [a, b],
        latest: [_program('a', [_line('x1', 1)])],
        inMagazine: magazineItemKeys(id: 'x1', barcode: 'x1'),
        shown: {'x1', 'y1'},
        prices: {'x1': (price: 20, offer: 15)},
      );
      expect(plan.isEmpty, isTrue);
    });

    test('page layout numbers programs one after another', () {
      final layout = magazineProgramLayout([
        _program('a', [_line('x', 2)], names: const {1: 'أ'}),
        _program('b', [_line('y', 1)], notes: const {1: 'ن'}),
      ]);
      expect(layout.offsets, [0, 2]);
      expect(layout.names, {1: 'أ'});
      expect(layout.notes, {3: 'ن'});
      expect(layout.sources, {1: 'a', 2: 'a', 3: 'b'});
      expect(layout.origins[3], 'برنامج برنامج b • ص 1');
    });
  });

  group('studio', () {
    late MemoryMagazineProjects repo;
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      repo = MemoryMagazineProjects();
      MagazineProjectRepository.debugOverride = repo;
    });
    tearDown(() {
      MagazineProjectRepository.debugOverride = null;
      debugMagazineProgramLoader = null;
    });

    testWidgets('smart sync adds pages / items / prices, one undo, '
        'program removal keeps the other pages', (tester) async {
      tester.view.physicalSize = const Size(1600, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      List<PromoProgramLine> lines(String p, int pages) => [
            for (var page = 1; page <= pages; page++)
              for (var i = 0; i < 3; i++) _line('$p-$page-$i', page),
          ];
      final a = _program('a', lines('a', 2), pageCount: 2);
      final b = _program('b', lines('b', 2), pageCount: 2);
      debugMagazineProgramLoader = (id) async => switch (id) {
            'a' => _program(
                'a',
                [
                  for (final l in lines('a', 2))
                    if (l.barcode == 'a-2-0')
                      _line('a-2-0', 2, retail: 30, offer: 25)
                    else
                      l,
                  _line('a-1-new', 1),
                  _line('a-3-0', 3),
                  _line('a-3-1', 3),
                ],
                pageCount: 3,
                names: const {3: 'جديدة'},
              ),
            'b' => _program('b', lines('b', 2), pageCount: 2),
            _ => null,
          };

      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () => showPromotionalMagazineGenerator(
                context,
                products: const [],
                programs: [a, b],
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ));
      Future<void> settle([int frames = 12]) async {
        for (var i = 0; i < frames; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      Future<void> ctrl(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await settle(3);
      }

      Future<Map<String, dynamic>> saved() async {
        await tester.tap(find.byKey(const Key('project-save')));
        await settle(5);
        final state = repo.rows.values.single['state_json'] as Map;
        return Map<String, dynamic>.from(state['studio'] as Map);
      }

      Map<String, dynamic> host() => Map<String, dynamic>.from(
          (repo.rows.values.single['state_json'] as Map)['host'] as Map);

      Future<void> hidePage(int i) async {
        final hide = find.descendant(
          of: find.byKey(Key('studio-page-row-$i')),
          matching: find.byTooltip('إخفاء من التصدير'),
        );
        await tester.ensureVisible(hide);
        await tester.tap(hide);
        await settle(3);
      }

      await tester.tap(find.text('open'));
      await settle(20);
      expect(tester.takeException(), isNull);

      // Design work before the sync: program b's 2nd page hidden from export.
      await hidePage(3);
      var studio = await saved();
      expect(studio['hiddenPages'], [3]);

      // ── «تحديث برامج العروض» ──
      await settle(80);
      await tester.tap(find.byKey(const Key('project-sync-programs')));
      await settle(6);
      expect(find.byKey(const Key('program-sync-dialog')), findsOneWidget);
      expect(
        find.text('تم العثور على: +1 صفحة جديدة • +1 أصناف جديدة • '
            '1 تحديثات أسعار'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('sync-apply')));
      await settle(6);
      expect(tester.takeException(), isNull);
      expect(find.textContaining('اضغط حفظ المشروع لتثبيت التعديلات'),
          findsOneWidget);

      studio = await saved();
      final order = (studio['orderedProductIds'] as List).cast<String>();
      expect(order, containsAll(['a-1-new', 'a-3-0', 'a-3-1']));
      final pageOf = Map<String, dynamic>.from(studio['progPageOf'] as Map);
      expect(pageOf['a-1-new'], 1);
      expect(pageOf['a-3-0'], 3);
      // Program b moved one page down; its hidden page followed it.
      expect(pageOf['b-1-0'], 4);
      expect(studio['hiddenPages'], [4]);
      double priceOf(Map<String, dynamic> s, String id) =>
          ((s['products'] as List).cast<Map>().firstWhere(
                  (p) => p['id'] == id)['price'] as num)
              .toDouble();
      expect(priceOf(studio, 'a-2-0'), 30);
      // The host keeps only the applied lines (resume shows the same).
      final hostLines = [
        for (final p in (host()['programs'] as List).cast<Map>())
          for (final l in (p['lines'] as List).cast<Map>()) l['barcode'],
      ];
      expect(hostLines, containsAll(['a-1-new', 'a-3-0', 'a-3-1']));

      // One Ctrl+Z reverts the whole sync.
      await ctrl(LogicalKeyboardKey.keyZ);
      studio = await saved();
      expect(studio['orderedProductIds'], isNot(contains('a-3-0')));
      expect(studio['orderedProductIds'], isNot(contains('a-1-new')));
      expect(priceOf(studio, 'a-2-0'), 20);
      expect(studio['hiddenPages'], [3]);
      await ctrl(LogicalKeyboardKey.keyY);
      studio = await saved();
      expect(studio['hiddenPages'], [4]);

      // Second sync: nothing left to add.
      await settle(80);
      await tester.tap(find.byKey(const Key('project-sync-programs')));
      await settle(6);
      expect(find.byKey(const Key('program-sync-dialog')), findsNothing);
      expect(
        find.text(
            'كل برامج العروض محدّثة بالفعل — لا توجد صفحات أو أصناف جديدة ✓'),
        findsOneWidget,
      );
      await settle(40);

      // ── Removing program a: only its pages go, b keeps its design ──
      final remove = find.descendant(
        of: find.byKey(const Key('magazine-program-chip-0')),
        matching: find.byTooltip('إزالة'),
      );
      await tester.tap(remove);
      await settle(4);
      await tester.tap(find.byKey(const Key('confirm-remove-program-ok')));
      await settle(8);
      studio = await saved();
      expect(
        (studio['orderedProductIds'] as List).where((id) => '$id'.startsWith('a-')),
        isEmpty,
      );
      final pageOfB = Map<String, dynamic>.from(studio['progPageOf'] as Map);
      expect(pageOfB['b-1-0'], 1);
      expect(studio['hiddenPages'], [1]);
      expect(
        [for (final p in (host()['programs'] as List).cast<Map>()) p['id']],
        ['b'],
      );
      // Undo brings program a back with its synced pages.
      await ctrl(LogicalKeyboardKey.keyZ);
      studio = await saved();
      expect(studio['orderedProductIds'], contains('a-3-0'));
      expect(studio['hiddenPages'], [4]);
      expect(
        [for (final p in (host()['programs'] as List).cast<Map>()) p['id']],
        ['a', 'b'],
      );
      expect(tester.takeException(), isNull);
    });
  });
}
