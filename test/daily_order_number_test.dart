import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/domain/daily_order_number.dart';
import 'package:safeer_market/features/admin/presentation/widgets/order_audit_widgets.dart';

void main() {
  test('daily numbers fill a Cairo day in created_at order', () {
    final orders = <Map<String, dynamic>>[
      {
        'id': 'b',
        'created_at': '2026-12-28T08:00:00Z',
      },
      {
        'id': 'a',
        'created_at': '2026-12-28T07:00:00Z',
      },
      {
        'id': 'c',
        'created_at': '2026-12-28T09:00:00Z',
        'daily_order_number': 2,
      },
    ];
    fillMissingDailyOrderNumbers(orders);
    expect(orders[1]['daily_order_number'], 1);
    expect(orders[2]['daily_order_number'], 2);
    expect(orders[0]['daily_order_number'], 3);
  });

  test('quick search matches daily number, hash, Arabic digits, and customer code',
      () {
    final order = {
      'id': '5204abcd-0000-0000-0000-000000000000',
      'daily_order_number': 12,
      'fujitsu_customer_no': 1045,
      'customer_name': 'منى',
      'customer_phone': '01000000000',
      'address_details': 'مدينة نصر',
    };
    expect(orderMatchesQuickSearch(order, '12'), isTrue);
    expect(orderMatchesQuickSearch(order, '#12'), isTrue);
    expect(orderMatchesQuickSearch(order, '١٢'), isTrue);
    expect(orderMatchesQuickSearch(order, '1045'), isTrue);
    expect(orderMatchesQuickSearch(order, '104'), isTrue);
    expect(orderMatchesQuickSearch(order, '99'), isFalse);
  });
}
