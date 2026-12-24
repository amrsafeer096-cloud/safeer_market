import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/data/magazine_project_store.dart';
import 'package:safeer_market/features/admin/data/promo_page_frame_models.dart';
import 'package:safeer_market/features/admin/data/promo_program_service.dart';
import 'package:safeer_market/features/admin/presentation/widgets/magazine_program_sources.dart';
import 'package:safeer_market/features/admin/presentation/widgets/promotional_magazine_generator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_magazine_projects.dart';

void main() {
  group('PromoPageFrame model', () {
    test('zone rects tile the safe area (RTL: first zone on the right)', () {
      const size = Size(400, 600);
      final halves =
          promoZoneRects(PromoZoneSplit.halves, const [0.6, 0.5], size, 0);
      expect(halves[0], const Rect.fromLTRB(0, 0, 400, 360));
      expect(halves[1], const Rect.fromLTRB(0, 360, 400, 600));

      final h2q = promoZoneRects(
          PromoZoneSplit.halfTwoQuarters, const [0.5, 0.5], size, 8);
      expect(h2q, hasLength(3));
      expect(h2q[0].bottom, 296);
      expect(h2q[1].left, greaterThan(h2q[2].right));
      for (var i = 0; i < h2q.length; i++) {
        for (var j = i + 1; j < h2q.length; j++) {
          expect(h2q[i].overlaps(h2q[j]), isFalse);
        }
      }
      expect(promoZoneRects(PromoZoneSplit.quad, const [0.5, 0.5], size, 0),
          hasLength(4));
    });

    test('divider drags clamp ratios', () {
      final d = promoZoneDividers(
          PromoZoneSplit.halves, const [0.5, 0.5], const Size(400, 600));
      expect(d.single.horizontal, isTrue);
      expect(d.single.position, 300);
      final r = promoDragRatio(
          PromoZoneSplit.halves, const [0.5, 0.5], d.single, 60, 600);
      expect(r[0], closeTo(0.6, 1e-9));
      final far = promoDragRatio(
          PromoZoneSplit.halves, const [0.5, 0.5], d.single, 900, 600);
      expect(far[0], 0.8);
      final side = promoZoneDividers(
          PromoZoneSplit.sideBySide, const [0.5, 0.5], const Size(400, 600));
      // Dragging the vertical line left grows the right-hand (first) zone.
      final grown = promoDragRatio(
          PromoZoneSplit.sideBySide, const [0.5, 0.5], side.single, -40, 400);
      expect(grown[0], closeTo(0.6, 1e-9));
    });

    test('auto columns and distribution', () {
      expect(promoAutoColumns(1, 300, 300), 1);
      expect(promoAutoColumns(4, 400, 460), 2);
      expect(promoAutoColumns(6, 900, 220), greaterThanOrEqualTo(3));
      final items = [
        (id: 'a1', name: 'الوطنية فراخ'),
        (id: 'a2', name: 'الوطنية بانيه'),
        (id: 'b1', name: 'لافيل جبنة'),
        (id: 'b2', name: 'لافيل زبدة'),
      ];
      final byBrand = promoDistributeZones(items, 2);
      expect(byBrand['a1'], byBrand['a2']);
      expect(byBrand['b1'], byBrand['b2']);
      expect(byBrand['a1'], isNot(byBrand['b1']));
      final even = promoDistributeZones(items, 2, byBrand: false);
      expect(even, {'a1': 0, 'a2': 0, 'b1': 1, 'b2': 1});
    });

    test('JSON round trip with defaults for old projects', () {
      final frame = PromoPageFrame(
        backgroundBytes: Uint8List.fromList([1, 2, 3]),
        hideDefaultHeaderFooter: true,
        safeTop: 0.2,
        safeBottom: 0.9, // clamped to 0.45
        safeLeft: 0.05,
        safeRight: 0.05,
        cardSurface: PromoCardSurface.glass,
        split: PromoZoneSplit.halfTwoQuarters,
        ratios: const [0.6, 0.4],
        zoneGap: 12,
        zoneOf: const {'x': 2},
      ).withZone(
        1,
        const PromoPageZone(
          bgColor: Color(0xFFF26B1D),
          bgColor2: Color(0xFFFFFFFF),
          title: 'الوطنية',
          columns: 3,
          heroFirst: true,
        ),
      );
      final copy = PromoPageFrame.fromJson(
        jsonDecode(jsonEncode(frame.toJson())) as Map<String, dynamic>,
      );
      expect(copy.backgroundBytes, [1, 2, 3]);
      expect(copy.hideDefaultHeaderFooter, isTrue);
      expect(copy.safeTop, 0.2);
      expect(copy.safeBottom, PromoPageFrame.maxInset);
      expect(copy.cardSurface, PromoCardSurface.glass);
      expect(copy.split, PromoZoneSplit.halfTwoQuarters);
      expect(copy.ratios, [0.6, 0.4]);
      expect(copy.zoneGap, 12);
      expect(copy.zoneOf, {'x': 2});
      expect(copy.zoneAt(1).title, 'الوطنية');
      expect(copy.zoneAt(1).bgColor, const Color(0xFFF26B1D));
      expect(copy.zoneAt(1).columns, 3);
      expect(copy.zoneAt(1).heroFirst, isTrue);
      expect(copy.zoneAt(2).title, '');

      final legacy = PromoPageFrame.fromJson(const {});
      expect(legacy.isEmpty, isTrue);
      expect(legacy.split, PromoZoneSplit.none);
    });
  });

  group('studio', () {
    late MemoryMagazineProjects repo;
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      repo = MemoryMagazineProjects();
      MagazineProjectRepository.debugOverride = repo;
    });
    tearDown(() => MagazineProjectRepository.debugOverride = null);

    testWidgets('safe area + brand zones render, save and resume',
        (tester) async {
      tester.view.physicalSize = const Size(1600, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Column(
              children: [
                FilledButton(
                  onPressed: () => showPromotionalMagazineGenerator(
                    context,
                    products: const [],
                    programs: [
                      MagazineProgramSource(
                        id: 'a',
                        description: 'عروض',
                        pageCount: 1,
                        lines: [
                          for (var i = 0; i < 4; i++)
                            PromoProgramLine(
                              barcode: 'w$i',
                              name: 'الوطنية صنف $i',
                              retailPrice: 20,
                              offerPrice: 15,
                              pageNumber: 1,
                            ),
                          for (var i = 0; i < 4; i++)
                            PromoProgramLine(
                              barcode: 'l$i',
                              name: 'لافيل صنف $i',
                              retailPrice: 30,
                              offerPrice: 25,
                              pageNumber: 1,
                            ),
                        ],
                      ),
                    ],
                  ),
                  child: const Text('open'),
                ),
                FilledButton(
                  onPressed: () => openMagazineProject(
                    context,
                    repo.rows.keys.single,
                  ),
                  child: const Text('resume'),
                ),
              ],
            ),
          ),
        ),
      ));
      Future<void> settle([int frames = 20]) async {
        for (var i = 0; i < frames; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      Future<void> tapKey(String key) async {
        final f = find.byKey(Key(key));
        await tester.ensureVisible(f);
        await settle(2);
        await tester.tap(f);
        await settle(3);
      }

      await tester.tap(find.text('open'));
      await settle();

      // Page 1 in this flow may be the cover: go to the first product page.
      if (find.text('خلفية الشركة / إطار الصفحة').evaluate().isEmpty) {
        await tester.tap(find.byTooltip('الصفحة التالية').first);
        await settle(5);
      }
      expect(find.text('+ بوستر جاهز (أسعار فقط)'), findsWidgets);

      await tester.ensureVisible(find.text('خلفية الشركة / إطار الصفحة'));
      await tester.tap(find.text('خلفية الشركة / إطار الصفحة'));
      await settle(5);
      await tapKey('frame-adjust-safe');
      expect(find.byKey(const Key('safe-guide-top')), findsOneWidget);
      expect(find.byKey(const Key('safe-guide-bottom')), findsOneWidget);
      expect(find.byKey(const Key('safe-guide-sides')), findsOneWidget);

      // Drag the top guide down: the product area shrinks with it.
      final before = tester.getRect(find.byKey(const Key('page-safe-area')));
      await tester.drag(
          find.byKey(const Key('safe-guide-top')), const Offset(0, 60));
      await settle(3);
      final after = tester.getRect(find.byKey(const Key('page-safe-area')));
      expect(after.top, greaterThan(before.top + 20));

      await tester.ensureVisible(find.text('تقسيم الصفحة لشركات'));
      await tester.tap(find.text('تقسيم الصفحة لشركات'));
      await settle(5);
      await tapKey('zone-split-halves');
      expect(find.byKey(const Key('brand-zone-0')), findsOneWidget);
      expect(find.byKey(const Key('brand-zone-1')), findsOneWidget);
      final safe = tester.getRect(find.byKey(const Key('page-safe-area')));
      for (final z in ['brand-zone-0', 'brand-zone-1']) {
        final r = tester.getRect(find.byKey(Key(z)));
        expect(r.top, greaterThanOrEqualTo(safe.top - 0.5));
        expect(r.bottom, lessThanOrEqualTo(safe.bottom + 0.5));
      }
      await tapKey('zone-select-1');
      final color = find.descendant(
        of: find.byKey(const Key('zone-color')),
        matching: find.byType(InkWell),
      );
      await tester.ensureVisible(color.first);
      await tester.tap(color.first);
      await settle(3);

      // Save & exit, then resume.
      await tester.tap(find.byTooltip('رجوع').first);
      await settle(3);
      await tester.tap(find.byKey(const Key('studio-exit-save')));
      await settle(15);
      final state = jsonEncode(repo.rows.values.single['state_json']);
      expect(state, contains('"brandZonesLayout":"halves"'));
      expect(state, contains('"adjustSafeArea":true'));

      await tester.tap(find.text('resume'));
      await settle(25);
      if (find.byKey(const Key('brand-zone-0')).evaluate().isEmpty) {
        await tester.tap(find.byTooltip('الصفحة التالية').first);
        await settle(5);
      }
      expect(find.byKey(const Key('brand-zone-0')), findsOneWidget);
      expect(find.byKey(const Key('brand-zone-1')), findsOneWidget);
      expect(find.byKey(const Key('safe-guide-top')), findsOneWidget);
      final resumed =
          tester.getRect(find.byKey(const Key('page-safe-area')));
      expect(resumed.top, closeTo(after.top, 1));
    });
  });
}
