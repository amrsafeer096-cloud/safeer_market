import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/data/magazine_project_store.dart';
import 'package:safeer_market/features/admin/data/promo_free_layers.dart';
import 'package:safeer_market/features/admin/data/promo_magazine_studio_models.dart';
import 'package:safeer_market/features/admin/data/promo_page_frame_models.dart';
import 'package:safeer_market/features/admin/data/promo_program_service.dart';
import 'package:safeer_market/features/admin/presentation/widgets/magazine_program_sources.dart';
import 'package:safeer_market/features/admin/presentation/widgets/promotional_magazine_generator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_magazine_projects.dart';

void main() {
  group('models', () {
    test('price tag style: defaults stay out of JSON, values round trip', () {
      expect(PromoPriceTagStyle.none.toJson(), isEmpty);
      expect(PromoPriceTagStyle.fromJson(const {}), isNull);
      const style = PromoPriceTagStyle(
        offerColor: Color(0xFF4E2A12),
        oldColor: Color(0xFF111827),
        strikeColor: Color(0xFFD4A017),
        bgColor: Color(0xFFFFFFFF),
        outlineColor: Color(0xFF000000),
        outlineWidth: 2,
        offerSize: 1.4,
        fontWeight: 600,
        gap: -4,
        layout: PromoPriceTagLayout.horizontal,
        rotation: -12,
        hideOld: true,
      );
      final copy = PromoPriceTagStyle.fromJson(
        jsonDecode(jsonEncode(style.toJson())),
      )!;
      expect(copy.toJson(), style.toJson());
      expect(style.toJson()['offerTextColor'], 0xFF4E2A12);
      expect(style.toJson()['layoutDirection'], 'horizontal');
      expect(style.toJson()['showOldPrice'], isFalse);
      // Out-of-range values are clamped.
      final wild = PromoPriceTagStyle.fromJson(const {
        'priceGap': 99,
        'rotationDegrees': 400,
        'textOutlineWidth': 9,
        'textOutlineColor': 0xFF000000,
      })!;
      expect(wild.gap, PromoPriceTagStyle.maxGap);
      expect(wild.rotation, 180);
      expect(wild.outlineWidth, 4);
    });

    test('card override, stamp layer and page frame keep the new fields', () {
      const o = PromoItemOverride(
        priceScale: 2.4,
        priceTag: PromoPriceTagStyle(offerColor: Color(0xFFFFFFFF)),
      );
      final o2 = PromoItemOverride.fromJson(
        jsonDecode(jsonEncode(o.toJson())) as Map<String, dynamic>,
      );
      expect(o2.priceScale, 2.4);
      expect(o2.priceTag?.offerColor, const Color(0xFFFFFFFF));
      expect(const PromoItemOverride().toJson().containsKey('priceTagStyle'),
          isFalse);
      // «إخفاء إطار الكارت»: tri-state, absent in old drafts.
      for (final v in [true, false]) {
        final f = PromoItemOverride.fromJson(
          jsonDecode(jsonEncode(PromoItemOverride(showCardFrame: v).toJson()))
              as Map<String, dynamic>,
        );
        expect(f.showCardFrame, v);
      }
      expect(PromoItemOverride.fromJson(const {}).showCardFrame, isNull);
      // «×» on a merged card's app photo: hidden member ids, [] by default.
      final hiddenArt = PromoItemOverride.fromJson(jsonDecode(jsonEncode(
        const PromoItemOverride(hiddenVariantIds: ['m2']).toJson(),
      )) as Map<String, dynamic>);
      expect(hiddenArt.hiddenVariantIds, ['m2']);
      expect(PromoItemOverride.fromJson(const {}).hiddenVariantIds, isEmpty);
      expect(
        const PromoItemOverride(showCardFrame: false)
            .copyWith(clearShowCardFrame: true)
            .showCardFrame,
        isNull,
      );

      const layer = PromoFreeLayer(
        id: 'L1',
        kind: PromoLayerKind.price,
        price: 10,
        linkedProductId: 'p1',
        transferred: true,
        tagStyle: PromoPriceTagStyle(gap: 8),
      );
      final l2 = PromoFreeLayer.fromJson(
        jsonDecode(jsonEncode(layer.toJson())) as Map<String, dynamic>,
      )!;
      expect(l2.transferred, isTrue);
      expect(l2.tagStyle.gap, 8);
      expect(layer.copyWith(clearLink: true).transferred, isFalse);

      final frame = PromoPageFrame(
        contentBgColor: const Color(0xFFF5E6D3),
        contentBgImage: Uint8List.fromList([1, 2, 3]),
        contentBgFit: PromoContentBgFit.tile,
        contentBgOpacity: 0.6,
      );
      final json = frame.toJson();
      // «…B64» keys go through the magazine asset upload on save.
      expect(json.keys, contains('contentAreaBgImageB64'));
      final f2 = PromoPageFrame.fromJson(
        jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
      );
      expect(f2.contentBgColor, const Color(0xFFF5E6D3));
      expect(f2.contentBgImage, [1, 2, 3]);
      expect(f2.contentBgFit, PromoContentBgFit.tile);
      expect(f2.contentBgOpacity, 0.6);
      expect(f2.isEmpty, isFalse);
      // Old projects: no content background.
      final old = PromoPageFrame.fromJson(const {});
      expect(old.hasContentBg, isFalse);
      expect(old.contentBgFit, PromoContentBgFit.cover);
      expect(old.contentBgOpacity, 1);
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

    testWidgets('content background, poster transfer, stamp & card batch styling',
        (tester) async {
      tester.view.physicalSize = const Size(1600, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      String? clipboard;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text'] as String?;
          }
          if (call.method == 'Clipboard.getData') {
            return {'text': clipboard};
          }
          return null;
        },
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));

      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () => showPromotionalMagazineGenerator(
                context,
                products: const [],
                programs: [
                  MagazineProgramSource(
                    id: 'a',
                    description: 'عروض',
                    pageCount: 3,
                    pageNames: const {1: 'ديلينت', 2: 'بوستر', 3: 'ألبان'},
                    lines: [
                      for (final (page, count) in const [(1, 6), (2, 4), (3, 5)])
                        for (var i = 0; i < count; i++)
                          PromoProgramLine(
                            barcode: 'a-$page-$i',
                            name: 'صنف a-$page-$i',
                            retailPrice: 20,
                            offerPrice: 15,
                            pageNumber: page,
                          ),
                    ],
                  ),
                ],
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

      Future<void> reveal(Finder f) async {
        if (f.evaluate().isEmpty) {
          final scrollable = find
              .descendant(
                of: find.byWidgetPredicate((w) =>
                    w.key is ValueKey<String> &&
                    (w.key! as ValueKey<String>)
                        .value
                        .startsWith('studio-tab-body-')),
                matching: find.byType(Scrollable),
              )
              .first;
          for (var i = 0; i < 40 && f.evaluate().isEmpty; i++) {
            final pos = tester.state<ScrollableState>(scrollable).position;
            if (pos.pixels <= pos.minScrollExtent) break;
            await tester.drag(scrollable, const Offset(0, 300));
            await settle(1);
          }
          if (f.evaluate().isEmpty) {
            await tester.scrollUntilVisible(f, 150, scrollable: scrollable);
          }
        }
        await tester.ensureVisible(f);
        await settle(2);
      }

      Future<void> tapKey(String key) async {
        final f = find.byKey(Key(key));
        await reveal(f);
        await tester.tap(f);
        await settle(3);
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

      Future<void> page(int i) async {
        await tester.tap(find.byKey(Key('studio-page-row-$i')));
        await settle(4);
      }

      await tester.tap(find.text('open'));
      await settle(20);
      expect(tester.takeException(), isNull);

      // ── «خلفية منطقة الأصناف» on page 2 ──
      await page(1);
      final hit = tester.getRect(find.byKey(const Key('content-bg-hit')).first);
      await tester.tapAt(Offset(hit.center.dx, hit.bottom - 20));
      await settle(3);
      expect(find.byKey(const Key('content-bg-selected')), findsOneWidget);
      expect(
        find.text('تم تحديد خلفية منطقة الأصناف — اضغط Ctrl+V للصق صورة أو لون'),
        findsOneWidget,
      );
      clipboard = '#F5E6D3';
      await ctrl(LogicalKeyboardKey.keyV);
      final bg = find.byKey(const ValueKey('content-area-bg'));
      expect(bg, findsOneWidget);
      expect(
        tester
            .widget<ColoredBox>(
                find.descendant(of: bg, matching: find.byType(ColoredBox)))
            .color,
        const Color(0xFFF5E6D3),
      );
      // The middle band is coloured flush down to the footer: no «صفحة X من Y»
      // strip in between (the band also runs up under the section pill).
      final band = tester.getRect(bg);
      final middle = tester.getRect(find.byKey(const Key('content-bg-hit')).first);
      expect(band.top, lessThanOrEqualTo(middle.top + 0.5));
      expect(band.bottom, closeTo(middle.bottom, 0.5));
      expect(find.textContaining(RegExp(r'صفحة \d+ من \d+')), findsNothing);
      clipboard = null;
      await tapKey('content-bg-copy-color');
      expect(clipboard, '#F5E6D3');
      await tapKey('content-bg-apply-all');
      var studio = await saved();
      final framed = [
        for (final o in (studio['pageOverrides'] as Map).values)
          if (jsonEncode(o).contains('"contentAreaBgColor":${0xFFF5E6D3}')) o,
      ];
      expect(framed, hasLength(3));
      final saved0 = repo.rows.values.single['state_json'] as Map;
      expect((saved0['studio'] as Map)['showPageNumberOnCanvas'], isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(2);
      expect(find.byKey(const Key('content-bg-selected')), findsNothing);

      // ── «سحب الأسعار من صفحة أصناف» onto page 2 ──
      await tester.tap(find.byKey(const Key('studio-tab-2')));
      await settle(3);
      await reveal(find.byKey(const Key('stamp-page-search')));
      expect(find.byKey(const Key('stamp-page-0')), findsOneWidget);
      expect(find.byKey(const Key('stamp-page-2')), findsOneWidget);
      await tester.enterText(find.byKey(const Key('stamp-page-search')), 'ص ١');
      await settle(2);
      expect(find.byKey(const Key('stamp-page-0')), findsOneWidget);
      expect(find.byKey(const Key('stamp-page-2')), findsNothing);
      await tester.enterText(
          find.byKey(const Key('stamp-page-search')), 'a-3-4');
      await settle(2);
      expect(find.byKey(const Key('stamp-page-0')), findsNothing);
      expect(find.byKey(const Key('stamp-page-2')), findsOneWidget);
      await tester.enterText(
          find.byKey(const Key('stamp-page-search')), 'ديلينت');
      await settle(2);
      expect(find.textContaining('ص 1 • ديلينت (6 أصناف)'), findsOneWidget);
      await tapKey('stamp-page-0');
      expect(find.byKey(const Key('stamp-transfer-toggle')), findsOneWidget);
      await tapKey('stamp-check-all');
      await tapKey('stamp-drop-checked');
      expect(find.byKey(const Key('page-all-moved-0')), findsOneWidget);
      studio = await saved();
      final layers = ((studio['pageLayers'] as Map)['1'] as List)
          .cast<Map<dynamic, dynamic>>();
      expect(layers, hasLength(6));
      expect(layers.every((l) => l['transferredFromSource'] == true), isTrue);

      // One undo removes the whole batch; redo brings it back.
      await ctrl(LogicalKeyboardKey.keyZ);
      expect(find.byKey(const Key('page-all-moved-0')), findsNothing);
      await ctrl(LogicalKeyboardKey.keyY);
      expect(find.byKey(const Key('page-all-moved-0')), findsOneWidget);

      // «تحديد كل الأسعار في الصفحة»: one style edit updates all 6 stamps.
      final stamps = find.byWidgetPredicate((w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('free-layer-'));
      expect(stamps, findsNWidgets(6));
      await tester.tap(stamps.at(0));
      await settle(3);
      expect(find.byKey(const Key('stamp-batch-badge')), findsNothing);
      await tapKey('stamp-select-all');
      await reveal(find.byKey(const Key('stamp-batch-badge')));
      expect(find.textContaining('محدد 6 أسعار'), findsOneWidget);
      await tapKey('stamp-tag-offer-color-${0xFFFFFFFF}');
      await tapKey('stamp-tag-layout-horizontal');
      studio = await saved();
      final styled = ((studio['pageLayers'] as Map)['1'] as List)
          .cast<Map<dynamic, dynamic>>();
      for (final l in styled) {
        expect((l['priceTagStyle'] as Map)['offerTextColor'], 0xFFFFFFFF);
        expect((l['priceTagStyle'] as Map)['layoutDirection'], 'horizontal');
      }

      // Click one stamp, Ctrl+click another: 2 selected.
      await tester.tap(stamps.at(0));
      await settle(3);
      expect(find.byKey(const Key('stamp-batch-badge')), findsNothing);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.tap(stamps.at(5));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(3);
      await reveal(find.textContaining('محدد 2 أسعار'));

      // Multi-drag moves both, one undo step.
      double xOf(int k) => tester.getCenter(stamps.at(k)).dx;
      final x0 = xOf(0), x5 = xOf(5), x2 = xOf(2);
      await tester.drag(stamps.at(0), const Offset(-80, 0));
      await settle(3);
      expect(xOf(0), lessThan(x0 - 30));
      expect(xOf(5), lessThan(x5 - 30));
      expect(xOf(2), closeTo(x2, 0.5));
      await ctrl(LogicalKeyboardKey.keyZ);
      expect(xOf(0), closeTo(x0, 0.5));
      expect(xOf(5), closeTo(x5, 0.5));

      // «إرجاع الصنف لصفحته الأصلية» un-hides the source page.
      await tester.tap(stamps.at(2));
      await settle(3);
      await tapKey('stamp-restore');
      expect(find.byKey(const Key('page-all-moved-0')), findsNothing);
      // Deleting a stamp also restores its item (derived, no extra state).
      await ctrl(LogicalKeyboardKey.keyZ);
      expect(find.byKey(const Key('page-all-moved-0')), findsOneWidget);
      await tester.tap(stamps.at(3));
      await settle(3);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await settle(3);
      expect(find.byKey(const Key('page-all-moved-0')), findsNothing);

      // ── Card batch edit on page 3 ──
      Future<void> selectCards() async {
        await page(2);
        await tester.tap(find.text('صنف a-3-0').first, warnIfMissed: false);
        await settle(3);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        for (final k in [1, 2, 3]) {
          await tester.tap(find.text('صنف a-3-$k').first, warnIfMissed: false);
          await tester.pump(const Duration(milliseconds: 500));
        }
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await settle(3);
      }

      await selectCards();
      await reveal(find.byKey(const Key('card-batch-badge')));
      expect(find.text('محدد 4 أصناف — التعديلات تُطبّق على الجميع'),
          findsOneWidget);
      await reveal(find.text('3. شارة السعر والوزن'));
      await tester.tap(find.text('3. شارة السعر والوزن'));
      await settle(3);
      await tapKey('card-tag-preset-circular');
      await tapKey('card-tag-weight-600');
      studio = await saved();
      Map<dynamic, dynamic> ov(String id) =>
          (studio['itemOverrides'] as Map)[id] as Map? ?? const {};
      for (final k in [0, 1, 2, 3]) {
        expect(ov('a-3-$k')['priceBadgeStyle'], 'circular');
        expect((ov('a-3-$k')['priceTagStyle'] as Map)['fontWeight'], 600);
      }
      expect(ov('a-3-4')['priceBadgeStyle'], isNull);
      // Each batch edit is one undo step for every selected card.
      await ctrl(LogicalKeyboardKey.keyZ);
      await ctrl(LogicalKeyboardKey.keyZ);
      studio = await saved();
      for (final k in [0, 1, 2, 3]) {
        expect(ov('a-3-$k')['priceBadgeStyle'], isNull);
      }

      // Weight badge follows the selection too.
      await selectCards();
      await reveal(find.text('شارة الوزن وتسعير الوزن'));
      await tester.tap(find.text('شارة الوزن وتسعير الوزن'));
      await settle(3);
      await tapKey('card-show-weight');
      studio = await saved();
      final shown = {for (final k in [0, 1, 2, 3]) ov('a-3-$k')['showWeightBadge']};
      expect(shown, hasLength(1));
      expect(shown.single, isA<bool>());
      expect(ov('a-3-4')['showWeightBadge'], isNull);

      // «إخفاء إطار الكارت»: all selected cards, one undo step.
      int framelessBoxes() => find
          .byWidgetPredicate((w) =>
              w is DecoratedBox &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).color == Colors.transparent &&
              (w.decoration as BoxDecoration).border == null &&
              ((w.decoration as BoxDecoration).boxShadow?.isEmpty ?? true) &&
              (w.decoration as BoxDecoration).borderRadius != null)
          .evaluate()
          .length;
      final framedCount = framelessBoxes();
      await selectCards();
      await tapKey('card-hide-frame');
      await tapKey('card-title-white');
      studio = await saved();
      for (final k in [0, 1, 2, 3]) {
        expect(ov('a-3-$k')['showCardFrameOverride'], isFalse);
        expect(ov('a-3-$k')['titleColor'], 0xFFFFFFFF);
      }
      expect(ov('a-3-4')['showCardFrameOverride'], isNull);
      // Unselected frameless cards print no fill, border or shadow.
      await tester.tap(find.text('صنف a-3-4').first, warnIfMissed: false);
      await settle(3);
      expect(framelessBoxes(), greaterThanOrEqualTo(framedCount + 4));
      await ctrl(LogicalKeyboardKey.keyZ);
      await ctrl(LogicalKeyboardKey.keyZ);
      studio = await saved();
      for (final k in [0, 1, 2, 3]) {
        expect(ov('a-3-$k')['showCardFrameOverride'], isNull);
      }

      // Double-click «بيانات وتعديل الكارت» has the same switch.
      await page(2);
      final card = find.text('صنف a-3-4').first;
      await tester.tap(card, warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 450)),
      );
      await tester.tap(card, warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tap(card, warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('quick-card-editor')), findsOneWidget);
      // Single card: its one photo opens the lightbox but has no «×».
      expect(find.byKey(const Key('quick-app-remove-a-3-4')), findsNothing);
      await tester.tap(find.byKey(const Key('quick-app-thumb-a-3-4')));
      await settle(3);
      expect(find.byKey(const Key('image-lightbox')), findsOneWidget);
      expect(find.byKey(const Key('lightbox-use-only')), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(4);
      expect(find.byKey(const Key('image-lightbox')), findsNothing);
      expect(find.byKey(const Key('quick-card-editor')), findsOneWidget);
      await tester.tap(find.byKey(const Key('quick-hide-frame')));
      await settle(2);
      expect(
        tester
            .widget<SwitchListTile>(find.byKey(const Key('quick-hide-frame')))
            .value,
        isTrue,
      );
      await tester.tap(find.byKey(const Key('quick-done')));
      await settle(4);
      studio = await saved();
      expect(ov('a-3-4')['showCardFrameOverride'], isFalse);
      expect(tester.takeException(), isNull);
    });
  });
}
