/// How long an order may take to prepare, from the number of item lines.
///
/// The only place this formula lives (the SQL twin is
/// `calculate_allowed_prep_minutes`): every countdown, «متأخر» flag and
/// preparer report goes through it.
///
/// `10 + 2 × itemCount`, never under [minPrepMinutes] and never over
/// [maxPrepMinutes]: 1 item → 12, 3 → 16, 10 → 30, 18 or more → 45.
library;

const basePrepMinutes = 10;
const perItemPrepMinutes = 2;
const minPrepMinutes = 10;
const maxPrepMinutes = 45;

/// Minutes a preparer is allowed for an order of [itemCount] distinct lines.
int calculateAllowedPrepMinutes(int itemCount) =>
    (basePrepMinutes + (itemCount * perItemPrepMinutes))
        .clamp(minPrepMinutes, maxPrepMinutes);

/// [calculateAllowedPrepMinutes] as a [Duration].
Duration allowedPrepDuration(int itemCount) =>
    Duration(minutes: calculateAllowedPrepMinutes(itemCount));

/// «الوقت المسموح: 16 د».
String allowedPrepLabel(int allowedMinutes) =>
    'الوقت المسموح: $allowedMinutes د';

int _asInt(Object? value) => switch (value) {
      final int n => n,
      final num n => n.round(),
      final String t => int.tryParse(t.trim()) ?? 0,
      _ => 0,
    };

/// Number of `order_items` lines of an `orders` row.
///
/// Reads, in order: the stored `prep_item_count` of a finished prep (the
/// count the order was judged on), an embedded `order_items(count)` /
/// `order_items(...)` from the query, then `item_count`. Rows carrying none
/// of them count as 0 lines (the 10-minute minimum).
int orderItemCount(Map<String, dynamic> order) {
  if (order['prep_completed_at'] != null) {
    final stored = _asInt(order['prep_item_count']);
    if (stored > 0) return stored;
  }
  final embedded = order['order_items'];
  if (embedded is List && embedded.isNotEmpty) {
    final first = embedded.first;
    // `select('*, order_items(count)')` answers [{count: n}].
    if (first is Map && first.containsKey('count') && embedded.length == 1) {
      return _asInt(first['count']);
    }
    return embedded.length;
  }
  if (embedded is List) return 0;
  final count = _asInt(order['item_count']);
  if (count > 0) return count;
  return _asInt(order['prep_item_count']);
}

/// Allowed prep minutes of an `orders` row.
int orderAllowedPrepMinutes(Map<String, dynamic> order) =>
    calculateAllowedPrepMinutes(orderItemCount(order));
