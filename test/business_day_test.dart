import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/domain/business_day.dart';

void main() {
  group('BusinessDay', () {
    test('after 06:00 uses today 06:00', () {
      final now = DateTime(2026, 12, 5, 14, 30);
      expect(BusinessDay.start(now), DateTime(2026, 12, 5, 6));
      expect(BusinessDay.nextReset(now), DateTime(2026, 12, 6, 6));
    });

    test('before 06:00 uses yesterday 06:00', () {
      final now = DateTime(2026, 12, 5, 1, 0);
      expect(BusinessDay.start(now), DateTime(2026, 12, 4, 6));
      expect(BusinessDay.nextReset(now), DateTime(2026, 12, 5, 6));
    });

    test('exactly 06:00 starts the new business day', () {
      final now = DateTime(2026, 12, 5, 6, 0);
      expect(BusinessDay.start(now), DateTime(2026, 12, 5, 6));
    });
  });
}
