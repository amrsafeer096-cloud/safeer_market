import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/data/magazine_project_store.dart';
import 'package:safeer_market/features/admin/data/promo_magazine_studio_models.dart';
import 'package:safeer_market/features/admin/data/promo_program_service.dart';
import 'package:safeer_market/features/admin/presentation/widgets/magazine_program_sources.dart';
import 'package:safeer_market/features/admin/presentation/widgets/promotional_magazine_generator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/memory_magazine_projects.dart';

const _png1x1 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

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
  late MemoryMagazineProjects repo;
  setUp(() {
    repo = MemoryMagazineProjects();
    MagazineProjectRepository.debugOverride = repo;
  });
  tearDown(() => MagazineProjectRepository.debugOverride = null);

  testWidgets('studio keeps program pages 1:1 with a clean two-panel layout',
      (tester) async {
    // A legacy per-magazine override must not leak into a new project.
    SharedPreferences.setMockInitialValues({
      'promo_magazine.item_overrides_v1': jsonEncode({
        'a-1-2': {
          'customImagesB64': ['data:image/png;base64,$_png1x1'],
        },
      }),
    });
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    late BuildContext home;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) {
          home = context;
          return Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => showPromotionalMagazineGenerator(
                  context,
                  products: const [],
                  programs: [
                    _program('a', 1715, 'عروض الحلواني', {1: 12, 2: 8},
                        {1: 'حلواني', 2: 'أطياب'}),
                    _program('b', 1716, 'عروض الألبان', {1: 15},
                        {1: 'ألبان'}),
                  ],
                ),
                child: const Text('open'),
              ),
            ),
          );
        },
      ),
    ));
    Future<void> settle([int frames = 20]) async {
      for (var i = 0; i < frames; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    // No saved projects yet → straight into a new magazine.
    await tester.tap(find.text('open'));
    await settle();
    expect(find.byKey(const Key('magazine-launcher')), findsNothing);
    expect(find.byKey(const Key('studio-project-bar')), findsOneWidget);
    expect(find.text('مشروع جديد — لم يُحفظ بعد'), findsOneWidget);
    expect(find.byKey(const ValueKey('card-custom-art-a-1-2')), findsNothing);

    // Save, leave, attach a stored photo to card a-1-0, resume.
    await tester.tap(find.byKey(const Key('project-save')));
    await settle(5);
    expect(repo.rows, hasLength(1));
    expect(find.textContaining('تم الحفظ ✓'), findsOneWidget);
    final projectId = repo.rows.keys.single;
    expect(repo.rows[projectId]!['program_ids'], ['a', 'b']);
    expect(repo.rows[projectId]!['total_pages'], 3);
    await tester.tap(find.byTooltip('رجوع').first);
    await settle(15);
    expect(find.byKey(const Key('studio-exit-dialog')), findsNothing);
    expect(find.byKey(const Key('studio-project-bar')), findsNothing);

    repo.assets['$projectId/art.png'] = base64Decode(_png1x1);
    final studioState =
        repo.rows[projectId]!['state_json']['studio'] as Map<String, dynamic>;
    (studioState['itemOverrides'] as Map)['a-1-0'] = {
      'customImagesB64': ['asset:$projectId/art.png'],
    };
    unawaited(openMagazineProject(home, projectId));
    await settle();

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
    // Stored boxes: deleting a card leaves the others exactly where they were.
    Rect box(String id) =>
        tester.getRect(find.byKey(ValueKey('flyer-card-$id')));
    final beforeDelete = {for (var i = 1; i < 12; i++) i: box('a-1-$i')};
    await tester.tap(find.text('صنف a-1-0').first, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await settle(4);
    expect(find.byKey(const ValueKey('flyer-card-a-1-0')), findsNothing);
    for (var i = 1; i < 12; i++) {
      final now = box('a-1-$i');
      expect(now.left, closeTo(beforeDelete[i]!.left, 0.5), reason: 'a-1-$i');
      expect(now.top, closeTo(beforeDelete[i]!.top, 0.5), reason: 'a-1-$i');
      expect(now.width, closeTo(beforeDelete[i]!.width, 0.5));
      expect(now.height, closeTo(beforeDelete[i]!.height, 0.5));
    }
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(3);
    expect(find.textContaining('أنواع'), findsNothing);
    await tester.tap(find.byKey(const Key('studio-tab-1')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('studio-split-two')), findsOneWidget);
    await tester.tap(find.descendant(
      of: find.byKey(const Key('studio-items-list')),
      matching: find.text('صنف a-1-0'),
    ));
    await tester.pump(const Duration(milliseconds: 300));

    // «التحرير» shows the card editor in accordions.
    await tester.tap(find.byKey(const Key('studio-tab-2')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('card-hide-frame')), findsOneWidget);
    expect(find.byKey(const Key('card-image-box')), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('1. الاسم والوصف'),
      150,
      scrollable: find
          .descendant(
            of: find.byKey(const ValueKey('studio-tab-body-2')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('1. الاسم والوصف'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Merged card: select two items, merge, open every editor section.
    Future<void> reveal(Finder target, {double delta = 150}) async {
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      final body = find.byWidgetPredicate((w) {
        final key = w.key;
        return key is ValueKey && '${key.value}'.startsWith('studio-tab-body-');
      });
      if (target.evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          target,
          delta,
          scrollable: find
              .descendant(of: body, matching: find.byType(Scrollable))
              .first,
        );
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 200));
        }
      }
      await tester.ensureVisible(target);
      await tester.pump();
    }

    await tester.tap(find.byKey(const Key('studio-tab-1')));
    await tester.pump(const Duration(milliseconds: 300));
    final checks = find.descendant(
      of: find.byKey(const Key('studio-items-list')),
      matching: find.byType(Checkbox),
    );
    await tester.tap(checks.at(1));
    await tester.pump();
    await tester.tap(find.byKey(const Key('studio-merge-selected')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.descendant(
      of: find.byKey(const Key('studio-items-list')),
      matching: find.text('صنف a-1-1'),
    ));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const Key('studio-tab-2')));
    await tester.pump(const Duration(milliseconds: 300));
    for (final title in const [
      '2. الصورة والدمج',
      '3. شارة السعر والوزن',
      'شارة الوزن وتسعير الوزن',
      '4. حجم الكارت',
      'خيارات متقدمة (الأصناف المحددة)',
    ]) {
      await reveal(find.text(title));
      await tester.tap(find.text(title));
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(find.byType(ErrorWidget), findsNothing);
    expect(tester.takeException(), isNull);

    // The user photo replaces the merged art and its placeholders.
    expect(find.byKey(const ValueKey('card-custom-art-a-1-0')), findsWidgets);
    expect(find.byKey(const ValueKey('card-merged-art-a-1-0')), findsNothing);
    final restore = find.byKey(const Key('card-restore-app-images'));
    await reveal(restore, delta: -150);
    await tester.tap(restore);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('card-custom-art-a-1-0')), findsNothing);
    expect(find.byKey(const ValueKey('card-merged-art-a-1-0')), findsWidgets);
    expect(find.byKey(const Key('card-restore-app-images')), findsNothing);

    // «×» on one app photo of the merged card: the other fills the card.
    Future<void> tapKey(String key) async {
      final f = find.byKey(Key(key));
      await reveal(f, delta: -150);
      await tester.tap(f);
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> undo() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump(const Duration(milliseconds: 300));
    }

    // The sidebar may be scrolled: look past the viewport.
    Finder k(String key) => find.byKey(Key(key), skipOffstage: false);
    Finder t(String text) => find.text(text, skipOffstage: false);
    final mergedArt =
        find.byKey(const ValueKey('card-merged-art-a-1-0'), skipOffstage: false);

    expect(k('card-app-thumb-a-1-1'), findsOneWidget);
    await tapKey('card-app-remove-a-1-1');
    expect(find.byKey(const Key('image-lightbox')), findsNothing);
    expect(k('card-app-thumb-a-1-1'), findsNothing);
    expect(mergedArt, findsNothing);
    expect(t('صور التطبيق (1)'), findsOneWidget);
    // The last photo cannot be removed; the merge itself is untouched.
    expect(k('card-app-remove-a-1-0'), findsNothing);
    expect(k('card-restore-hidden-app'), findsOneWidget);
    await undo();
    expect(mergedArt, findsWidgets);
    expect(k('card-app-thumb-a-1-1'), findsOneWidget);
    await tapKey('card-app-remove-a-1-1');
    await tapKey('card-restore-hidden-app');
    expect(mergedArt, findsWidgets);
    expect(t('صور التطبيق (2)'), findsOneWidget);

    // Thumbnail → center lightbox, ‹ › / arrow keys, «استخدام هذه الصورة فقط».
    await tapKey('card-app-thumb-a-1-0');
    expect(find.byKey(const Key('image-lightbox')), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('2 / 2'), findsOneWidget);
    await tester.tap(find.byKey(const Key('lightbox-next')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('1 / 2'), findsOneWidget);
    await tester.tap(find.byKey(const Key('lightbox-prev')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const Key('lightbox-download')), findsOneWidget);
    await tester.tap(find.byKey(const Key('lightbox-use-only')));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.byKey(const Key('image-lightbox')), findsNothing);
    expect(k('card-app-thumb-a-1-0'), findsNothing);
    expect(k('card-app-thumb-a-1-1'), findsOneWidget);
    await undo();
    expect(k('card-app-thumb-a-1-0'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Card title is pre-filled and Backspace edits it.
    final title = find.byKey(const Key('card-title-field'));
    await reveal(title, delta: -150);
    expect(
      tester.widget<TextField>(title).controller!.text,
      isNotEmpty,
    );
    await tester.tap(title);
    await tester.pump();
    final before = tester.widget<TextField>(title).controller!.text;
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(tester.widget<TextField>(title).controller!.text,
        before.substring(0, before.length - 1));
    await tester.enterText(title, 'لانشون حلواني');
    await tester.pump();
    expect(tester.widget<TextField>(title).controller!.text, 'لانشون حلواني');
    expect(find.text('لانشون حلواني'), findsWidgets);

    // Weight pricing on a non-weighted card: 20 → 15 per KG.
    Finder badge(String label) => find.byWidgetPredicate((w) {
          final key = w.key;
          return key is ValueKey &&
              '${key.value}'.startsWith('weight-badge-') &&
              '${key.value}'.endsWith(label);
        });
    final pricingSwitch = find.byKey(const Key('card-weight-pricing-switch'));
    await reveal(pricingSwitch);
    await tester.tap(pricingSwitch);
    await tester.pump(const Duration(milliseconds: 300));
    final g250 = find.byKey(const ValueKey('card-weight-unit-g250'));
    await reveal(g250);
    await tester.tap(g250);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('5.00 ← 3.75'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('card-weight-unit-g500')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('10.00 ← 7.50'), findsOneWidget);
    expect(badge('500 GM'), findsWidgets);
    await reveal(find.byKey(const Key('card-weight-reset')));
    await tester.tap(find.byKey(const Key('card-weight-apply-page')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);

    // Free text layer: empty with a hint, Backspace edits, trash deletes.
    await reveal(find.byKey(const Key('layer-add-text')), delta: -150);
    await tester.tap(find.byKey(const Key('layer-add-text')));
    await tester.pump(const Duration(milliseconds: 300));
    final layerField = find.byKey(const Key('layer-text-field'));
    expect(tester.widget<TextField>(layerField).controller!.text, isEmpty);
    expect(tester.widget<TextField>(layerField).decoration!.hintText,
        'اكتب النص هنا');
    await tester.enterText(layerField, 'عرض خاص');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(tester.widget<TextField>(layerField).controller!.text, 'عرض خا');
    expect(find.byKey(const Key('layer-text-field')), findsOneWidget);
    await tester.tap(find.byTooltip('حذف (Delete)'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('layer-text-field')), findsNothing);

    // «الصفحة» tab: weight switches and the page pricing bar.
    await tester.tap(find.byKey(const Key('studio-tab-0')));
    await tester.pump(const Duration(milliseconds: 300));
    final weightsSection = find.text('شارات الأوزان وتسعير الوزن');
    await reveal(weightsSection);
    await tester.tap(weightsSection);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('studio-weight-pricing-bar')), findsOneWidget);
    await reveal(find.byKey(const Key('studio-weights-hide-all')));
    await tester.tap(find.byKey(const Key('studio-weights-hide-all')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(badge(''), findsNothing);
    await tester.tap(find.byKey(const Key('studio-weights-show-all')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(badge('500 GM'), findsWidgets);
    expect(find.byType(ErrorWidget), findsNothing);
    expect(tester.takeException(), isNull);

    // Single click on a canvas card jumps to «التحرير»; double click opens
    // the quick card editor with the photo box first.
    final card = find.text('صنف a-1-3').first;
    await tester.tap(card, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('studio-tab-body-2')), findsOneWidget);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 450)),
    );
    await tester.tap(card, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 40));
    await tester.tap(card, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('quick-card-editor')), findsOneWidget);
    expect(find.byKey(const Key('quick-image-box')), findsOneWidget);
    expect(find.byKey(const Key('quick-paste-image')), findsOneWidget);
    expect(find.text('انسخ أي صورة واضغط Ctrl+V هنا مباشرة أو اختر ملفاً من جهازك'),
        findsWidgets);
    final quickTitle = find.byKey(const Key('quick-title-field'));
    expect(tester.widget<TextField>(quickTitle).controller!.text, 'صنف a-1-3');
    await tester.ensureVisible(find.byKey(const ValueKey('quick-weight-unit-g250')));
    await tester.tap(find.byKey(const ValueKey('quick-weight-unit-g250')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('قبل 5.00 ← العرض 3.75'), findsOneWidget);
    await tester.tap(find.byKey(const Key('quick-paste-image')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('اضغط Ctrl+V مباشرة من الكيبورد للصق الصورة'), findsWidgets);
    await tester.tap(find.byKey(const Key('quick-done')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('quick-card-editor')), findsNothing);
    expect(find.byType(ErrorWidget), findsNothing);
    expect(tester.takeException(), isNull);

    // Edits are unsaved until «حفظ المشروع»; then exit and resume from the
    // «فتح في مجلة العروض» quick choice: merge, title and weights are kept.
    expect(find.text('تعديلات غير محفوظة •'), findsOneWidget);
    await tester.tap(find.byKey(const Key('project-save')));
    await settle(5);
    expect(find.textContaining('تم الحفظ ✓'), findsOneWidget);
    final saved = jsonEncode(repo.rows[projectId]!['state_json']);
    expect(saved, contains('لانشون حلواني'));
    expect(saved, contains('"mergeGroups":[["a-1-0","a-1-1"]]'));
    expect(saved, contains('"weightDisplayUnit":"g500"'));
    expect(repo.rows, hasLength(1));
    await tester.tap(find.byTooltip('رجوع').first);
    await settle(15);
    expect(find.byKey(const Key('studio-exit-dialog')), findsNothing);
    expect(find.byKey(const Key('studio-project-bar')), findsNothing);

    await tester.tap(find.text('open'));
    await settle(5);
    expect(find.byKey(const Key('magazine-program-draft-dialog')),
        findsOneWidget);
    await tester.tap(find.byKey(const Key('magazine-program-draft-resume')));
    await settle();
    expect(find.byKey(const Key('studio-project-bar')), findsOneWidget);
    expect(find.text('لانشون حلواني'), findsWidgets);
    expect(find.byKey(const ValueKey('card-merged-art-a-1-0')), findsWidgets);
    expect(badge('500 GM'), findsWidgets);
    expect(find.byKey(const Key('studio-page-row-2')), findsOneWidget);
    expect(find.byKey(const Key('studio-page-row-3')), findsNothing);
    expect(find.textContaining('تم الحفظ ✓'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Picker dialog opens with the current programs ticked.
    await tester.tap(find.byKey(const Key('magazine-program-add')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('اختيار برامج العروض'), findsNWidgets(2));
    expect(find.text('تطبيق'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('weight pricing', () {
    test('divides the 1 KG base losslessly', () {
      String p(double base, PromoWeightUnit u) =>
          promoWeightPrice(base, u).toStringAsFixed(2);
      expect(p(400, PromoWeightUnit.g500), '200.00');
      expect(p(350, PromoWeightUnit.g500), '175.00');
      expect(p(400, PromoWeightUnit.g250), '100.00');
      expect(p(350, PromoWeightUnit.g250), '87.50');
      expect(p(400, PromoWeightUnit.g125), '50.00');
      expect(p(350, PromoWeightUnit.g125), '43.75');
      expect(p(350, PromoWeightUnit.kg1), '350.00');
    });

    test('optional rounding', () {
      double r(double base, PromoPriceRounding mode) =>
          promoWeightPrice(base, PromoWeightUnit.g250, mode);
      expect(r(350, PromoPriceRounding.none), 87.5);
      expect(r(349, PromoPriceRounding.whole), 87);
      expect(r(349, PromoPriceRounding.quarter), 87.25);
      expect(r(349, PromoPriceRounding.half), 87.5);
      expect(r(349, PromoPriceRounding.ninetyFive), 87.95);
    });

    test('override JSON keeps weight badge and pricing fields', () {
      const o = PromoItemOverride(
        showWeightBadge: false,
        weightBadgeShape: PromoWeightBadgeShape.ribbon,
        weightBadgePosition: PromoWeightBadgeCorner.bottomLeft,
        weightOffsetX: 12,
        weightOffsetY: -4,
        weightBadgeScale: 1.4,
        weightDisplayUnit: PromoWeightUnit.g250,
        baseOriginalPrice: 400,
        baseOfferPrice: 350,
        weightPriceRounding: PromoPriceRounding.quarter,
      );
      final back = PromoItemOverride.fromJson(o.toJson());
      expect(back.showWeightBadge, isFalse);
      expect(back.weightBadgeShape, PromoWeightBadgeShape.ribbon);
      expect(back.weightBadgePosition, PromoWeightBadgeCorner.bottomLeft);
      expect(back.weightOffsetX, 12);
      expect(back.weightOffsetY, -4);
      expect(back.weightBadgeScale, 1.4);
      expect(back.weightDisplayUnit, PromoWeightUnit.g250);
      expect(back.baseOriginalPrice, 400);
      expect(back.baseOfferPrice, 350);
      expect(back.weightPriceRounding, PromoPriceRounding.quarter);
      final cleared = back.copyWith(clearWeightPricing: true);
      expect(cleared.weightDisplayUnit, isNull);
      expect(cleared.baseOfferPrice, isNull);
      expect(cleared.weightBadgeShape, PromoWeightBadgeShape.ribbon);
    });

    test('custom card images are kept apart from app images', () {
      final png = base64Decode(_png1x1);
      final o = PromoItemOverride(customImages: [png, png]);
      final back = PromoItemOverride.fromJson(o.toJson());
      expect(back.customImages, hasLength(2));
      expect(back.cardImages, hasLength(2));
      final legacy = PromoItemOverride(customImageBytes: png);
      expect(legacy.cardImages, hasLength(1));
      final restored = back.copyWith(customImages: const [], clearImage: true);
      expect(restored.cardImages, isEmpty);
      final dataUrl = PromoItemOverride.fromJson({
        'customImagesB64': ['data:image/png;base64,$_png1x1', 'not base64!'],
      });
      expect(dataUrl.customImages, hasLength(1));
    });
  });
}
