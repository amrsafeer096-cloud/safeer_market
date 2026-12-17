import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/data/promo_magazine_studio_models.dart';
import 'package:safeer_market/features/admin/presentation/widgets/promotional_magazine_generator.dart';
import 'package:safeer_market/features/home/domain/entities/product.dart';

Product _sample(String id, String name) {
  return Product(
    id: id,
    name: name,
    price: 45,
    discountPrice: 29.5,
    unit: 'قطعة',
  );
}

Future<void> _pumpGrid(
  WidgetTester tester, {
  required int columns,
  required int rows,
  required PromoPriceBadgeStyle style,
  required PromoSeasonalBadgeDecor decor,
  PromoPriceBadgePosition position = PromoPriceBadgePosition.topLeft,
  double cardScale = 1,
  bool slotIsFrame = false,
  PromoItemOverride? itemOverride,
}) async {
  const pageW = 794.0;
  const pageH = 900.0;
  final cellW = pageW / columns;
  final cellH = pageH / rows;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: pageW,
          height: pageH,
          child: Wrap(
            children: [
              for (var i = 0; i < columns * rows; i++)
                SizedBox(
                  width: cellW,
                  height: cellH,
                  child: debugFlyerProductCard(
                    product: _sample('p$i', i.isEven ? 'أرز 400 جرام' : 'زيت 1 كيلو'),
                    style: style,
                    decor: decor,
                    position: position,
                    cardScale: cardScale,
                    slotIsFrame: slotIsFrame,
                    itemOverride: itemOverride,
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  expect(tester.takeException(), isNull);
  expect(find.byType(ErrorWidget), findsNothing);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('old magazine drafts fall back instead of throwing', () {
    final style = PromoStudioStyleSettings.fromJson({
      'priceBadgeStyle': 'modernRed',
      'cardScale': double.nan,
      'imageScale': 'nope',
    });
    expect(style.priceBadgeStyle, PromoPriceBadgeStyle.yellowBlueSplit);
    expect(style.cardScale, 1);
    expect(style.seasonalDecor, PromoSeasonalBadgeDecor.none);

    final item = PromoItemOverride.fromJson({
      'priceBadgeStyle': 'burstStar',
      'cardScale': double.infinity,
    });
    expect(item.priceBadgeStyle, PromoPriceBadgeStyle.tiltedBlackPill);
    expect(item.cardScale, isNull);
    expect(item.seasonalDecor, isNull);
  });

  testWidgets('flyer cards build for every badge, decor, and grid', (tester) async {
    const layouts = <(int, int)>[
      (3, 2),
      (3, 3),
      (3, 4),
    ];
    for (final layout in layouts) {
      for (final style in PromoPriceBadgeStyle.values) {
        for (final decor in PromoSeasonalBadgeDecor.values) {
          await _pumpGrid(
            tester,
            columns: layout.$1,
            rows: layout.$2,
            style: style,
            decor: decor,
            cardScale: layout.$2 == 4 ? 0.65 : 1.5,
          );
        }
      }
    }

    for (final position in PromoPriceBadgePosition.values) {
      await _pumpGrid(
        tester,
        columns: 3,
        rows: 3,
        style: PromoPriceBadgeStyle.redYellowTag,
        decor: PromoSeasonalBadgeDecor.ramadanLantern,
        position: position,
        cardScale: 0.65,
        itemOverride: const PromoItemOverride(hotPrice: true, ribbon: 'عرض'),
      );
    }

    await _pumpGrid(
      tester,
      columns: 3,
      rows: 3,
      style: PromoPriceBadgeStyle.creamBlackBlock,
      decor: PromoSeasonalBadgeDecor.santaHat,
      position: PromoPriceBadgePosition.bottomBar,
      cardScale: 1.2,
      slotIsFrame: true,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 18,
            height: 24,
            child: debugFlyerProductCard(
              product: _sample('tiny', 'حليب 1 كيلو'),
              style: PromoPriceBadgeStyle.yellowBlueSplit,
              position: PromoPriceBadgePosition.bottomBar,
              cardScale: 0.65,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    final tiny = tester.takeException();
    expect(find.byType(ErrorWidget), findsNothing);
    if (tiny != null) {
      expect('$tiny', contains('RenderFlex overflowed'));
    }
  });
}
