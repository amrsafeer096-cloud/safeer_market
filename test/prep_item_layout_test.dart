import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'package:safeer_market/core/theme/app_theme.dart';
import 'package:safeer_market/features/admin/domain/entities/admin_order.dart';
import 'package:safeer_market/features/admin/domain/prep_receipt.dart';
import 'package:safeer_market/features/admin/presentation/providers/admin_providers.dart';
import 'package:safeer_market/features/admin/presentation/providers/order_alternatives_providers.dart';
import 'package:safeer_market/features/admin/presentation/screens/unified_dashboard_screen.dart';
import 'package:safeer_market/features/admin/presentation/widgets/cashier_customer_qr_card.dart';
import 'package:safeer_market/features/admin/presentation/widgets/order_status_widgets.dart';
import 'package:safeer_market/features/profile/domain/entities/user_role.dart';
import 'package:safeer_market/features/profile/presentation/providers/profile_providers.dart';
import 'package:safeer_market/l10n/app_localizations.dart';

import 'test_helpers.dart';

const _orderId = 'aaaaaa-0000-0000-0000-000000000000';
const _customerId = '6f1c2a9e-3b7d-4e21-9a55-0c8d7e6f5a41';

Map<String, dynamic> _order() => {
      'id': _orderId,
      'user_id': _customerId,
      'status': 'preparing',
      'total_amount': 165,
      'delivery_fee': 15,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'address_details': 'مدينة نصر',
      'preparer_name': 'علاء',
      'customer_name': 'منى حسن',
    };

const _items = [
  AdminOrderItem(
    id: 'w1',
    productName: 'جبنة وزن',
    quantity: 1,
    price: 20,
    isWeightBased: true,
    weightInGrams: 250,
    stockQuantity: 451,
    barcode: '2300601000002',
  ),
  AdminOrderItem(
    id: 'p1',
    productName: 'لبن جهينة',
    quantity: 1,
    price: 30,
    unit: 'قطعة',
    stockQuantity: 12,
    barcode: '6221000000001',
  ),
];

PrepReceipt _receipt() => PrepReceipt(
      orderId: _orderId,
      receiptNumber: '88',
      qrPayload: 'stored-payload',
      storeName: 'سفير',
      branchName: 'مدينة نصر',
      branchCode: '01',
      createdAt: DateTime(2026, 12, 28),
      deliveryFee: 15,
      totalAmount: 165,
      items: const [],
      fujitsuOrderId: '99001',
      fujitsuCustomerNo: '45123',
      fujitsuAddressId: '7',
      customerName: 'منى حسن',
    );

Widget _app(Widget home) => MaterialApp(
      theme: AppTheme.light,
      locale: const Locale('ar'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: home,
    );

Future<void> _pumpOrder(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(ProviderScope(
    overrides: [
      overrideStaffSession(),
      userRoleProvider.overrideWith((ref) async => UserRole.admin),
      liveOrdersProvider.overrideWith(() => FixedLiveOrdersNotifier([_order()])),
      adminClockTicksProvider.overrideWithValue(false),
      activeStaffProvider.overrideWith((ref) async => const []),
      adminOrderItemsProvider.overrideWith((ref, orderId) async* {
        yield orderId == _orderId ? _items : const <AdminOrderItem>[];
      }),
      pendingOrderAlternativesProvider.overrideWith(
        (ref, orderId) async => const [],
      ),
      adminOrdersRepositoryProvider.overrideWithValue(
        FakeAdminOrdersRepository(
          customers: {
            _customerId: const OrderCustomer(
              fullName: 'منى حسن',
              phone: '01098765432',
            ),
          },
          items: {_orderId: _items},
        ),
      ),
    ],
    child: _app(const UnifiedDashboardScreen()),
  ));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('admin-tab-1')));
  await tester.pumpAndSettle();
  await tester.tap(find.textContaining('aaaaaa'));
  await tester.pumpAndSettle();
}

Future<void> _expectQtyOppositeStock(WidgetTester tester) async {
  expect(find.text('250 جم وزن'), findsOneWidget);
  expect(find.text('1 قطعة'), findsOneWidget);
  expect(find.text('المخزون: 451'), findsOneWidget);
  expect(find.text('المخزون: 12'), findsOneWidget);

  for (final id in ['w1', 'p1']) {
    await tester.ensureVisible(find.byKey(Key('prep-item-qty-$id')));
    await tester.pumpAndSettle();
    final qty = tester.getRect(find.byKey(Key('prep-item-qty-$id')));
    final stock = tester.getRect(find.byKey(Key('prep-item-stock-$id')));
    expect(qty.center.dx, greaterThan(stock.center.dx), reason: id);
    expect((qty.center.dy - stock.center.dy).abs(), lessThan(8), reason: id);
    expect(qty.left, greaterThan(stock.right), reason: '$id overlap');
  }
}

void main() {
  for (final size in const [Size(360, 800), Size(390, 844), Size(1280, 900)]) {
    testWidgets(
      'quantity stays right of stock at ${size.width.toInt()}x${size.height.toInt()}',
      (tester) async {
        await _pumpOrder(tester, size);

        await tester.ensureVisible(find.byKey(const Key('cashier-qr-missing')));
        await tester.pumpAndSettle();
        final infoBottom =
            tester.getBottomLeft(find.byKey(const Key('order-info-card'))).dy;
        final qrTop =
            tester.getTopLeft(find.byKey(const Key('cashier-qr-missing'))).dy;
        final productsTop = tester
            .getTopLeft(find.byKey(const Key('order-products-panel')))
            .dy;
        expect(qrTop, greaterThanOrEqualTo(infoBottom - 1));
        expect(qrTop, lessThan(productsTop));

        await _expectQtyOppositeStock(tester);

        await tester.ensureVisible(find.byType(Checkbox).first);
        await tester.tap(find.byType(Checkbox).first);
        await tester.pumpAndSettle();
        await _expectQtyOppositeStock(tester);

        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('cashier QR reuses the receipt payload and enlarges',
      (tester) async {
    final receipt = _receipt();
    expect(
      receipt.cashierQrPayload,
      'DlvOrd,001,01,99001,0,0,45123,7,0,15.00',
    );

    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(Scaffold(
      body: CashierCustomerQrCard(
        orderId: _orderId,
        customerName: 'منى حسن',
        loadReceipt: (_) async => receipt,
      ),
    )));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('cashier-customer-qr-card')), findsOneWidget);
    expect(find.text('كود الكاشير (بيانات العميل)'), findsOneWidget);
    expect(find.text('45123'), findsOneWidget);
    expect(find.text('اضغط على الكود لتكبيره للمسح'), findsOneWidget);

    expect(
      find.byKey(ValueKey('cashier-qr-122.0-${receipt.cashierQrPayload}')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('cashier-customer-qr')));
    await tester.pumpAndSettle();
    expect(find.text('كود الكاشير — QR العميل'), findsOneWidget);
    expect(find.text('منى حسن'), findsWidgets);
    final enlarged = tester.widgetList<QrImageView>(find.byType(QrImageView));
    expect(enlarged.any((w) => w.size == 250), isTrue);

    await tester.tap(find.text('إغلاق'));
    await tester.pumpAndSettle();
    expect(find.text('كود الكاشير — QR العميل'), findsNothing);
  });

  testWidgets('missing cashier payload shows a one-line note', (tester) async {
    await tester.pumpWidget(_app(Scaffold(
      body: CashierCustomerQrCard(
        orderId: _orderId,
        loadReceipt: (_) async => PrepReceipt(
          orderId: _orderId,
          receiptNumber: '1',
          qrPayload: '',
          storeName: 'سفير',
          branchName: 'فرع',
          branchCode: '01',
          createdAt: DateTime(2026, 12, 28),
          deliveryFee: 0,
          totalAmount: 0,
          items: const [],
        ),
      ),
    )));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('cashier-qr-missing')), findsOneWidget);
    expect(find.text('لا يوجد كود عميل لهذا الطلب'), findsOneWidget);
    expect(find.byType(QrImageView), findsNothing);
  });
}
