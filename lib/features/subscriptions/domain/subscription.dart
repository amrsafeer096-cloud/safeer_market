/// The plans a customer can be on, stored in `profiles.subscription_plan`.
enum SubscriptionPlan {
  free('free'),
  prime('prime'),
  pro('pro');

  const SubscriptionPlan(this.value);

  final String value;

  /// Anything missing or unrecognised counts as [free]. 'vip' (the payment
  /// backend's name for «سفير برو (VIP)») is [pro].
  static SubscriptionPlan fromValue(Object? value) {
    final text = value?.toString().trim().toLowerCase();
    if (text == 'vip') return pro;
    for (final plan in values) {
      if (plan.value == text) return plan;
    }
    return free;
  }
}

/// A customer's plan and when it lapses (`subscription_expiry`).
class Subscription {
  const Subscription({this.plan = SubscriptionPlan.free, this.expiry});

  static const free = Subscription();

  /// Reads `subscription_plan` (default 'free') and `subscription_expiry`.
  factory Subscription.fromJson(Map<String, dynamic> json) {
    final expiry = json['subscription_expiry'];
    return Subscription(
      plan: SubscriptionPlan.fromValue(json['subscription_plan']),
      expiry: switch (expiry) {
        final DateTime value => value,
        final String value => DateTime.tryParse(value.trim()),
        _ => null,
      },
    );
  }

  final SubscriptionPlan plan;

  /// Null means the plan doesn't lapse.
  final DateTime? expiry;

  /// The plan that applies at [now]: a lapsed paid plan is back to free.
  SubscriptionPlan activePlan([DateTime? now]) {
    if (plan == SubscriptionPlan.free) return plan;
    final expiry = this.expiry;
    if (expiry != null && !expiry.isAfter(now ?? DateTime.now())) {
      return SubscriptionPlan.free;
    }
    return plan;
  }

  bool isFree([DateTime? now]) => activePlan(now) == SubscriptionPlan.free;
}

/// A plan that can be bought, by the name the payment backend uses: «سفير برو
/// (VIP)» is 'vip' there and is stored as [SubscriptionPlan.pro].
enum PaidTier {
  vip('vip', SubscriptionPlan.pro),
  prime('prime', SubscriptionPlan.prime);

  const PaidTier(this.value, this.plan);

  final String value;
  final SubscriptionPlan plan;
}

/// `payment_transactions.status`.
enum PaymentStatus {
  pending,
  success,
  failed;

  static PaymentStatus fromValue(Object? value) => switch (value) {
        'success' => success,
        'failed' => failed,
        _ => pending,
      };
}

/// A started Hosted Checkout session for online card payment.
class OnlineCardCheckout {
  const OnlineCardCheckout({
    required this.transactionId,
    required this.sessionId,
    required this.checkoutJsUrl,
    required this.gatewayUrl,
    this.tier,
    this.orderId,
  });

  /// `payment_transactions.id` (also used as the MPGS order id).
  final String transactionId;

  /// MPGS Hosted Checkout `session.id`.
  final String sessionId;

  /// Absolute URL of `checkout.min.js` on the gateway host.
  final String checkoutJsUrl;

  /// Gateway origin, e.g. `https://banquemisr.gateway.mastercard.com`.
  final String gatewayUrl;

  /// Set for subscription checkouts; null for grocery order payments.
  final PaidTier? tier;

  /// Set for grocery order payments; null for subscriptions.
  final String? orderId;
}
