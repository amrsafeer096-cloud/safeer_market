/// «فحص الأسعار قبل الاعتماد»: the rules every promo program passes before
/// it may be written to Fujitsu.
library;

/// A discount at or above this is treated as a likely typo (19 for 119).
const promoExtremeDiscountPercent = 50.0;

enum PromoAuditKind {
  /// Offer ≤ 0 or not below the retail price — can never be approved.
  invalidPrice,

  /// `last_cost > 0` and the offer is below it (2-decimal comparison).
  belowCost,

  /// Discount ≥ [promoExtremeDiscountPercent].
  extremeDiscount,
}

double promoRound2(double value) => (value * 100).roundToDouble() / 100;

class PromoAuditCheck {
  const PromoAuditCheck({
    required this.kinds,
    required this.offer,
    required this.retail,
    required this.lastCost,
  });

  final Set<PromoAuditKind> kinds;
  final double offer;
  final double retail;
  final double? lastCost;

  bool get flagged => kinds.isNotEmpty;
  bool get isInvalid => kinds.contains(PromoAuditKind.invalidPrice);
  bool get isBelowCost => kinds.contains(PromoAuditKind.belowCost);
  bool get isExtreme => kinds.contains(PromoAuditKind.extremeDiscount);

  bool get hasCost => lastCost != null && lastCost! > 0;

  /// Offer minus cost (negative = loss per unit); null without a cost.
  double? get diffFromCost => hasCost ? promoRound2(offer - lastCost!) : null;

  double get discountPercent =>
      retail <= 0 ? 0 : ((retail - offer) / retail) * 100;

  /// 0 = invalid, 1 = below cost, 2 = extreme discount, 3 = clean.
  int get severity => isInvalid
      ? 0
      : isBelowCost
          ? 1
          : isExtreme
              ? 2
              : 3;
}

PromoAuditCheck auditPromoPrice({
  required double retail,
  required double offer,
  double? lastCost,
}) {
  final o = promoRound2(offer);
  final r = promoRound2(retail);
  final kinds = <PromoAuditKind>{};
  if (o <= 0 || (r > 0 && o >= r)) {
    kinds.add(PromoAuditKind.invalidPrice);
  } else {
    final cost = lastCost == null ? null : promoRound2(lastCost);
    if (cost != null && cost > 0 && o < cost) {
      kinds.add(PromoAuditKind.belowCost);
    }
    if (r > 0 && ((r - o) / r) * 100 >= promoExtremeDiscountPercent - 1e-9) {
      kinds.add(PromoAuditKind.extremeDiscount);
    }
  }
  return PromoAuditCheck(kinds: kinds, offer: o, retail: r, lastCost: lastCost);
}

/// Invalid first, then below cost by largest loss, then extreme discount by
/// deepest discount.
int comparePromoAudit(PromoAuditCheck a, PromoAuditCheck b) {
  final bySeverity = a.severity.compareTo(b.severity);
  if (bySeverity != 0) return bySeverity;
  if (a.isBelowCost) {
    return (a.diffFromCost ?? 0).compareTo(b.diffFromCost ?? 0);
  }
  return b.discountPercent.compareTo(a.discountPercent);
}
