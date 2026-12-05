import '../loyalty_redemption.dart';

abstract class LoyaltyRepository {
  /// Current `profiles.loyalty_points` for [userId], or 0 when the row is missing.
  Future<int> fetchPoints(String userId);

  /// Live `profiles.loyalty_points` updates for [userId] (Realtime + initial).
  Stream<int> watchPoints(String userId);

  /// Adds [amount] to the user's balance and returns the new total.
  Future<int> addPoints({required String userId, required int amount});

  /// Recent ledger rows for the wallet history list.
  Future<List<LoyaltyTransaction>> fetchTransactions(
    String userId, {
    int limit = 40,
  });

  /// Admin-editable rates from `loyalty_settings` (falls back to defaults).
  Future<LoyaltySettings> fetchSettings();
}

/// Snapshot of `public.loyalty_settings`.
class LoyaltySettings {
  const LoyaltySettings({
    this.pointsPerEgpEarn = LoyaltyRates.pointsPerEgpEarn,
    this.pointsPerEgpRedeem = LoyaltyRates.pointsPerEgpRedeem,
    this.minRedeemPoints = LoyaltyRates.minRedeemPoints,
  });

  final int pointsPerEgpEarn;
  final int pointsPerEgpRedeem;
  final int minRedeemPoints;
}

class LoyaltyFailure implements Exception {
  const LoyaltyFailure(this.message);

  final String message;

  @override
  String toString() => message;
}
