import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:safeer_market/core/theme/app_theme.dart';
import 'package:safeer_market/features/admin/presentation/providers/phone_order_providers.dart';
import 'package:safeer_market/features/admin/presentation/widgets/phone_order_column.dart';
import 'package:safeer_market/features/admin/presentation/widgets/product_inquiry_view.dart';
import 'package:safeer_market/features/home/domain/entities/product.dart';
import 'package:safeer_market/l10n/app_localizations.dart';

import 'test_helpers.dart';

const _milk = Product(
  id: 'p1',
  name: 'لبن جهينة كامل الدسم',
  price: 45.95,
  barcode: '6221234567890',
  stockQuantity: 12,
);
const _rice = Product(
  id: 'p2',
  name: 'أرز مصري',
  price: 30,
  barcode: '6229999999999',
  stockQuantity: 0,
);

Future<List<PhoneOrderProductQuery>> _pump(
  WidgetTester tester,
  Widget home,
) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final queries = <PhoneOrderProductQuery>[];
  await tester.pumpWidget(ProviderScope(
    overrides: [
      overrideStaffSession(),
      phoneOrderProductsProvider.overrideWith((ref, query) async {
        queries.add(query);
        return [
          for (final p in [_milk, _rice])
            if (p.name.contains(query.text) ||
                (p.barcode ?? '').contains(query.text))
              p,
        ];
      }),
    ],
    child: MaterialApp(
      theme: AppTheme.light,
      locale: const Locale('ar'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: Scaffold(body: home),
    ),
  ));
  await tester.pumpAndSettle();
  return queries;
}

void main() {
  testWidgets('inquiry view: search, chips, read-only rows with the facts',
      (tester) async {
    var exited = false;
    final queries = await _pump(
      tester,
      ProductInquiryView(onExit: () => exited = true),
    );

    // The product search bar, focused.
    final field = find.byKey(const Key('phone-order-inquiry-search'));
    expect(field, findsOneWidget);
    expect(find.text('ابحث بالاسم أو الباركود...'), findsOneWidget);
    final editable = tester.widget<EditableText>(find.descendant(
      of: field,
      matching: find.byType(EditableText),
    ));
    expect(editable.focusNode.hasFocus, isTrue);

    // The same chips as the order search.
    for (final label in [
      'المخزون الفعلي',
      'كل الأصناف',
      'الغير متوفر',
      'العروض',
      'الكل',
      'قطعة',
      'علبة',
      'وزن',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }

    // Nothing is searched until something is typed.
    expect(queries, isEmpty);
    await tester.enterText(field, 'لبن');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(find.text(_milk.name), findsOneWidget);
    expect(find.text(_rice.name), findsNothing);
    expect(find.text('6221234567890'), findsOneWidget);
    expect(find.text('المخزون: 12'), findsOneWidget);
    expect(find.textContaining('45.95'), findsWidgets);
    // «المخزون الفعلي» is the starting stock scope for an inquiry.
    expect(queries.last.filter.name, 'inStock');

    // Read-only: no +/-.
    expect(find.byKey(const Key('inquiry-add-p1')), findsNothing);
    expect(find.byKey(const Key('inquiry-dec-p1')), findsNothing);

    // Chips change the query.
    await tester
        .tap(find.byKey(const Key('phone-order-inquiry-filter-offers')));
    await tester.pumpAndSettle();
    expect(queries.last.offersOnly, isTrue);
    await tester
        .tap(find.byKey(const Key('phone-order-inquiry-filter-out-of-stock')));
    await tester.pumpAndSettle();
    expect(queries.last.filter.name, 'outOfStock');

    // «رجوع للعملاء».
    await tester.tap(find.byKey(const Key('phone-order-inquiry-back')));
    expect(exited, isTrue);
  });

  testWidgets(
      'تلقي الطلبات: the toggle opens inquiry with no customer and '
      'closes it again', (tester) async {
    await _pump(tester, const PhoneOrderColumn(splitLayout: true));

    // Beside «أوردر خارجي», in the top bar.
    final external = find.byKey(const Key('phone-order-external'));
    final toggle = find.byKey(const Key('phone-order-inquiry-toggle'));
    expect(external, findsOneWidget);
    expect(toggle, findsOneWidget);
    expect(find.text('استعلام عن منتج'), findsOneWidget);
    // Directly next to it (RTL: on its left), same row, a small gap.
    final gap = tester.getRect(external).left - tester.getRect(toggle).right;
    expect(gap, inInclusiveRange(0, 12));
    expect(
        tester.getCenter(toggle).dy, closeTo(tester.getCenter(external).dy, 2));

    expect(
        find.byKey(const Key('phone-order-customer-search')), findsOneWidget);
    expect(find.byKey(const Key('phone-order-inquiry')), findsNothing);

    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('phone-order-inquiry')), findsOneWidget);
    expect(find.byKey(const Key('phone-order-customer-search')), findsNothing);

    // The toggle again → back to the customer search.
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('phone-order-inquiry')), findsNothing);
    expect(
        find.byKey(const Key('phone-order-customer-search')), findsOneWidget);

    // And so does «رجوع للعملاء».
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('phone-order-inquiry-back')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('phone-order-inquiry')), findsNothing);
  });
}
