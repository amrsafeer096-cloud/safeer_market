import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:safeer_market/features/admin/data/promo_program_service.dart';
import 'package:safeer_market/features/admin/presentation/screens/shelf_labels_screen.dart';
import 'package:safeer_market/features/admin/presentation/widgets/magazine_program_sources.dart';
import 'package:safeer_market/features/admin/presentation/widgets/shelf_label_tag.dart';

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
  testWidgets('shelf labels load two programs and reflow presets',
      (tester) async {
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
    expect(find.text('تيكيت سفير الرسمي'), findsWidgets);
    expect(find.byKey(const Key('shelf-starburst')), findsWidgets);
    expect(find.text('OFFERS'), findsWidgets);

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

    await tester.scrollUntilVisible(
      find.byKey(const Key('shelf-burst-special')),
      180,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('shelf-settings-scroll')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(find.byKey(const Key('shelf-burst-special')));
    await tester.pump();
    expect(find.text('عرض خاص'), findsWidgets);
    await tester.tap(find.byKey(const Key('shelf-burst-hidden')));
    await tester.pump();
    expect(find.byKey(const Key('shelf-starburst')), findsNothing);
    await tester.scrollUntilVisible(
      find.byKey(const Key('shelf-burst-offers')),
      120,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('shelf-settings-scroll')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(find.byKey(const Key('shelf-burst-offers')));
    await tester.pump();
    await tester.scrollUntilVisible(
      find.byKey(const Key('shelf-text-glow')),
      120,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('shelf-settings-scroll')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(find.byKey(const Key('shelf-text-glow')));
    await tester.pump();

    for (final name in const ['promoRed', 'navy', 'minimal']) {
      await tester.scrollUntilVisible(
        find.byKey(Key('shelf-template-$name')),
        180,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('shelf-settings-scroll')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(find.byKey(Key('shelf-template-$name')));
      await tester.pump();
    }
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

  testWidgets('shelf sidebars scroll, A4 fit stays unclipped, logo renders',
      (tester) async {
    tester.view.physicalSize = const Size(1440, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final programs = {
      for (var i = 0; i < 16; i++) 'p$i': _program('p$i', 20 + i, 'قسم $i'),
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
    for (final id in programs.keys) {
      final chip = find.byKey(Key('shelf-program-$id'));
      await tester.scrollUntilVisible(
        chip,
        180,
        scrollable: find
            .descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.ensureVisible(chip);
      await tester.pump();
      await tester.tap(chip);
    }
    await tester.tap(find.byKey(const Key('shelf-program-confirm')));
    await tester.pumpAndSettle();

    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Image &&
            w.image is AssetImage &&
            (w.image as AssetImage).assetName ==
                'assets/images/logo_transparent.png',
      ),
      findsWidgets,
    );

    final fit = tester.getRect(find.byKey(const Key('shelf-a4-fit')));
    expect(fit.width / fit.height, closeTo(210 / 297, 0.02));
    expect(fit.top, greaterThanOrEqualTo(0));
    expect(fit.bottom, lessThanOrEqualTo(860));
    expect(fit.left, greaterThanOrEqualTo(0));
    expect(fit.right, lessThanOrEqualTo(1440));

    final pages = tester.state<ScrollableState>(
      find.descendant(
        of: find.byKey(const Key('shelf-pages-scroll')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(pages.position.maxScrollExtent, greaterThan(0));
    await tester.drag(
      find.byKey(const Key('shelf-pages-scroll')),
      const Offset(0, -80),
    );
    await tester.pump();
    expect(pages.position.pixels, greaterThan(0));

    final items = tester.state<ScrollableState>(
      find.descendant(
        of: find.byKey(const Key('shelf-items-scroll')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(items.position.maxScrollExtent, greaterThan(0));
    await tester.drag(
      find.byKey(const Key('shelf-items-scroll')),
      const Offset(0, -240),
    );
    await tester.pump();
    expect(items.position.pixels, greaterThan(0));

    await tester.tap(find.byKey(const Key('shelf-pages-toggle')));
    await tester.pump();
    expect(find.byKey(const Key('shelf-pages-scroll')), findsNothing);

    await tester.scrollUntilVisible(
      find.byKey(const Key('shelf-scale-logo')),
      240,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('shelf-settings-scroll')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.byKey(const Key('shelf-scale-logo')), findsOneWidget);
    expect(find.text('طباعة A4'), findsOneWidget);

    for (final template in ShelfTagTemplate.values) {
      await tester.scrollUntilVisible(
        find.byKey(Key('shelf-template-${template.name}')),
        180,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('shelf-settings-scroll')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(find.byKey(Key('shelf-template-${template.name}')));
      await tester.pump();
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Image &&
              w.image is AssetImage &&
              (w.image as AssetImage).assetName ==
                  (template == ShelfTagTemplate.signature
                      ? 'assets/images/logo_transparent.png'
                      : 'assets/images/logo.png'),
        ),
        findsWidgets,
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('compact 5x4 tag keeps logo and scaled prices inside the tag',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 189,
              height: 151,
              child: ShelfLabelTag(
                data: ShelfTagData(
                  id: '1',
                  title: 'جبنة بيضاء طازجة عرض خاص طويل',
                  offer: 27.5,
                  oldPrice: 40,
                  barcode: '622100000001',
                  imageUrl: null,
                  imageBytes: null,
                  weightLabel: '250 جم',
                  validUntil: null,
                  showImage: true,
                ),
                style: ShelfTagStyle(
                  template: ShelfTagTemplate.navy,
                  accent: Color(0xFF0F2744),
                  showOldPrice: true,
                  savings: ShelfSavingsMode.amount,
                  showLogo: true,
                  showBarcode: true,
                  showDate: false,
                  compact: true,
                  imageScale: 1.8,
                  titleScale: 1.8,
                  offerScale: 2,
                  oldPriceScale: 1.8,
                  logoScale: 2,
                  badgeScale: 1.6,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Image &&
            w.image is AssetImage &&
            (w.image as AssetImage).assetName == 'assets/images/logo.png',
      ),
      findsOneWidget,
    );
  });

  testWidgets(
      'signature ticket keeps giant price, starburst, and weight inside',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 280,
              height: 190,
              child: ShelfLabelTag(
                data: ShelfTagData(
                  id: '1',
                  title: 'نستلة حليب مكثف محلي كامل الدسم 370 جم',
                  offer: 89.95,
                  oldPrice: 110,
                  barcode: '622100000099',
                  imageUrl: null,
                  imageBytes: null,
                  weightLabel: '370 جم',
                  validUntil: null,
                  showImage: true,
                ),
                style: ShelfTagStyle(
                  template: ShelfTagTemplate.signature,
                  accent: Color(0xFFD31820),
                  showOldPrice: true,
                  savings: ShelfSavingsMode.hidden,
                  showLogo: true,
                  showBarcode: false,
                  showDate: false,
                  compact: false,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('89'), findsOneWidget);
    expect(find.text('.95'), findsOneWidget);
    expect(find.text('ج.م'), findsOneWidget);
    expect(find.text('110.00'), findsOneWidget);
    expect(find.text('OFFERS'), findsOneWidget);
    expect(find.text('370 جم'), findsOneWidget);
    expect(find.text('سفير'), findsOneWidget);
    expect(find.text('SAFEER'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Image &&
            w.image is AssetImage &&
            (w.image as AssetImage).assetName ==
                'assets/images/logo_transparent.png',
      ),
      findsOneWidget,
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 180,
              height: 120,
              child: ShelfLabelTag(
                data: ShelfTagData(
                  id: '2',
                  title: 'شيدر أصفر نيوزلاندي وزن',
                  offer: 1250,
                  oldPrice: 1499.5,
                  barcode: '1',
                  imageUrl: null,
                  imageBytes: null,
                  weightLabel: '250 جم',
                  validUntil: null,
                  showImage: true,
                ),
                style: ShelfTagStyle(
                  template: ShelfTagTemplate.signature,
                  accent: Color(0xFFD31820),
                  showOldPrice: true,
                  savings: ShelfSavingsMode.hidden,
                  showLogo: true,
                  showBarcode: true,
                  showDate: false,
                  compact: true,
                  imageScale: 1.6,
                  titleScale: 1.6,
                  offerScale: 1.8,
                  oldPriceScale: 1.5,
                  logoScale: 1.4,
                  badgeScale: 1.4,
                  burst: ShelfBurstMode.savePercent,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('1,250'), findsOneWidget);
    expect(find.text('وفّر 17%'), findsOneWidget);
    expect(find.text('250 جم'), findsOneWidget);
  });

  testWidgets('custom ticket background restores from saved preferences',
      (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
    );
    SharedPreferences.setMockInitialValues({
      'shelf_custom_ticket_bg': base64Encode(png),
      'shelf_custom_ticket_inset': 0.3,
    });

    await tester.pumpWidget(MaterialApp(
      home: ShelfLabelsScreen(
        deps: ShelfLabelsDeps(
          listPrograms: () async => const [],
          listProjects: () async => const [],
        ),
      ),
    ));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('shelf-clear-bg')), findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const Key('shelf-bg-inset')),
      180,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('shelf-settings-scroll')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.byKey(const Key('shelf-bg-inset')), findsOneWidget);
    expect(find.text('30%'), findsWidgets);

    await tester.scrollUntilVisible(
      find.byKey(const Key('shelf-clear-bg')),
      -180,
      scrollable: find
          .descendant(
            of: find.byKey(const Key('shelf-settings-scroll')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(find.byKey(const Key('shelf-clear-bg')));
    await tester.pump();
    expect(find.byKey(const Key('shelf-clear-bg')), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('shelf_custom_ticket_bg'), isNull);
  });
}
