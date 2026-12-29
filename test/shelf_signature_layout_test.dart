import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/presentation/widgets/shelf_label_layout.dart';
import 'package:safeer_market/features/admin/presentation/widgets/shelf_label_tag.dart';

const _titles = [
  'لونا كريم سوفت 50 جم عرض 2 ق + لونا كريم سوفت',
  'جليسوليد لوشن للبشرة 200 مل - للايدي و الجسم',
  'كير اند مور كريم بشرة مرطب 75 مل - استوائي / بشرة مركبة',
];

Future<void> _pump(
  WidgetTester tester,
  ShelfSheetGrid grid,
  ShelfTagStyle style,
  String title,
) async {
  const mm = 794 / shelfA4WidthMm;
  await tester.pumpWidget(
    MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Center(
          child: SizedBox(
            width: grid.tagWmm * mm,
            height: grid.tagHmm * mm,
            child: ShelfLabelTag(
              data: ShelfTagData(
                id: '1',
                title: title,
                offer: 52.95,
                oldPrice: 61,
                barcode: '622100000099',
                imageUrl: null,
                imageBytes: null,
                weightLabel: '50 جم',
                validUntil: null,
                showImage: true,
              ),
              style: style,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

ShelfTagStyle _style(
  ShelfSheetGrid grid, {
  double scale = 1,
  ShelfBurstMode burst = ShelfBurstMode.offers,
}) {
  return ShelfTagStyle(
    template: ShelfTagTemplate.signature,
    accent: const Color(0xFFD31820),
    showOldPrice: true,
    savings: ShelfSavingsMode.hidden,
    showLogo: true,
    showBarcode: false,
    showDate: false,
    compact: grid.cols >= 3,
    imageScale: scale.clamp(0.5, 1.8),
    titleScale: scale.clamp(0.6, 1.8),
    offerScale: scale.clamp(0.6, 2.0),
    oldPriceScale: scale.clamp(0.6, 1.8),
    logoScale: scale.clamp(0.6, 2.0),
    badgeScale: scale.clamp(0.6, 1.6),
    burst: burst,
  );
}

void main() {
  testWidgets('signature ticket layout holds on every preset and scale',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final grids = [
      for (final p in ShelfSizePreset.values) shelfSheetGrid(preset: p),
      shelfSheetGrid(
        preset: ShelfSizePreset.custom,
        customWidthCm: 3,
        customHeightCm: 2.8,
      ),
    ];

    for (final grid in grids) {
      for (final scale in [0.5, 1.0, 2.0]) {
        for (final burst in [ShelfBurstMode.offers, ShelfBurstMode.hidden]) {
          for (final title in _titles) {
            await _pump(
              tester,
              grid,
              _style(grid, scale: scale, burst: burst),
              title,
            );
            expect(tester.takeException(), isNull);

            final card = tester.getRect(find.byType(ShelfLabelTag));
            final logo =
                tester.getRect(find.byKey(const Key('shelf-signature-logo')));
            expect(logo.center.dx, closeTo(card.center.dx, 0.01));

            final safeer = tester.getRect(find.text('SAFEER'));
            final market = tester.getRect(find.text('MARKET'));
            expect(safeer.top, closeTo(market.top, 0.01));
            expect(safeer.right, lessThan(market.left));
            expect(market.right, lessThanOrEqualTo(logo.left));
            final tabRight =
                card.left + 1.2 + (card.width * 0.055).clamp(6, 22);
            expect(safeer.left, greaterThan(tabRight));

            final ar1 = tester.getRect(find.text('سفير'));
            final ar2 = tester.getRect(find.text('ماركت'));
            expect(ar1.top, closeTo(ar2.top, 0.01));
            expect(ar1.left, greaterThan(ar2.right));
            expect(ar2.left, greaterThanOrEqualTo(logo.right));

            final titleFinder = find.byKey(const Key('shelf-signature-title'));
            final titleRect = tester.getRect(titleFinder);
            final paragraph = tester.renderObject<RenderParagraph>(
              find.descendant(of: titleFinder, matching: find.byType(RichText)),
            );
            expect(paragraph.didExceedMaxLines, isFalse);
            expect(card.contains(titleRect.topLeft), isTrue);
            expect(card.contains(titleRect.bottomRight), isTrue);

            if (burst == ShelfBurstMode.hidden) {
              expect(find.byKey(const Key('shelf-starburst')), findsNothing);
              expect(titleRect.width, greaterThan(card.width * 0.8));
            } else {
              final badge =
                  tester.getRect(find.byKey(const Key('shelf-starburst')));
              expect(titleRect.right, lessThan(badge.left));
              expect(badge.center.dx, greaterThan(card.center.dx));
              if (scale == 1) {
                expect(titleRect.width, greaterThan(card.width * 0.65));
              }
            }

            final price =
                tester.getRect(find.byKey(const Key('shelf-offer-price')));
            final old =
                tester.getRect(find.byKey(const Key('shelf-old-price')));
            final pill = tester.getRect(find.text('50 جم'));
            expect(price.center.dx, greaterThan(card.center.dx));
            expect(old.top, greaterThanOrEqualTo(price.bottom - 0.01));
            expect(pill.center.dx, lessThan(card.center.dx));
            expect(pill.bottom, lessThanOrEqualTo(titleRect.top));
          }
        }
      }
    }
  });
}
