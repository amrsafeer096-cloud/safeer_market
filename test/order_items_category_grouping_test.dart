import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/core/theme/app_theme.dart';
import 'package:safeer_market/features/admin/domain/entities/admin_order.dart';
import 'package:safeer_market/features/admin/domain/order_item_categories.dart';
import 'package:safeer_market/features/admin/domain/prep_receipt.dart';
import 'package:safeer_market/features/admin/domain/staff_session.dart';
import 'package:safeer_market/features/admin/presentation/providers/admin_providers.dart';
import 'package:safeer_market/features/admin/presentation/providers/order_alternatives_providers.dart';
import 'package:safeer_market/features/admin/presentation/screens/unified_dashboard_screen.dart';
import 'package:safeer_market/features/admin/presentation/widgets/order_customer_header_drawer.dart';
import 'package:safeer_market/features/admin/presentation/widgets/order_status_widgets.dart';
import 'package:safeer_market/features/profile/domain/entities/user_role.dart';
import 'package:safeer_market/features/profile/presentation/providers/profile_providers.dart';
import 'package:safeer_market/l10n/app_localizations.dart';

import 'test_helpers.dart';

AdminOrderItem _item(
  String id,
  String name, {
  String? category,
  String? subcategory,
  bool prepared = false,
}) =>
    AdminOrderItem(
      id: id,
      productName: name,
      quantity: 1,
      price: 10,
      category: category,
      subcategory: subcategory,
      isPrepared: prepared,
    );

final _mixed = [
  _item('c1', 'Cheese A', category: 'Cheese', subcategory: 'Aged'),
  _item('j1', 'Juice 1', category: 'Beverages'),
  _item('c2', 'Cheese B', category: 'Cheese', subcategory: 'Fresh'),
  _item('s1', 'Chips 1', category: 'Snacks'),
  _item('j2', 'Juice 2', category: 'Beverages'),
  _item('u1', 'Uncategorized Item', category: '  '),
];

void main() {
  group('category grouping', () {
    test('mixed lines group with zero drops and أصناف أخرى last', () {
      final groups = groupOrderItemsByCategory(_mixed);
      expect(groups.map((g) => g.category).toList(), [
        'Beverages',
        'Cheese',
        'Snacks',
        uncategorizedItemGroup,
      ]);
      expect(groups[0].items.map((i) => i.productName), ['Juice 1', 'Juice 2']);
      expect(
          groups[1].items.map((i) => i.productName), ['Cheese A', 'Cheese B']);
      expect(groups[2].items.single.productName, 'Chips 1');
      expect(groups[3].items.single.id, 'u1');
      expect(
        groups.fold<int>(0, (n, g) => n + g.totalCount),
        _mixed.length,
      );
    });

    test('department counts follow item ids and stay independent', () {
      final groups = groupOrderItemsByCategory(_mixed);
      final cheese = groups.firstWhere((g) => g.category == 'Cheese');
      final drinks = groups.firstWhere((g) => g.category == 'Beverages');
      var checked = <String>{};

      expect(cheese.checkedCount(checked), 0);
      expect(cheese.isComplete(checked), isFalse);

      checked = {...checked, 'c1'};
      expect(cheese.checkedCount(checked), 1);
      expect(cheese.isComplete(checked), isFalse);
      expect(drinks.checkedCount(checked), 0);

      checked = {...checked, 'c2'};
      expect(cheese.checkedCount(checked), 2);
      expect(cheese.isComplete(checked), isTrue);
      expect(drinks.checkedCount(checked), 0);
      expect(drinks.isComplete(checked), isFalse);
    });

    test('adding a line keeps the other checked states', () {
      final before = groupOrderItemsByCategory(_mixed);
      final checked = {'c1', 'j1'};
      final cheeseBefore = before
          .firstWhere((g) => g.category == 'Cheese')
          .checkedCount(checked);

      final afterItems = [
        ..._mixed,
        _item('c3', 'Cheese C', category: 'Cheese'),
      ];
      final after = groupOrderItemsByCategory(afterItems);
      final cheese = after.firstWhere((g) => g.category == 'Cheese');
      expect(cheese.totalCount, 3);
      expect(cheese.checkedCount(checked), cheeseBefore);
      expect(cheese.checkedCount({...checked, 'c3'}), cheeseBefore + 1);
      expect(
        after
            .firstWhere((g) => g.category == 'Beverages')
            .checkedCount(checked),
        1,
      );
    });
  });

  group('order header drawer', () {
    Future<void> pumpDrawer(
      WidgetTester tester, {
      required bool expanded,
      Size size = const Size(360, 800),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: OrderCustomerHeaderDrawer(
            key: const ValueKey('customer-header-o1'),
            initiallyExpanded: expanded,
            customerName: 'منى حسن',
            paymentMethod: 'cash',
            orderId: 'o1',
            infoCard: const SizedBox(
              key: Key('order-info-card'),
              height: 40,
              child: Text('بطاقة العميل'),
            ),
            loadReceipt: (_) async => PrepReceipt(
              orderId: 'o1',
              receiptNumber: '88',
              qrPayload: 'stored',
              storeName: 'سفير',
              branchName: 'فرع',
              branchCode: '01',
              createdAt: DateTime(2026, 12, 28),
              deliveryFee: 15,
              totalAmount: 165,
              items: const [],
              fujitsuOrderId: '99001',
              fujitsuCustomerNo: '45123',
              fujitsuAddressId: '7',
              customerName: 'منى حسن',
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('preparer starts collapsed and Quick-QR opens the dialog',
        (tester) async {
      await pumpDrawer(tester, expanded: false);
      expect(find.byKey(const Key('order-info-card')), findsNothing);
      expect(find.byKey(const Key('customer-header-quick-qr')), findsOneWidget);
      expect(find.text('عرض'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const Key('customer-header-quick-qr')));
      await tester.pumpAndSettle();
      expect(
          find.byKey(const Key('cashier-qr-payment-dialog')), findsOneWidget);
      expect(find.text('كود الكاشير — QR العميل'), findsOneWidget);
      await tester.tap(find.text('إغلاق'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('customer-header-toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('order-info-card')), findsOneWidget);
      expect(find.text('إخفاء'), findsOneWidget);
    });

    testWidgets('admin starts expanded and can collapse', (tester) async {
      await pumpDrawer(tester, expanded: true, size: const Size(1280, 900));
      expect(find.byKey(const Key('order-info-card')), findsOneWidget);
      await tester.tap(find.byKey(const Key('customer-header-toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('order-info-card')), findsNothing);
    });
  });

  group('dashboard', () {
    const preparer = StaffSession(
      id: 'prep-1',
      name: 'أحمد',
      role: 'preparer',
      username: 'ahmed',
      permissionsLoaded: true,
    );

    Map<String, dynamic> order(String id) => {
          'id': id,
          'status': 'preparing',
          'preparer_name': 'أحمد',
          'customer_name': 'منى',
          'payment_method': 'cash',
          'created_at': DateTime.now().toUtc().toIso8601String(),
          'total_amount': 100,
          'order_items': [
            {'count': 3},
          ],
        };

    Future<ProviderContainer> pump(
      WidgetTester tester,
      StaffSession staff,
      Size size,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          overrideStaffSession(staff),
          userRoleProvider.overrideWith((ref) async => UserRole.admin),
          liveOrdersProvider.overrideWith(
            () => FixedLiveOrdersNotifier([order('o1'), order('o2')]),
          ),
          adminClockTicksProvider.overrideWithValue(false),
          pendingAlternativeOrderIdsProvider.overrideWith((ref) async => {}),
          pendingOrderAlternativesProvider.overrideWith((ref, id) async => []),
          adminOrderItemsProvider.overrideWith((ref, id) async* {
            yield [
              _item('$id-a', 'جبنة', category: 'Cheese'),
              _item('$id-b', 'عصير', category: 'Beverages'),
              _item('$id-c', 'شيبسي', category: 'Snacks'),
            ];
          }),
          adminOrdersRepositoryProvider.overrideWithValue(
              FakeAdminOrdersRepository(customers: const {})),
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
          home: const UnifiedDashboardScreen(),
        ),
      ));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
          tester.element(find.byType(UnifiedDashboardScreen)));
      container.read(adminMenuProvider.notifier).state = AdminMenu.orderStatus;
      await tester.pumpAndSettle();
      return container;
    }

    for (final size in const [
      Size(360, 800),
      Size(390, 844),
      Size(1280, 900)
    ]) {
      testWidgets(
        'preparer header collapses and departments group at ${size.width.toInt()}',
        (tester) async {
          final container = await pump(tester, preparer, size);
          container.read(selectedOrderIdProvider.notifier).state = 'o1';
          await tester.pumpAndSettle();

          expect(
              find.byKey(const Key('customer-header-toggle')), findsOneWidget);
          expect(find.byKey(const Key('order-info-card')), findsNothing);
          expect(find.byKey(const Key('order-products-panel')), findsOneWidget);
          expect(find.text('Cheese'), findsOneWidget);
          expect(find.text('Beverages'), findsOneWidget);
          expect(find.text('Snacks'), findsOneWidget);
          await tester.tap(find.byKey(const Key('customer-header-toggle')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('order-info-card')), findsOneWidget);
          await tester.tap(find.byKey(const Key('customer-header-toggle')));
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('order-info-card')), findsNothing);

          final cheeseBox = find.byKey(const Key('prep-item-check-o1-a'));
          await tester.ensureVisible(cheeseBox);
          await tester.tap(cheeseBox);
          await tester.pumpAndSettle();
          expect(
            find.byKey(const ValueKey('dept-progress-Cheese')),
            findsOneWidget,
          );
          expect(
            tester
                .widget<Text>(find.descendant(
                  of: find.byKey(const ValueKey('dept-progress-Cheese')),
                  matching: find.byType(Text),
                ))
                .data,
            '✓ 1 / 1',
          );
          expect(
            tester
                .widget<Text>(find.descendant(
                  of: find.byKey(const ValueKey('dept-progress-Beverages')),
                  matching: find.byType(Text),
                ))
                .data,
            '0 / 1',
          );

          container.read(selectedOrderIdProvider.notifier).state = 'o2';
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('order-info-card')), findsNothing);
          expect(find.text('عرض'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('admin header starts expanded', (tester) async {
      final container = await pump(
        tester,
        testAdminStaffSession,
        const Size(1500, 1100),
      );
      container.read(selectedOrderIdProvider.notifier).state = 'o1';
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('order-info-card')), findsOneWidget);
      expect(find.text('Cheese'), findsOneWidget);
      expect(find.text('Beverages'), findsOneWidget);
      await tester.tap(find.byKey(const Key('customer-header-toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('order-info-card')), findsNothing);
      expect(find.text('عرض'), findsOneWidget);
    });
  });
}
