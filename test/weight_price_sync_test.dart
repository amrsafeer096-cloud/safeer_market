import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:safeer_market/core/theme/app_theme.dart';
import 'package:safeer_market/features/cart/domain/weight_options.dart';
import 'package:safeer_market/features/cart/presentation/widgets/weight_picker_sheet.dart';
import 'package:safeer_market/features/home/domain/entities/product.dart';
import 'package:safeer_market/l10n/app_localizations.dart';

const _almonds = Product(
  id: 'almonds',
  name: 'لوز محمص وزن',
  price: 825,
  isWeightBased: true,
);

/// Holds the last [WeightSelection] the sheet popped with.
class _SheetResult {
  WeightSelection? value;
}

Future<_SheetResult> _pumpSheet(
  WidgetTester tester, {
  Product product = _almonds,
  int? initialGrams,
  bool fastAdminEntry = false,
}) async {
  final result = _SheetResult();
  await tester.pumpWidget(MaterialApp(
    theme: AppTheme.light,
    locale: const Locale('ar'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: FilledButton(
            key: const Key('open-sheet'),
            onPressed: () async {
              result.value = await showWeightPickerSheet(
                context,
                product: product,
                initialGrams: initialGrams,
                fastAdminEntry: fastAdminEntry,
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.byKey(const Key('open-sheet')));
  await tester.pumpAndSettle();
  return result;
}

String _priceText(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(const Key('weight-sheet-price')))
    .controller!
    .text;

String _weightText(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(const Key('weight-sheet-custom-input')))
    .controller!
    .text;

void main() {
  group('WeightOptions grams ↔ price', () {
    test('priceFor stays to the piaster', () {
      expect(WeightOptions.priceFor(825, 61), 50.33);
      expect(WeightOptions.priceFor(250, 500), 125);
    });

    test('gramsForPrice rounds to the nearest gram', () {
      // 50 / 825 = 0.060606… kg → 61 g.
      expect(WeightOptions.gramsForPrice(825, 50), 61);
      expect(WeightOptions.gramsForPrice(250, 62.5), 250);
      expect(WeightOptions.gramsForPrice(0, 50), isNull);
      expect(WeightOptions.gramsForPrice(825, 0), isNull);
    });

    test('parse / format price input', () {
      expect(WeightOptions.parsePriceInput('50'), 50);
      expect(WeightOptions.parsePriceInput('50.00'), 50);
      expect(WeightOptions.parsePriceInput('٥٠٫٥'), 50.5);
      expect(WeightOptions.parsePriceInput(''), isNull);
      expect(WeightOptions.formatPriceInput(50), '50.00');
    });
  });

  testWidgets('weight chips / typing fill the editable price field',
      (tester) async {
    await _pumpSheet(tester);

    expect(find.text('السعر المطلوب (ج.م)'), findsOneWidget);
    expect(find.text('25 ج.م'), findsOneWidget);
    expect(find.text('50 ج.م'), findsOneWidget);
    expect(find.text('100 ج.م'), findsOneWidget);

    // Default 250 g at 825 ج.م/كجم → 206.25.
    expect(_priceText(tester), '206.25');

    await tester.tap(find.text('500 جرام'));
    await tester.pump();
    expect(_priceText(tester), '412.50');

    await tester.tap(find.byKey(const Key('weight-sheet-custom-chip')));
    await tester.pump();
    await tester.enterText(
        find.byKey(const Key('weight-sheet-custom-input')), '0.061');
    await tester.pump();
    expect(_priceText(tester), '50.33');
  });

  testWidgets('typing a target price fills weight (nearest gram)',
      (tester) async {
    final result = await _pumpSheet(tester, fastAdminEntry: true);

    await tester.enterText(find.byKey(const Key('weight-sheet-price')), '50');
    await tester.pump();

    // Admin defaults to كيلو → 0.061.
    expect(_weightText(tester), '0.061');
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('weight-sheet-submit')))
          .onPressed,
      isNotNull,
    );

    // Admin one-tap: price chip calculates grams and submits immediately.
    await tester.tap(find.byKey(const Key('weight-sheet-price-chip-100')));
    await tester.pumpAndSettle();
    // 100 / 825 → 121 g.
    expect(result.value?.grams, 121);
  });

  testWidgets('price → جرام unit shows whole grams; submit stores grams',
      (tester) async {
    final result = await _pumpSheet(tester, fastAdminEntry: true);

    await tester.tap(find.text('جرام'));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('weight-sheet-price')), '50');
    await tester.pump();
    expect(_weightText(tester), '61');

    await tester.tap(find.byKey(const Key('weight-sheet-submit')));
    await tester.pumpAndSettle();
    // Cart / Fujitsu use this exact gram weight.
    expect(result.value?.grams, 61);
    expect(
      WeightOptions.priceFor(_almonds.effectivePrice, result.value!.grams),
      50.33,
    );
  });

  testWidgets('submit is disabled when pricePerKg is zero', (tester) async {
    await _pumpSheet(
      tester,
      product: const Product(
        id: 'free',
        name: 'صنف مجاني وزن',
        price: 0,
        isWeightBased: true,
      ),
      fastAdminEntry: true,
    );
    await tester.enterText(
        find.byKey(const Key('weight-sheet-custom-input')), '0.5');
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('weight-sheet-submit')))
          .onPressed,
      isNull,
    );
  });
}
