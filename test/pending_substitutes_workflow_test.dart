import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:safeer_market/core/theme/app_theme.dart';
import 'package:safeer_market/features/admin/domain/entities/admin_order.dart';
import 'package:safeer_market/features/admin/domain/order_item_alternative.dart';
import 'package:safeer_market/features/admin/presentation/providers/admin_providers.dart';
import 'package:safeer_market/features/admin/presentation/providers/order_alternatives_providers.dart';
import 'package:safeer_market/features/admin/presentation/screens/unified_dashboard_screen.dart';
import 'package:safeer_market/features/admin/presentation/widgets/order_status_widgets.dart';
import 'package:safeer_market/features/profile/domain/entities/user_role.dart';
import 'package:safeer_market/features/profile/presentation/providers/profile_providers.dart';
import 'package:safeer_market/l10n/app_localizations.dart';

import 'test_helpers.dart';

const _customerId = '6f1c2a9e-3b7d-4e21-9a55-0c8d7e6f5a41';
const _pendingOrder = 'aaaaaa-0000-0000-0000-000000000001';
const _otherOrder = 'bbbbbb-0000-0000-0000-000000000002';

Map<String, dynamic> _order(String id) => {
      'id': id,
      'user_id': _customerId,
      'status': 'preparing',
      'order_source': 'phone',
      'total_amount': 165,
      'delivery_fee': 15,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'customer_name': 'منى حسن',
      'customer_phone': '01098765432',
    };

OrderItemAlternative get _alternative => OrderItemAlternative(
      id: 'alt-1',
      orderId: _pendingOrder,
      originalOrderItemId: 'item-original',
      suggestedProducts: const [
        AlternativeProduct(
          productId: 'sub-1',
          name: 'بديل بريل',
          price: 180,
          barcode: '111',
        ),
      ],
      status: 'pending',
      createdAt: DateTime.now(),
      originalProductName: 'بريل صابون سائل ليمون اخضر 4 كجم',
    );

Future<void> _pump(WidgetTester tester, {required double width}) async {
  tester.view.physicalSize = Size(width, 1100);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(ProviderScope(
    overrides: [
      overrideStaffSession(),
      userRoleProvider.overrideWith((ref) async => UserRole.admin),
      liveOrdersProvider.overrideWith(
        () => FixedLiveOrdersNotifier([
          _order(_otherOrder),
          _order(_pendingOrder),
        ]),
      ),
      adminClockTicksProvider.overrideWithValue(false),
      pendingAlternativeOrderIdsProvider.overrideWith(
        (ref) async => {_pendingOrder},
      ),
      pendingOrderAlternativesProvider.overrideWith(
        (ref, orderId) async =>
            orderId == _pendingOrder ? [_alternative] : const [],
      ),
      adminOrderItemsProvider.overrideWith((ref, orderId) async* {
        yield [
          const AdminOrderItem(
            id: 'item-original',
            productName: 'بريل صابون سائل ليمون اخضر 4 كجم',
            quantity: 1,
            price: 199.95,
            barcode: '6221',
            stockQuantity: 27,
          ),
        ];
      }),
      adminOrdersRepositoryProvider.overrideWithValue(
        FakeAdminOrdersRepository(
          customers: {
            _customerId: const OrderCustomer(
              fullName: 'منى حسن',
              phone: '01098765432',
            ),
          },
        ),
      ),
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
}

void main() {
  testWidgets('pending substitute banner opens the filtered order on desktop', (
    tester,
  ) async {
    await _pump(tester, width: 1400);

    expect(find.textContaining('بدائل بانتظار المتلقي'), findsOneWidget);
    await tester.tap(find.textContaining('بدائل بانتظار المتلقي'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('pending-substitute-filter-chip')), findsOneWidget);
    expect(find.text('فلتر: طلبات بها بدائل (1)'), findsOneWidget);
    expect(find.text('#bbbbbb'), findsNothing);
    expect(find.text('بريل صابون سائل ليمون اخضر 4 كجم'), findsWidgets);
    expect(find.text('الصنف الأصلي المطلوب'), findsOneWidget);
    expect(find.text('البديل المقترح'), findsOneWidget);
    expect(find.text('المخزون: 27'), findsWidgets);
    expect(find.text('الإصرار على الصنف الأصلي'), findsOneWidget);
    expect(find.text('حذف المنتج من الطلب'), findsOneWidget);
    expect(find.text('بديل بريل'), findsOneWidget);
    expect(find.text('اختيار'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.descendant(
      of: find.byKey(const Key('pending-substitute-filter-chip')),
      matching: find.byIcon(Icons.close),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pending-substitute-filter-chip')), findsNothing);
    expect(find.text('#bbbbbb'), findsOneWidget);
  });

  testWidgets('pending substitute comparison fits a mobile screen', (
    tester,
  ) async {
    await _pump(tester, width: 390);

    await tester.tap(find.textContaining('بدائل بانتظار المتلقي'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('pending-substitute-filter-chip')), findsOneWidget);
    expect(find.text('الصنف الأصلي المطلوب'), findsOneWidget);
    expect(find.text('المخزون: 27'), findsWidgets);
    expect(find.text('الإصرار على الصنف الأصلي'), findsOneWidget);
    expect(find.text('حذف المنتج من الطلب'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
