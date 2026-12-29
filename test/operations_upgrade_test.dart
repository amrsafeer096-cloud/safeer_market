import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:safeer_market/core/theme/app_theme.dart';
import 'package:safeer_market/features/admin/data/invoice_lookup_service.dart';
import 'package:safeer_market/features/admin/data/order_activity_log_service.dart';
import 'package:safeer_market/features/admin/data/order_alternatives_service.dart';
import 'package:safeer_market/features/admin/data/order_fujitsu_invoice_service.dart';
import 'package:safeer_market/features/admin/data/preparer_orders_service.dart';
import 'package:safeer_market/features/admin/domain/entities/admin_order.dart';
import 'package:safeer_market/features/admin/domain/order_item_alternative.dart';
import 'package:safeer_market/features/admin/domain/prep_receipt.dart';
import 'package:safeer_market/features/admin/domain/reports.dart';
import 'package:safeer_market/features/admin/domain/staff_session.dart';
import 'package:safeer_market/features/admin/domain/substitute_quantity.dart';
import 'package:safeer_market/features/admin/presentation/providers/admin_providers.dart';
import 'package:safeer_market/features/admin/presentation/providers/order_alternatives_providers.dart';
import 'package:safeer_market/features/admin/presentation/screens/unified_dashboard_screen.dart';
import 'package:safeer_market/features/admin/presentation/widgets/admin_section_widgets.dart';
import 'package:safeer_market/features/admin/presentation/widgets/cashier_customer_qr_card.dart';
import 'package:safeer_market/features/admin/presentation/widgets/order_alternatives_panel.dart';
import 'package:safeer_market/features/admin/presentation/widgets/order_invoice_actions.dart';
import 'package:safeer_market/features/admin/presentation/widgets/order_status_widgets.dart';
import 'package:safeer_market/features/admin/presentation/widgets/preparer_my_orders_view.dart';
import 'package:safeer_market/features/admin/presentation/widgets/report_invoice_search.dart';
import 'package:safeer_market/features/admin/presentation/widgets/send_alternatives_sheet.dart';
import 'package:safeer_market/features/orders/domain/order_editability.dart';
import 'package:safeer_market/features/profile/domain/entities/user_role.dart';
import 'package:safeer_market/features/profile/presentation/providers/profile_providers.dart';
import 'package:safeer_market/l10n/app_localizations.dart';

import 'test_helpers.dart';

const _preparer = StaffSession(
  id: 'prep-1',
  name: 'أحمد',
  role: 'preparer',
  username: 'ahmed',
  permissionKeys: {'can_send_substitutes', 'can_add_order_items'},
  permissionsLoaded: true,
);

const _taker = StaffSession(
  id: 'taker-1',
  name: 'سارة',
  role: 'taker',
  username: 'sara',
  permissionsLoaded: true,
);

const _item = AdminOrderItem(
  id: 'item-1',
  productName: 'بريل 4 كجم',
  quantity: 3,
  price: 60,
  barcode: '6221000000017',
  stockQuantity: 2,
);

const _sub = AlternativeProduct(
  productId: 'sub-1',
  name: 'بريل 2.5 كجم',
  price: 45,
  barcode: '6221000000024',
  isWeight: false,
);

class _FakeAlternatives extends OrderAlternativesService {
  _FakeAlternatives()
      : super(SupabaseClient('http://localhost', 'anon',
            authOptions: const AuthClientOptions(autoRefreshToken: false)));

  int? available;
  List<AlternativeProduct> sent = const [];
  int? kept;
  int? subQty;
  var decisions = 0;

  @override
  Future<List<AlternativeProduct>> searchProducts(String query) async =>
      const [_sub];

  @override
  Future<Map<String, num>> stockForProducts(Iterable<String> ids) async =>
      {'sub-1': 9};

  @override
  Future<String> submitAlternatives({
    required String orderId,
    required String orderItemId,
    required List<AlternativeProduct> products,
    String? staffId,
    required bool notifyCustomer,
    String? customerUserId,
    int availableOriginalQty = 0,
  }) async {
    available = availableOriginalQty;
    sent = [...products];
    return 'alt-1';
  }

  @override
  Future<void> selectAlternative({
    required String alternativeId,
    required String productId,
    int? keptOriginalQty,
    int? substituteQty,
    bool legacyDefault = false,
  }) async {
    assertCanDecideSubstitutes();
    decisions++;
    kept = keptOriginalQty;
    subQty = substituteQty;
  }

  @override
  Future<Set<String>> pendingOrderIds() async => const {};
}

OrderItemAlternative _alt() => OrderItemAlternative(
      id: 'alt-1',
      orderId: 'o1',
      originalOrderItemId: 'item-1',
      suggestedProducts: [_sub.withQty(1)],
      status: 'pending',
      createdAt: DateTime.now(),
      originalProductName: 'بريل 4 كجم',
      availableOriginalQty: 2,
      proposedSubstituteQty: 1,
    );

Map<String, dynamic> _order(
  String id, {
  String status = 'preparing',
  String? preparer = 'أحمد',
  int daily = 88,
  DateTime? at,
  Map<String, dynamic> extra = const {},
}) =>
    {
      'id': id,
      'user_id': 'c1',
      'status': status,
      'order_source': 'phone',
      'total_amount': 195,
      'delivery_fee': 15,
      'payment_method': 'visa_on_delivery',
      'created_at': (at ?? DateTime.now()).toUtc().toIso8601String(),
      'customer_name': 'عميل $id',
      'customer_phone': '01098765432',
      'preparer_name': preparer,
      'daily_order_number': daily,
      'order_items': [
        {'count': 4}
      ],
      ...extra,
    };

Widget _app(Widget home, List<Override> overrides) => ProviderScope(
      overrides: overrides,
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
        home: home,
      ),
    );

void _size(WidgetTester tester, [double w = 1400, double h = 1200]) {
  tester.view.physicalSize = Size(w, h);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<ProviderContainer> _dashboard(
  WidgetTester tester, {
  required StaffSession staff,
  required List<Map<String, dynamic>> orders,
  List<Map<String, dynamic>> history = const [],
  Map<String, List<OrderActivityLog>> logs = const {},
  List<OrderItemAlternative> alts = const [],
}) async {
  _size(tester, 1800);
  await tester.pumpWidget(_app(const UnifiedDashboardScreen(), [
    overrideStaffSession(staff),
    userRoleProvider.overrideWith((ref) async => UserRole.admin),
    liveOrdersProvider.overrideWith(() => FixedLiveOrdersNotifier(orders)),
    adminClockTicksProvider.overrideWithValue(false),
    pendingAlternativeOrderIdsProvider.overrideWith((ref) async => {}),
    pendingOrderAlternativesProvider.overrideWith((ref, id) async => [
          for (final a in alts)
            if (a.orderId == id) a
        ]),
    orderAlternativesServiceProvider.overrideWithValue(_FakeAlternatives()),
    adminOrderItemsProvider.overrideWith((ref, id) async* {
      yield [_item];
    }),
    adminOrdersRepositoryProvider
        .overrideWithValue(FakeAdminOrdersRepository(customers: const {})),
    preparerOrdersLoaderProvider
        .overrideWithValue((staff, range) async => history),
    orderActivityProvider
        .overrideWith((ref, key) async => logs[key.orderId] ?? const []),
  ]));
  await tester.pumpAndSettle();
  final container = ProviderScope.containerOf(
      tester.element(find.byType(UnifiedDashboardScreen)));
  final tab = find.byKey(const Key('admin-tab-1'));
  if (tab.evaluate().isNotEmpty) {
    await tester.tap(tab);
    await tester.pumpAndSettle();
  }
  return container;
}

void main() {
  tearDown(() => ActiveStaff.current = null);

  group('substitutes', () {
    test('quantity helpers', () {
      expect(isValidAvailableQty(0, 3), isTrue);
      expect(isValidAvailableQty(2, 3), isTrue);
      expect(isValidAvailableQty(3, 3), isFalse);
      expect(isValidAvailableQty(-1, 3), isFalse);
      expect(formatItemQty(500, weighted: true), '500 جم');
      expect(formatItemQty(1000, weighted: true), '1 كجم');
      expect(substituteLineTotal(45, 1, weighted: false), 45);
      final legacy = OrderItemAlternative.fromRow({
        'id': 'x',
        'order_id': 'o',
        'original_order_item_id': 'i',
        'suggested_products': [
          {'product_id': 'p', 'name': 'n', 'price': 5}
        ],
      });
      expect(legacy.isPartial, isFalse);
    });

    test('only takers and admins may decide', () {
      expect(canDecideSubstitutes(_preparer), isFalse);
      expect(canDecideSubstitutes(_taker), isTrue);
      expect(canDecideSubstitutes(testAdminStaffSession), isTrue);
      ActiveStaff.current = _preparer;
      final service = _FakeAlternatives();
      expect(
        service.selectAlternative(alternativeId: 'a', productId: 'p'),
        throwsA(isA<OrderAlternativesFailure>()),
      );
      expect(
        service.rejectAlternative(alternativeId: 'a'),
        throwsA(isA<OrderAlternativesFailure>()),
      );
      expect(
        service.removeOriginalItem(alternativeId: 'a'),
        throwsA(isA<OrderAlternativesFailure>()),
      );
    });

    testWidgets('preparer proposes a partial substitute', (tester) async {
      _size(tester, 420, 1100);
      final service = _FakeAlternatives();
      await tester.pumpWidget(_app(
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showSendAlternativesSheet(
                context,
                orderId: 'o1',
                item: _item,
                notifyCustomer: false,
              ),
              child: const Text('open'),
            ),
          ),
        ),
        [
          overrideStaffSession(_preparer),
          orderAlternativesServiceProvider.overrideWithValue(service),
        ],
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('المطلوب: 3 قطعة'), findsOneWidget);
      expect(find.text('الكمية المطلوب تبديلها: 3'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'بريل');
      await tester.pumpAndSettle();
      await tester.tap(find.text('بريل 2.5 كجم'));
      await tester.pumpAndSettle();

      final plus = find.byKey(const Key('substitute-available-plus'));
      await tester.tap(plus);
      await tester.pump();
      await tester.tap(plus);
      await tester.pump();
      expect(find.text('الكمية المطلوب تبديلها: 1'), findsOneWidget);
      expect(tester.widget<IconButton>(plus).onPressed, isNull);
      expect(
        find.descendant(
          of: find.byKey(const Key('substitute-qty-sub-1-value')),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('إرسال البدائل للمتلقي'));
      await tester.pumpAndSettle();
      expect(service.available, 2);
      expect(service.sent.single.proposedQty, 1);
      expect(tester.takeException(), isNull);
    });

    Future<_FakeAlternatives> panel(
        WidgetTester tester, StaffSession staff) async {
      _size(tester, 420, 1100);
      final service = _FakeAlternatives();
      await tester.pumpWidget(_app(
        const Scaffold(
          body: SingleChildScrollView(
            child: OrderAlternativesPanel(
              orderId: 'o1',
              forStaff: true,
              staffDecision: true,
            ),
          ),
        ),
        [
          overrideStaffSession(staff),
          orderAlternativesServiceProvider.overrideWithValue(service),
          pendingOrderAlternativesProvider
              .overrideWith((ref, id) async => [_alt()]),
          adminOrderItemsProvider.overrideWith((ref, id) async* {
            yield [_item];
          }),
        ],
      ));
      await tester.pumpAndSettle();
      return service;
    }

    testWidgets('preparer sees a read-only pending substitute', (tester) async {
      await panel(tester, _preparer);
      expect(find.text('⏳ تم إرسال البديل — بانتظار موافقة المتلقي'),
          findsOneWidget);
      expect(find.text('بريل 2.5 كجم'), findsOneWidget);
      expect(find.text('اختيار'), findsNothing);
      expect(find.text('الإصرار على الصنف الأصلي'), findsNothing);
      expect(find.text('حذف المنتج من الطلب'), findsNothing);
      expect(find.byKey(const Key('resolve-qty-sub-1-plus')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('receiver resolves a partial substitute', (tester) async {
      final service = await panel(tester, _taker);
      expect(
        find.text('متوفر من الأصلي: 2 من 3 — مطلوب تبديل: 1 قطعة فقط'),
        findsOneWidget,
      );
      expect(find.textContaining('البديل المقترح: 1 قطعة — '), findsOneWidget);
      expect(find.byKey(const Key('kept-original-alt-1-plus')), findsOneWidget);
      await tester.tap(find.text('اختيار'));
      await tester.pumpAndSettle();
      expect(service.decisions, 1);
      expect(service.kept, 2);
      expect(service.subQty, 1);
      expect(tester.takeException(), isNull);
    });
  });

  group('activity log', () {
    test('edit diff covers add, cancel and quantity', () {
      OrderEditLine line(String id, int q, {String? existing}) => OrderEditLine(
            productId: id,
            productName: 'صنف $id',
            unitPrice: 10,
            quantity: q,
            existingItemId: existing,
          );
      final diff = diffOrderEdit(
        [line('a', 1, existing: '1'), line('b', 2, existing: '2')],
        [line('a', 3, existing: '1'), line('c', 2)],
      );
      expect(diff.map((e) => e.actionType), [
        OrderActivityType.qtyUpdated,
        OrderActivityType.itemCancelled,
        OrderActivityType.itemAdded,
      ]);
      expect(diff.last.details, 'إضافة 2 قطعة — صنف c');
      expect(activityRoleLabel(_preparer), 'محضر');
    });

    testWidgets('hidden when empty, under + إضافة صنف otherwise',
        (tester) async {
      final container = await _dashboard(
        tester,
        staff: testAdminStaffSession,
        orders: [_order('o1'), _order('o2', daily: 89)],
        logs: {
          'o2': [
            OrderActivityLog(
              id: 'l1',
              actionType: OrderActivityType.itemAdded,
              itemName: 'بريل',
              details: 'إضافة 2 قطعة — بريل',
              actorName: 'سارة',
              actorRole: 'متلقي',
              createdAt: DateTime(2026, 12, 29, 14, 5),
            ),
            const OrderActivityLog(
              id: 'l2',
              actionType: OrderActivityType.substituteRejected,
              itemName: 'بريل',
              details: 'رفض البديل والإصرار على الصنف الأصلي',
              actorName: 'سارة',
              actorRole: 'متلقي',
            ),
          ],
        },
      );
      container.read(selectedOrderIdProvider.notifier).state = 'o1';
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('add-order-item-button')), findsOneWidget);
      expect(find.byKey(const Key('order-activity-log')), findsNothing);
      expect(find.text('سجل حركات الطلب'), findsNothing);

      container.read(selectedOrderIdProvider.notifier).state = 'o2';
      await tester.pumpAndSettle();
      final log = find.byKey(const Key('order-activity-log'));
      expect(log, findsOneWidget);
      expect(
        tester.getTopLeft(log).dy,
        greaterThanOrEqualTo(tester
            .getBottomLeft(find.byKey(const Key('add-order-item-button')))
            .dy),
      );
      expect(find.textContaining('بواسطة سارة (متلقي)'), findsNWidgets(2));
      expect(find.text('إضافة'), findsOneWidget);
      expect(find.text('رفض بديل'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('payment method beside and under the cashier QR', (tester) async {
    _size(tester, 360, 800);
    final receipt = PrepReceipt(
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
      customerName: 'منى',
    );
    await tester.pumpWidget(_app(
      Scaffold(
        body: CashierCustomerQrCard(
          orderId: 'o1',
          paymentMethod: 'visa_on_delivery',
          loadReceipt: (_) async => receipt,
        ),
      ),
      const [],
    ));
    await tester.pumpAndSettle();
    expect(find.text('طريقة الدفع: فيزا عند الاستلام'), findsOneWidget);
    await tester.tap(find.byKey(const Key('cashier-customer-qr')));
    await tester.pumpAndSettle();
    final banner = find.byKey(const Key('cashier-qr-payment-dialog'));
    final qr =
        find.byKey(ValueKey('cashier-qr-250.0-${receipt.cashierQrPayload}'));
    expect(banner, findsOneWidget);
    expect(
        tester.getTopLeft(banner).dy, greaterThan(tester.getBottomLeft(qr).dy));
    expect(tester.takeException(), isNull);
  });

  group('my orders', () {
    final history = [
      _order('m1'),
      _order('m2', status: 'ready_for_delivery', daily: 80),
      _order('m3', status: 'delivered', daily: 70),
      _order('m4',
          status: 'cancelled',
          preparer: null,
          daily: 60,
          extra: {'cancelled_preparer_name': 'أحمد'}),
      _order('x1', preparer: 'محمود', daily: 50),
      _order('x2', preparer: 'أحمد علي', daily: 51),
    ];

    testWidgets('filters and strict ownership', (tester) async {
      _size(tester, 360, 900);
      Map<String, dynamic>? opened;
      await tester.pumpWidget(_app(
        Scaffold(
          body: PreparerMyOrdersView(
            staff: _preparer,
            onOpen: (o) => opened = o,
          ),
        ),
        [
          overrideStaffSession(_preparer),
          preparerOrdersLoaderProvider
              .overrideWithValue((staff, range) async => history),
        ],
      ));
      await tester.pumpAndSettle();
      expect(find.text('إجمالي: 4 | مكتمل: 1 | جاري: 2 | ملغي: 1'),
          findsOneWidget);
      expect(find.text('الكل (4)'), findsOneWidget);
      expect(find.byKey(const Key('my-order-x1')), findsNothing);
      expect(find.byKey(const Key('my-order-x2')), findsNothing);
      expect(find.text('#88'), findsOneWidget);
      expect(find.text('4 صنف'), findsWidgets);

      await tester.tap(find.byKey(const Key('my-orders-status-cancelled')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('my-order-m4')), findsOneWidget);
      expect(find.byKey(const Key('my-order-m1')), findsNothing);
      await tester.tap(find.byKey(const Key('my-order-m4')));
      expect(opened?['id'], 'm4');

      await tester.tap(find.byKey(const Key('my-orders-period-yesterday')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    test('date ranges', () {
      final now = DateTime(2026, 12, 29, 12);
      expect(myOrdersRange(MyOrdersPeriod.today, now: now).from,
          DateTime(2026, 12, 29, 6));
      final y = myOrdersRange(MyOrdersPeriod.yesterday, now: now);
      expect(y.from, DateTime(2026, 12, 28, 6));
      expect(y.to, DateTime(2026, 12, 29, 6));
      expect(myOrdersRange(MyOrdersPeriod.week, now: now).from,
          DateTime(2026, 12, 23, 6));
      expect(myOrdersRange(MyOrdersPeriod.all, now: now).from, isNull);
    });

    testWidgets('dashboard opens active and closed orders', (tester) async {
      final old = _order('old',
          status: 'delivered',
          daily: 12,
          at: DateTime.now().subtract(const Duration(days: 3)));
      await _dashboard(
        tester,
        staff: _preparer,
        orders: [_order('o1'), _order('x1', preparer: 'محمود', daily: 5)],
        history: [old],
        alts: [_alt()],
      );
      await tester.tap(find.byKey(const Key('my-orders-tab')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('my-orders-view')), findsOneWidget);
      expect(find.byKey(const Key('my-order-x1')), findsNothing);

      await tester.tap(find.byKey(const Key('my-order-o1')));
      await tester.pumpAndSettle();
      expect(
          find.byKey(const Key('substitute-readonly-banner')), findsOneWidget);
      expect(find.text('اختيار'), findsNothing);
      expect(find.byKey(const Key('my-order-readonly')), findsNothing);

      final all = find.byKey(const Key('my-orders-period-all'));
      await tester.ensureVisible(all);
      await tester.tap(all);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('my-order-old')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('my-order-readonly')), findsOneWidget);
      expect(find.byKey(const Key('add-order-item-button')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('invoices', () {
    final linked = _order('o1', status: 'delivered', extra: {
      'fujitsu_invoice_code': '92/9/101/291226',
      'invoice_has_mismatch': true,
      'invoice_mismatch_count': 2,
      'fujitsu_invoice_items': [
        {'barcode': '1', 'name': 'x', 'qty': 1, 'price': 5}
      ],
    });

    testWidgets('completed order keeps invoice actions', (tester) async {
      final container = await _dashboard(
        tester,
        staff: testAdminStaffSession,
        orders: [linked, _order('o2', status: 'delivered', daily: 3)],
      );
      container.read(selectedOrderIdProvider.notifier).state = 'o1';
      await tester.pumpAndSettle();
      expect(find.text('استخراج فاتورة السيستم'), findsOneWidget);
      expect(find.text('مقارنة الطلب بالفاتورة'), findsOneWidget);
      expect(find.byKey(const Key('invoice-match-hasDiff')), findsOneWidget);

      container.read(selectedOrderIdProvider.notifier).state = 'o2';
      await tester.pumpAndSettle();
      expect(find.text('تحديث / سحب الفاتورة من السيستم'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('pull links the invoice in place', (tester) async {
      _size(tester);
      final order = _order('o3', status: 'delivered');
      await tester.pumpWidget(_app(
        Scaffold(
          body: OrderInvoiceActions(
            order: order,
            report: true,
            refresh: (id) async => InvoiceRefreshResult(
              linked: true,
              order: {...order, 'fujitsu_invoice_code': '5/1/101/291226'},
            ),
          ),
        ),
        const [],
      ));
      expect(find.text('غير مربوط بفاتورة'), findsOneWidget);
      await tester.tap(find.text('سحب الفاتورة'));
      await tester.pumpAndSettle();
      expect(find.text('مطابق 100%'), findsOneWidget);
      expect(find.text('استخراج الفاتورة'), findsOneWidget);
      expect(find.text('مقارنة الطلب'), findsOneWidget);
    });

    testWidgets('report rows show invoice actions', (tester) async {
      _size(tester, 900, 700);
      await tester.pumpWidget(_app(
        Scaffold(
          body: ReportResultView(
            table: ReportTable(
              title: 'تقرير',
              summary: const [],
              columns: [
                for (var i = 0; i < 10; i++) ReportColumn('عمود $i'),
              ],
              rows: [
                [for (var i = 0; i < 10; i++) 'v$i'],
                [for (var i = 0; i < 10; i++) 'w$i'],
              ],
              rowOrderIds: const ['o1', 'o2'],
            ),
            invoiceOrders: {
              'o1': linked,
              'o2': _order('o2', status: 'delivered'),
            },
          ),
        ),
        const [],
      ));
      await tester.pumpAndSettle();
      expect(find.text('فاتورة 92/9/101/291226'), findsOneWidget);
      expect(
          find.byKey(const Key('report-extract-invoice-o1')), findsOneWidget);
      expect(
          find.byKey(const Key('report-compare-invoice-o1')), findsOneWidget);
      expect(find.byKey(const Key('report-pull-invoice-o2')), findsOneWidget);
      expect(find.text('غير مربوط بفاتورة'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('search has an all-dates toggle', (tester) async {
      _size(tester, 900, 700);
      await tester.pumpWidget(_app(
        const Scaffold(
          body: Wrap(children: [ReportInvoiceSearch(compact: true)]),
        ),
        const [],
      ));
      await tester.tap(find.byKey(const Key('report-search-all-dates')));
      await tester.pump();
      expect(
        tester
            .widget<FilterChip>(
                find.byKey(const Key('report-search-all-dates')))
            .selected,
        isTrue,
      );
    });

    test('search helpers', () {
      expect(parseCustomerCodeQuery('0045123'), 45123);
      expect(parseCustomerCodeQuery('01098765432'), isNull);
      expect(fujitsuInvoiceMatches('92/9/101/291226', '92'), isTrue);
      expect(fujitsuInvoiceMatches('92/9/101/291226', '9'), isFalse);
      expect(fujitsuInvoiceMatches('92/9/101/291226', '92/9'), isTrue);
      expect(RegExp(arabicInsensitivePattern('احمد')).hasMatch('أحمد'), isTrue);
    });
  });
}
