import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/core/theme/app_theme.dart';
import 'package:safeer_market/features/admin/domain/entities/order_status.dart';
import 'package:safeer_market/features/admin/domain/reports.dart';
import 'package:safeer_market/features/orders/data/order_edit_service.dart';
import 'package:safeer_market/features/orders/domain/order_editability.dart';
import 'package:safeer_market/features/orders/domain/order_payment.dart';
import 'package:safeer_market/features/orders/presentation/widgets/edit_order_sheet.dart';

class _FakeEditService implements OrderEditService {
  _FakeEditService(this.payment);

  final String? payment;
  final calls = <String>[];
  String? appliedPayment;
  String? updatedPayment;

  @override
  Future<void> beginEdit({
    required String orderId,
    required String startedBy,
  }) async =>
      calls.add('begin');

  @override
  Future<void> cancelEdit(String orderId) async => calls.add('cancel');

  @override
  Future<List<OrderEditLine>> fetchEditableItems(String orderId) async => [
        OrderEditLine(
          productId: 'p1',
          productName: 'لبن جهينة',
          unitPrice: 30,
          quantity: 2,
        ),
      ];

  @override
  Future<String?> fetchPaymentMethod(String orderId) async => payment;

  @override
  Future<void> applyEdit({
    required String orderId,
    required List<OrderEditLine> lines,
    String? paymentMethod,
  }) async {
    calls.add('apply');
    appliedPayment = paymentMethod;
  }

  @override
  Future<void> updatePaymentMethod({
    required String orderId,
    required String paymentMethod,
  }) async {
    calls.add('payment-only');
    updatedPayment = paymentMethod;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<bool?> _open(
  WidgetTester tester,
  _FakeEditService service, {
  bool allowPaymentChange = true,
}) async {
  tester.view.physicalSize = const Size(900, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  bool? saved;
  await tester.pumpWidget(ProviderScope(
    overrides: [orderEditServiceProvider.overrideWithValue(service)],
    child: MaterialApp(
      theme: AppTheme.light,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            key: const Key('open'),
            onPressed: () async => saved = await showEditOrderSheet(
              context,
              orderId: 'o1',
              startedBy: 'admin',
              deliveryFee: 15,
              allowPaymentChange: allowPaymentChange,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.byKey(const Key('open')));
  await tester.pumpAndSettle();
  return saved;
}

void main() {
  group('payment choices', () {
    test('canonical: cash and cash_on_delivery are the same method', () {
      expect(canonicalOrderPayment('cash_on_delivery'), 'cash');
      expect(canonicalOrderPayment(' CASH '), 'cash');
      expect(canonicalOrderPayment('card'), 'card');
      expect(canonicalOrderPayment(''), isNull);
      expect(canonicalOrderPayment(null), isNull);
    });

    test('labels match checkout / phone-order wording', () {
      expect(orderPaymentChoiceLabel('cash_on_delivery'), 'كاش عند الاستلام');
      expect(orderPaymentChoiceLabel('visa_on_delivery'), 'فيزا عند الاستلام');
      expect(orderPaymentChoiceLabel('card'), 'بطاقة بنكية (فيزا/ماستركارد)');
      expect(orderPaymentChoiceLabel('instapay'), 'إنستا باي (InstaPay)');
      expect(orderPaymentChoiceLabel('visa'), 'مدفوع بالفيزا');
    });

    test('a method staff cannot pick is kept as the first choice', () {
      expect(orderPaymentChoicesFor('cash_on_delivery').map((c) => c.value),
          ['cash', 'visa_on_delivery', 'card', 'instapay']);
      final withVisa = orderPaymentChoicesFor('visa');
      expect(withVisa.first.value, 'visa');
      expect(withVisa, hasLength(5));
    });
  });

  group('follow-up report', () {
    test('lists each order\'s payment method', () {
      final t = buildReport(
        ReportKind.followUp,
        [
          {
            'id': 'a1',
            'status': OrderStatus.pending.value,
            'created_at': DateTime(2026, 12, 6, 10).toIso8601String(),
            'payment_method': 'visa_on_delivery',
          },
        ],
        now: DateTime(2026, 12, 6, 11),
      );
      final column = t.columns.indexWhere((c) => c.label == 'طريقة الدفع');
      expect(column, isNonNegative);
      expect(t.rows.single[column], 'فيزا عند الاستلام');
    });
  });

  group('تعديل الطلب · طريقة الدفع', () {
    testWidgets('is pre-selected with the order\'s current method',
        (tester) async {
      await _open(tester, _FakeEditService('cash_on_delivery'));

      expect(find.byKey(const Key('edit-order-payment-section')),
          findsOneWidget);
      expect(
        tester
            .widget<ChoiceChip>(find.byKey(const Key('edit-order-payment-cash')))
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<ChoiceChip>(
                find.byKey(const Key('edit-order-payment-instapay')))
            .selected,
        isFalse,
      );
    });

    testWidgets('changing only the payment saves without touching the items',
        (tester) async {
      final service = _FakeEditService('cash_on_delivery');
      await _open(tester, service);

      await tester.tap(find.byKey(const Key('edit-order-payment-card')));
      await tester.pump();
      expect(find.byKey(const Key('edit-order-payment-change-note')),
          findsOneWidget);
      await tester.tap(find.byKey(const Key('confirm-order-edits')));
      await tester.pumpAndSettle();

      expect(service.calls, ['begin', 'payment-only']);
      expect(service.updatedPayment, 'card');
      expect(service.appliedPayment, isNull);
    });

    testWidgets('a cash_on_delivery order picking «كاش» is not a change',
        (tester) async {
      final service = _FakeEditService('cash_on_delivery');
      await _open(tester, service);

      await tester.tap(find.byKey(const Key('edit-order-payment-cash')));
      await tester.pump();
      expect(find.byKey(const Key('edit-order-payment-change-note')),
          findsNothing);
      await tester.tap(find.byKey(const Key('confirm-order-edits')));
      await tester.pumpAndSettle();

      // Nothing changed: the usual item save, no payment sent.
      expect(service.calls, ['begin', 'apply']);
      expect(service.appliedPayment, isNull);
    });

    testWidgets('customers never see the payment selector', (tester) async {
      await _open(
        tester,
        _FakeEditService('cash_on_delivery'),
        allowPaymentChange: false,
      );
      expect(find.byKey(const Key('edit-order-payment-section')),
          findsNothing);
    });
  });
}
