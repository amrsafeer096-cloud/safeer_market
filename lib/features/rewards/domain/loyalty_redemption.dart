import 'dart:convert';

/// What a balance is worth: every [pointsPerEgp] points = 1 EGP off.
/// Official rate: 100 points = 1 EGP; minimum redeem [minRedeemPoints].
class RedemptionQuote {
  const RedemptionQuote._({
    required this.points,
    required this.discountEgp,
    required this.pointsToDeduct,
    required this.remainingPoints,
  });

  factory RedemptionQuote.forPoints(
    int points, {
    int pointsPerEgp = RedemptionQuote.pointsPerEgp,
    int minRedeemPoints = RedemptionQuote.minRedeemPoints,
  }) {
    final balance = points < 0 ? 0 : points;
    final rate = pointsPerEgp < 1 ? 100 : pointsPerEgp;
    final minPts = minRedeemPoints < 1 ? 2500 : minRedeemPoints;
    if (balance < minPts) {
      return RedemptionQuote._(
        points: balance,
        discountEgp: 0,
        pointsToDeduct: 0,
        remainingPoints: balance,
      );
    }
    final discountEgp = balance ~/ rate;
    return RedemptionQuote._(
      points: balance,
      discountEgp: discountEgp,
      pointsToDeduct: discountEgp * rate,
      remainingPoints: balance % rate,
    );
  }

  /// Points deducted per 1 EGP discount (1% cashback).
  static const pointsPerEgp = 100;

  /// Minimum balance required before any redemption (25 EGP).
  static const minRedeemPoints = 2500;

  final int points;
  final int discountEgp;
  final int pointsToDeduct;
  final int remainingPoints;

  bool get canRedeem =>
      discountEgp >= 1 && pointsToDeduct >= minRedeemPoints;

  /// What the POS reads off the cashier's screen, e.g. SAFEER-025.
  String get barcodeData => 'SAFEER-${discountEgp.toString().padLeft(3, '0')}';
}

/// Official rates + helpers shared by wallet / checkout / admin.
abstract final class LoyaltyRates {
  static const pointsPerEgpEarn = 1;
  static const pointsPerEgpRedeem = RedemptionQuote.pointsPerEgp;
  static const minRedeemPoints = RedemptionQuote.minRedeemPoints;

  static double egpValueOf(int points) => points / pointsPerEgpRedeem;

  static int earnPreview(double eligibleItemsTotal) {
    if (eligibleItemsTotal <= 0) return 0;
    return eligibleItemsTotal.floor() * pointsPerEgpEarn;
  }

  static int maxRedeemablePoints(int balance, double itemsSubtotal) {
    if (balance < minRedeemPoints || itemsSubtotal <= 0) return 0;
    final maxByItems =
        (itemsSubtotal * pointsPerEgpRedeem).floor();
    final capped = balance < maxByItems ? balance : maxByItems;
    final stepped = (capped ~/ pointsPerEgpRedeem) * pointsPerEgpRedeem;
    return stepped < minRedeemPoints ? 0 : stepped;
  }
}

/// The customer's QR payload: {"user_id": ...}.
abstract final class CustomerLoyaltyCode {
  static String encode(String userId) => jsonEncode({'user_id': userId});

  static final _uuid = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    caseSensitive: false,
  );

  /// The user id in a scanned code, or null when it isn't one of ours.
  static String? decode(String? raw) {
    if (raw == null) return null;
    try {
      final data = jsonDecode(raw.trim());
      final userId = data is Map ? data['user_id'] : null;
      return userId is String && _uuid.hasMatch(userId.trim())
          ? userId.trim()
          : null;
    } on FormatException {
      return null;
    }
  }
}

/// A scanned customer, as the cashier sees them.
class LoyaltyCustomer {
  const LoyaltyCustomer({
    required this.userId,
    required this.points,
    this.fullName,
    this.phone,
  });

  final String userId;
  final int points;
  final String? fullName;
  final String? phone;
}

/// A confirmed redemption.
class LoyaltyRedemption {
  const LoyaltyRedemption({
    required this.pointsRedeemed,
    required this.discountEgp,
    required this.remainingPoints,
  });

  final int pointsRedeemed;
  final int discountEgp;
  final int remainingPoints;
}

/// One ledger row from `loyalty_transactions`.
class LoyaltyTransaction {
  const LoyaltyTransaction({
    required this.id,
    required this.type,
    required this.points,
    required this.createdAt,
    this.egpValue,
    this.note,
    this.expiresAt,
    this.orderId,
  });

  final String id;
  final String type;
  final int points;
  final double? egpValue;
  final String? note;
  final DateTime createdAt;
  final DateTime? expiresAt;
  final String? orderId;

  bool get isCredit => points > 0;
}
