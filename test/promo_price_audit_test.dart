import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/domain/promo_price_audit.dart';

void main() {
  test('19 instead of 119 is flagged as extreme even without a cost', () {
    final check = auditPromoPrice(retail: 125, offer: 19);
    expect(check.isExtreme, isTrue);
    expect(check.isBelowCost, isFalse);
    expect(check.hasCost, isFalse);
  });

  test('below cost compares 2-decimal values', () {
    expect(auditPromoPrice(retail: 20, offer: 14.999, lastCost: 15).flagged,
        isFalse);
    final below = auditPromoPrice(retail: 20, offer: 14.5, lastCost: 15);
    expect(below.isBelowCost, isTrue);
    expect(below.diffFromCost, -0.5);
  });

  test('exactly 50% discount is flagged, 49.9% is not', () {
    expect(auditPromoPrice(retail: 100, offer: 50).isExtreme, isTrue);
    expect(auditPromoPrice(retail: 100, offer: 50.1).flagged, isFalse);
  });

  test('offer <= 0 or >= retail is a hard error', () {
    expect(auditPromoPrice(retail: 10, offer: 0).isInvalid, isTrue);
    expect(auditPromoPrice(retail: 10, offer: 10).isInvalid, isTrue);
  });

  test('sort: invalid, then largest loss, then deepest discount', () {
    final checks = [
      auditPromoPrice(retail: 100, offer: 40),
      auditPromoPrice(retail: 100, offer: 90, lastCost: 95),
      auditPromoPrice(retail: 100, offer: 0),
      auditPromoPrice(retail: 100, offer: 60, lastCost: 80),
    ]..sort(comparePromoAudit);
    expect(checks.map((c) => c.severity), [0, 1, 1, 2]);
    expect(checks[1].diffFromCost, -20);
  });
}
