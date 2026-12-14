import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:safeer_market/core/theme/app_theme.dart';
import 'package:safeer_market/features/auth/presentation/providers/auth_providers.dart';
import 'package:safeer_market/features/auth/presentation/widgets/sign_in_prompt.dart';
import 'package:safeer_market/features/subscriptions/data/online_card_payment_service.dart';
import 'package:safeer_market/features/subscriptions/domain/pending_subscription.dart';
import 'package:safeer_market/features/subscriptions/domain/subscription.dart';
import 'package:safeer_market/features/subscriptions/presentation/providers/subscription_providers.dart';
import 'package:safeer_market/features/subscriptions/presentation/screens/paywall_screen.dart';
import 'package:safeer_market/features/subscriptions/presentation/screens/subscription_success_screen.dart';
import 'package:safeer_market/l10n/app_localizations.dart';

import 'test_helpers.dart';

class _FakeOnlineCardPaymentService implements OnlineCardPaymentService {
  _FakeOnlineCardPaymentService({
    this.statuses = const [PaymentStatus.success],
    this.checkoutError,
  });

  final List<PaymentStatus> statuses;
  final Object? checkoutError;
  final checkouts = <PaidTier>[];
  var statusChecks = 0;
  final paidOrders = <String>[];
  final verified = <({String id, String? indicator})>[];

  @override
  Future<OnlineCardCheckout> createCheckout({
    required PaidTier tier,
  }) async {
    checkouts.add(tier);
    if (checkoutError case final error?) throw error;
    return OnlineCardCheckout(
      transactionId: 'tx-1',
      sessionId: 'SESSIONTEST',
      checkoutJsUrl:
          'https://banquemisr.gateway.mastercard.com/static/checkout/checkout.min.js',
      gatewayUrl: 'https://banquemisr.gateway.mastercard.com',
      tier: tier,
    );
  }

  @override
  Future<OnlineCardCheckout> createOrderCheckout({
    required String orderId,
  }) async {
    if (checkoutError case final error?) throw error;
    return OnlineCardCheckout(
      transactionId: orderId,
      sessionId: 'SESSIONTEST',
      checkoutJsUrl:
          'https://banquemisr.gateway.mastercard.com/static/checkout/checkout.min.js',
      gatewayUrl: 'https://banquemisr.gateway.mastercard.com',
      orderId: orderId,
    );
  }

  @override
  Future<PaymentStatus> verifyPayment({
    required String transactionId,
    String? resultIndicator,
  }) async {
    verified.add((id: transactionId, indicator: resultIndicator));
    return statuses[(statusChecks++).clamp(0, statuses.length - 1)];
  }

  @override
  Future<void> markOrderPaidVisa(String orderId) async {
    paidOrders.add(orderId);
  }

  @override
  Future<PaymentStatus> fetchPaymentStatus(String transactionId) async =>
      statuses[(statusChecks++).clamp(0, statuses.length - 1)];

  @override
  Future<Subscription> fetchSubscription(String userId) async => Subscription(
        plan: SubscriptionPlan.pro,
        expiry: DateTime.now().add(const Duration(days: 30)),
      );

  @override
  Future<String> uploadSubscriptionReceipt({
    required String userId,
    required Uint8List bytes,
    required String fileName,
    required String contentType,
  }) async =>
      'https://example.com/receipt.png';

  @override
  Future<void> submitInstaPaySubscription({
    required PaidTier tier,
    required String receiptUrl,
  }) async {}

  @override
  Future<List<PendingSubscriptionRequest>> listPendingSubscriptions() async =>
      const [];

  @override
  Future<void> approveSubscriptionRequest(String userId) async {}
}

Future<({_FakeOnlineCardPaymentService service, StreamController<Uri> links})>
    _pumpPaywall(
  WidgetTester tester, {
  bool signedIn = true,
  List<PaymentStatus> statuses = const [PaymentStatus.success],
  Object? checkoutError,
}) async {
  final service = _FakeOnlineCardPaymentService(
    statuses: statuses,
    checkoutError: checkoutError,
  );
  final links = StreamController<Uri>.broadcast();
  addTearDown(links.close);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authRepositoryProvider.overrideWithValue(
          FakeAuthRepository(user: signedIn ? testUser : null),
        ),
        onlineCardPaymentServiceProvider.overrideWithValue(service),
        paymentReturnLinksProvider.overrideWith((ref) => links.stream),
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
        home: const PaywallScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (service: service, links: links);
}

Future<void> _payByCard(WidgetTester tester, PaidTier tier) async {
  final button = find.byKey(Key('subscribe-${tier.value}'));
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('payment-method-card')));
  await tester.pumpAndSettle();
}

void main() {
  group('OnlineCardPaymentService domain', () {
    test('PaymentFailure toString returns the message', () {
      expect(
        const PaymentFailure(onlineCardUnavailableAr).toString(),
        onlineCardUnavailableAr,
      );
    });

    test('OnlineCardCheckout carries session fields', () {
      const checkout = OnlineCardCheckout(
        transactionId: 'tx',
        sessionId: 'sess',
        checkoutJsUrl: 'https://example.com/checkout.min.js',
        gatewayUrl: 'https://example.com',
      );
      expect(checkout.sessionId, 'sess');
      expect(checkout.transactionId, 'tx');
    });
  });

  group('PaywallScreen', () {
    testWidgets('asks a guest to sign in before paying', (tester) async {
      await _pumpPaywall(tester, signedIn: false);
      await _payByCard(tester, PaidTier.vip);
      expect(find.byType(SignInPromptSheet), findsOneWidget);
    });

    testWidgets('starts a Hosted Checkout session for card', (tester) async {
      final pumped = await _pumpPaywall(tester);
      await _payByCard(tester, PaidTier.vip);
      // WebView route may not fully settle in tests; session must be created.
      expect(pumped.service.checkouts, [PaidTier.vip]);
    });

    testWidgets('shows a gateway unavailable message', (tester) async {
      await _pumpPaywall(
        tester,
        checkoutError: const PaymentFailure(onlineCardUnavailableAr),
      );
      await _payByCard(tester, PaidTier.prime);
      expect(find.textContaining('الدفع بالفيزا أونلاين'), findsWidgets);
    });

    testWidgets('opens success screen after a successful return link',
        (tester) async {
      final pumped = await _pumpPaywall(tester);
      pumped.service.checkouts.add(PaidTier.vip);
      // Simulate an in-flight checkout the return link can settle.
      // ignore: invalid_use_of_protected_member
      pumped.links.add(
        Uri.parse(
          'io.supabase.safeermarket://$paymentReturnHost'
          '?transaction_id=tx-1&resultIndicator=ok&status=success',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SubscriptionSuccessScreen), findsOneWidget);
    });
  });
}
