import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:safeer_market/features/admin/data/magazine_project_store.dart';
import 'package:safeer_market/features/admin/data/promo_magazine_studio_models.dart';
import 'package:safeer_market/features/admin/data/promo_page_frame_models.dart';
import 'package:safeer_market/features/admin/data/promo_program_service.dart';
import 'package:safeer_market/features/admin/presentation/widgets/magazine_program_sources.dart';
import 'package:safeer_market/features/admin/presentation/widgets/promotional_magazine_generator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_magazine_projects.dart';

const _pageAspect = 794 / 1123;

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
      expect(d.single.position, 300);
      final r = promoDragRatio(
          PromoZoneSplit.halves, const [0.5, 0.5], d.single, 60, 600);
      expect(r[0], closeTo(0.6, 1e-9));
      final far = promoDragRatio(
          PromoZoneSplit.halves, const [0.5, 0.5], d.single, 900, 600);
      expect(far[0], 0.8);
    });

    test('auto columns and distribution', () {
      expect(promoAutoColumns(1, 300, 300), 1);
      expect(promoAutoColumns(4, 400, 460), 2);
      final items = [
        (id: 'a1', name: 'الوطنية فراخ'),
        (id: 'a2', name: 'الوطنية بانيه'),
        (id: 'b1', name: 'لافيل جبنة'),
        (id: 'b2', name: 'لافيل زبدة'),
      ];
      final byBrand = promoDistributeZones(items, 2);
      expect(byBrand['a1'], byBrand['a2']);
      expect(byBrand['a1'], isNot(byBrand['b1']));
    });

    test('a new banner keeps its natural ratio; the 2nd goes to the bottom',
        () {
      final bytes = Uint8List.fromList([1]);
      final first = promoPlaceDesignLayer(
        id: 'a',
        bytes: bytes,
        aspect: 3, // 3:1 Giardino-style banner
        pageAspect: _pageAspect,
      );
      expect(first.x, 0);
      expect(first.y, 0);
      expect(first.width, 1);
      expect(first.height, closeTo(_pageAspect / 3, 1e-9));
      expect(first.lockAspect, isTrue);
      expect(first.fit, PromoPageBgFit.contain);

      final second = promoPlaceDesignLayer(
        id: 'b',
        bytes: bytes,
        aspect: 3,
        pageAspect: _pageAspect,
        existing: [first],
      );
      expect(second.y, closeTo(1 - second.height, 1e-9));

      // Taller than the page: full height, natural width, centred.
      final tall = promoPlaceDesignLayer(
        id: 'c',
        bytes: bytes,
        aspect: 0.5,
        pageAspect: _pageAspect,
      );
      expect(tall.height, 1);
      expect(tall.width, closeTo(0.5 / _pageAspect, 1e-9));
      expect(tall.x, closeTo((1 - tall.width) / 2, 1e-9));
    });

    test('presets, locked resize and snapping', () {
      final l = PromoDesignLayer(
        id: 'a',
        bytes: Uint8List.fromList([1]),
        x: 0.2,
        y: 0.3,
        width: 0.5,
        height: 0.1,
        aspect: 4,
      );
      final bottom =
          promoApplyLayerPreset(l, PromoLayerPreset.bottom, _pageAspect);
      expect(bottom.width, 1);
      expect(bottom.height, closeTo(_pageAspect / 4, 1e-9));
      expect(bottom.y + bottom.height, closeTo(1, 1e-9));
      final cover =
          promoApplyLayerPreset(l, PromoLayerPreset.cover, _pageAspect);
      expect(cover.fit, PromoPageBgFit.cover);
      expect((cover.width, cover.height), (1.0, 1.0));

      // Bottom-right corner, aspect locked: proportions kept, top-left fixed.
      final grown = promoResizeLayer(l, 1, 1, 0.1, 0.5);
      expect(grown.x, l.x);
      expect(grown.y, l.y);
      expect(grown.width, closeTo(0.6, 1e-9));
      expect(grown.height / grown.width, closeTo(l.height / l.width, 1e-9));
      // Unlocked: free stretch.
      final free =
          promoResizeLayer(l.copyWith(lockAspect: false), 0, 1, 0, 0.2);
      expect(free.height, closeTo(0.3, 1e-9));
      expect(free.width, closeTo(l.width, 1e-9));

      expect(promoSnapTo(395, [397, 500], 7), 397);
      expect(promoSnapTo(380, [397], 7), isNull);
    });

    test('JSON round trip, legacy single background converts to a layer', () {
      final frame = PromoPageFrame(
        designLayers: [
          PromoDesignLayer(
            id: 'top',
            bytes: Uint8List.fromList([1, 2, 3]),
            height: 0.2,
            aspect: 3.5,
            opacity: 0.8,
          ),
          PromoDesignLayer(
            id: 'bottom',
            bytes: Uint8List.fromList([4]),
            y: 0.8,
            height: 0.2,
            locked: true,
          ),
        ],
        pageBaseColor: const Color(0xFF1B5E20),
        lastRowAlign: PromoRowAlign.end,
        hideDefaultHeaderFooter: true,
        safeTop: 0.2,
        safeBottom: 0.9, // clamped to 0.45
        split: PromoZoneSplit.halves,
      ).withZone(1, const PromoPageZone(lastRowAlign: PromoRowAlign.start));
      final copy = PromoPageFrame.fromJson(
        jsonDecode(jsonEncode(frame.toJson())) as Map<String, dynamic>,
      );
      expect(copy.designLayers.map((l) => l.id), ['top', 'bottom']);
      expect(copy.designLayers.first.bytes, [1, 2, 3]);
      expect(copy.designLayers.first.aspect, 3.5);
      expect(copy.designLayers.first.opacity, 0.8);
      expect(copy.designLayers.last.y, 0.8);
      expect(copy.designLayers.last.locked, isTrue);
      expect(copy.pageBaseColor, const Color(0xFF1B5E20));
      expect(copy.lastRowAlign, PromoRowAlign.end);
      expect(copy.safeBottom, PromoPageFrame.maxInset);
      expect(copy.zoneAt(1).lastRowAlign, PromoRowAlign.start);

      final legacy = PromoPageFrame.fromJson({
        'bgB64': base64Encode([9, 9]),
        'bgFit': 'cover',
        'hideDefaultHeaderFooter': true,
      });
      expect(legacy.designLayers, hasLength(1));
      expect(legacy.designLayers.single.bytes, [9, 9]);
      expect(legacy.designLayers.single.fit, PromoPageBgFit.cover);
      expect(legacy.designLayers.single.width, 1);
      expect(legacy.designLayers.single.height, 1);

      final empty = PromoPageFrame.fromJson(const {});
      expect(empty.isEmpty, isTrue);
      expect(empty.lastRowAlign, PromoRowAlign.center);
    });

    test('card offsets round trip', () {
      const o = PromoItemOverride(cardOffsetX: 0.12, cardOffsetY: -0.05);
      final copy = PromoItemOverride.fromJson(
        jsonDecode(jsonEncode(o.toJson())) as Map<String, dynamic>,
      );
      expect(copy.cardOffsetX, 0.12);
      expect(copy.cardOffsetY, -0.05);
      expect(const PromoItemOverride().toJson().containsKey('cardOffsetX'),
          isFalse);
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

    testWidgets(
        'centred last row, ✥ card move with snap, design layers, save/resume',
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
                          for (var i = 0; i < 8; i++)
                            PromoProgramLine(
                              barcode: 'b$i',
                              name: 'صنف رقم $i',
                              retailPrice: 20,
                              offerPrice: 15,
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

      // The inspector tab is a lazy ListView: scroll the target into view.
      Future<void> reveal(Finder f) async {
        if (f.evaluate().isEmpty) {
          final scrollable = find
              .descendant(
                of: find.byKey(const ValueKey('studio-tab-body-0')),
                matching: find.byType(Scrollable),
              )
              .first;
          tester
              .state<ScrollableState>(scrollable)
              .position
              .jumpTo(0);
          await settle(1);
          if (f.evaluate().isEmpty) {
            await tester.scrollUntilVisible(f, 120, scrollable: scrollable);
          }
        }
        await tester.ensureVisible(f);
        await settle(2);
      }

      Future<void> tapKey(String key) async {
        final f = find.byKey(Key(key));
        if (find.byKey(const ValueKey('studio-tab-body-0')).evaluate().isEmpty) {
          await tester.ensureVisible(f);
        } else {
          await reveal(f);
        }
        await settle(2);
        await tester.tap(f);
        await settle(3);
      }

      Rect card(int i) => tester.getRect(find.text('صنف رقم $i').first);
      Rect keyRect(String key) => tester.getRect(find.byKey(ValueKey(key)));

      await tester.tap(find.text('open'));
      await settle();
      if (find.byKey(const Key('last-row-align')).evaluate().isEmpty) {
        await tester.tap(find.byTooltip('الصفحة التالية').first);
        await settle(5);
      }
      expect(find.text('+ بوستر جاهز (أسعار فقط)'), findsWidgets);
      // Turning on the safe area makes the page a framed page (zero insets).
      await reveal(find.text('صور التصميم والخلفيات'));
      await tester.tap(find.text('صور التصميم والخلفيات'));
      await settle(5);
      await tapKey('frame-adjust-safe');
      final page = keyRect('page-safe-area');

      // 8 cards in 3 columns: the 2 cards of the last row are centred.
      final lastRowCenter = (card(6).center.dx + card(7).center.dx) / 2;
      expect(lastRowCenter, closeTo(page.center.dx, 3));
      expect(card(6).width, closeTo(card(0).width, 1));

      await tapKey('last-row-start');
      expect(
        (card(6).center.dx + card(7).center.dx) / 2,
        greaterThan(page.center.dx + 40),
      );
      await tapKey('last-row-center');

      // Select card 0 (top-right in RTL) and drag its ✥ handle.
      await tester.tap(find.text('صنف رقم 0').first, warnIfMissed: false);
      await settle(3);
      final handle = find.byWidgetPredicate((w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('card-move-'));
      expect(handle, findsOneWidget);
      final before = card(0);
      final gesture = await tester.startGesture(tester.getCenter(handle));
      await gesture.moveBy(const Offset(-30, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(-30, 0));
      await tester.pump();
      expect(card(0).center.dx, lessThan(before.center.dx - 20));
      // Bring its centre within a few px of the page centre: it snaps.
      await gesture.moveBy(Offset(page.center.dx - card(0).center.dx + 3, 0));
      await tester.pump();
      expect(find.byKey(const ValueKey('card-snap-guides')), findsOneWidget);
      expect(card(0).center.dx, closeTo(page.center.dx, 1));
      await gesture.up();
      await settle(3);
      expect(find.byKey(const ValueKey('card-snap-guides')), findsNothing);
      expect(card(0).center.dx, closeTo(page.center.dx, 1));

      Future<void> ctrl(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await settle(3);
      }

      // The whole multi-step drag is a single undo step.
      await ctrl(LogicalKeyboardKey.keyZ);
      expect(card(0).center.dx, closeTo(before.center.dx, 1));
      await ctrl(LogicalKeyboardKey.keyY);
      expect(card(0).center.dx, closeTo(page.center.dx, 1));

      // A safe-area guide drag only moves the overlay until release, then
      // the grid reflows once.
      final topGuide = find.byKey(const Key('safe-guide-top'));
      final cardTop = card(3).top;
      final g2 = await tester.startGesture(tester.getCenter(topGuide));
      await g2.moveBy(const Offset(0, 20));
      await tester.pump();
      await g2.moveBy(const Offset(0, 20));
      await tester.pump();
      expect(card(3).top, closeTo(cardTop, 0.5));
      expect(find.textContaining('حد علوي'), findsWidgets);
      await g2.up();
      await settle(3);
      expect(keyRect('page-safe-area').top, greaterThan(page.top + 30));
      await ctrl(LogicalKeyboardKey.keyZ);
      expect(keyRect('page-safe-area').top, closeTo(page.top, 1));

      // Arrow keys nudge the selected card (Shift = bigger step).
      final x0 = card(0).center.dx;
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await settle(2);
      expect(card(0).center.dx, greaterThan(x0 + 3));
      final y0 = card(0).center.dy;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(2);
      expect(card(0).center.dy, greaterThan(y0));

      // «توسيط أفقي بالصفحة» in the edit tab.
      await tapKey('card-center-h');
      expect(card(0).center.dx, closeTo(page.center.dx, 1));

      // Save & exit.
      await tester.tap(find.byTooltip('رجوع').first);
      await settle(3);
      await tester.tap(find.byKey(const Key('studio-exit-save')));
      await settle(15);
      final row = repo.rows.values.single;
      final state = Map<String, dynamic>.from(row['state_json'] as Map);
      expect(jsonEncode(state), contains('"cardOffsetY"'));
      // Add two design banners (top + bottom) to the framed page, as the
      // upload / paste buttons would store them.
      final banner = img.Image(width: 600, height: 200);
      img.fill(banner, color: img.ColorRgb8(20, 120, 60));
      final png = base64Encode(img.encodePng(banner));
      final overrides = (state['studio'] as Map)['pageOverrides'] as Map;
      final framed = overrides.values
          .firstWhere((o) => o is Map && o['frame'] is Map) as Map;
      final h = _pageAspect / 3;
      (framed['frame'] as Map)
        ..['designBackgroundLayers'] = [
          {
            'id': 'top',
            'imageB64': png,
            'x': 0,
            'y': 0,
            'width': 1,
            'height': h,
            'naturalAspectRatio': 3,
            'lockAspectRatio': true,
            'fit': 'contain',
            'opacity': 1,
          },
          {
            'id': 'bottom',
            'imageB64': png,
            'x': 0,
            'y': 1 - h,
            'width': 1,
            'height': h,
            'naturalAspectRatio': 3,
            'lockAspectRatio': true,
            'fit': 'contain',
            'opacity': 1,
          },
        ]
        ..['pageBaseColor'] = 0xFF1B5E20;
      row['state_json'] = state;

      await tester.tap(find.text('resume'));
      await settle(25);
      if (find.byKey(const ValueKey('page-base-color')).evaluate().isEmpty) {
        await tester.tap(find.byTooltip('الصفحة التالية').first);
        await settle(5);
      }
      final pageBox = keyRect('page-base-color');
      final top = keyRect('design-layer-top');
      final bottom = keyRect('design-layer-bottom');
      expect(top.width, closeTo(pageBox.width, 1));
      expect(top.width / top.height, closeTo(3, 0.05)); // not stretched
      expect(top.top, closeTo(pageBox.top, 1));
      expect(bottom.bottom, closeTo(pageBox.bottom, 1));
      // Card offsets survived save / resume.
      expect(card(0).center.dx, closeTo(page.center.dx, 2));

      // Select the bottom banner from the list and move / resize it.
      await tapKey('design-layer-row-1');
      expect(find.byKey(const ValueKey('design-layer-box')), findsOneWidget);
      await tester.drag(
        find.byKey(const ValueKey('design-layer-box')),
        const Offset(0, -120),
      );
      await settle(3);
      final moved = keyRect('design-layer-bottom');
      expect(moved.top, lessThan(bottom.top - 60));
      expect(moved.height, closeTo(bottom.height, 1));

      await tester.drag(
        find.byKey(const ValueKey('design-handle-11')),
        const Offset(-150, 0),
      );
      await settle(3);
      final resized = keyRect('design-layer-bottom');
      expect(resized.width, lessThan(moved.width - 80));
      expect(resized.width / resized.height, closeTo(3, 0.05));

      // Snap preset back to the bottom, then undo restores the resize.
      await tapKey('design-preset-bottom');
      final snapped = keyRect('design-layer-bottom');
      expect(snapped.bottom, closeTo(pageBox.bottom, 1));
      expect(snapped.width, closeTo(pageBox.width, 1));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(3);
      expect(keyRect('design-layer-bottom').width,
          closeTo(resized.width, 1));

      // «تخصيص درجة اللون»: hex code + apply; no EyeDropper here → hint.
      Color baseColor() => tester
          .widget<ColoredBox>(find.byKey(const ValueKey('page-base-color')))
          .color;
      await tapKey('page-base-custom');
      expect(find.byKey(const Key('color-picker')), findsOneWidget);
      await tester.tap(find.byKey(const Key('color-eyedropper')));
      await settle(2);
      expect(find.byKey(const Key('color-eyedropper-hint')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('color-hex')), '#0F6A43');
      await settle(2);
      expect(
        tester
            .widget<Container>(find.byKey(const Key('color-after')))
            .decoration,
        isA<BoxDecoration>().having(
            (d) => d.color?.toARGB32(), 'color', 0xFF0F6A43),
      );
      await tester.tap(find.byKey(const Key('color-apply')));
      await settle(3);
      expect(find.byKey(const Key('color-picker')), findsNothing);
      expect(baseColor().toARGB32(), 0xFF0F6A43);

      // Recent swatch, square drag → new colour; «إلغاء» keeps the page.
      await tapKey('page-base-custom');
      expect(find.byKey(const Key('color-recent-0')), findsOneWidget);
      await tester.drag(
          find.byKey(const Key('color-square')), const Offset(-80, -40));
      await settle(2);
      final hex = tester
          .widget<TextField>(find.byKey(const Key('color-hex')))
          .controller!
          .text;
      expect(hex, isNot('#0F6A43'));
      await tester.tap(find.byKey(const Key('color-cancel')));
      await settle(3);
      expect(baseColor().toARGB32(), 0xFF0F6A43);
    });
  });
}
