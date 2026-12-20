import 'entities/order_status.dart';
import 'order_hold_switch.dart';
import 'prep_time.dart';

/// Sentinel for the status filter: new/preparing orders over their allowed
/// prep time ([PrepCountdown.total]).
const delayedOrderFilter = '__delayed__';

/// Sentinel for «نشط»: جديد + متأخر + تحضير + للطيار combined.
const activeOrderFilter = '__active__';

bool orderIsActive(Map<String, dynamic> order) {
  final status = OrderStatus.normalize('${order['status'] ?? ''}');
  return status == OrderStatus.pending.value ||
      status == OrderStatus.preparing.value ||
      status == OrderStatus.readyForDelivery.value;
}

DateTime? _stamp(Object? raw) =>
    raw == null ? null : DateTime.tryParse('$raw')?.toLocal();

/// When a delivered / cancelled order closed: the stamped `delivered_at` /
/// `cancelled_at`, else `updated_at` (orders closed before the stamps
/// existed). Null while the order is still open.
DateTime? orderClosedAt(Map<String, dynamic> order) {
  final status = OrderStatus.normalize('${order['status'] ?? ''}');
  if (status == OrderStatus.delivered.value) {
    return _stamp(order['delivered_at']) ?? _stamp(order['updated_at']);
  }
  if (status == OrderStatus.cancelled.value) {
    return _stamp(order['cancelled_at']) ?? _stamp(order['updated_at']);
  }
  return null;
}

/// From `created_at` to the closing time (frozen) or [now] (live); never
/// negative. Null without a `created_at`.
Duration? orderElapsed(Map<String, dynamic> order, DateTime now) {
  final created = _stamp(order['created_at']);
  if (created == null) return null;
  final end = orderClosedAt(order) ?? now;
  final diff = end.difference(created);
  return diff.isNegative ? Duration.zero : diff;
}

/// `40 دقيقة` or `1 س 5 د (65 دقيقة)`.
String orderDurationLabel(Duration d) {
  final minutes = d.inMinutes;
  if (minutes < 60) return '$minutes دقيقة';
  return '${d.inHours} س ${minutes.remainder(60)} د ($minutes دقيقة)';
}

/// The colour band of the prep countdown bar.
enum PrepBand {
  /// More than half of the allowed time left.
  green,

  /// Half → a quarter of the allowed time left.
  yellow,

  /// Under a quarter left.
  lightRed,

  /// Past the allowed time: overtime.
  overdue,
}

/// The prep clock of an order, from its `created_at`, running for the time
/// allowed by [calculateAllowedPrepMinutes] (10 min + 2 per item, max 45).
class PrepCountdown {
  const PrepCountdown._(this.elapsed, this.total);

  /// [itemCount] item lines decide the allowed time.
  factory PrepCountdown.since(
    DateTime createdAt,
    DateTime now, {
    int itemCount = 0,
    Duration holdExcluded = Duration.zero,
  }) {
    final elapsed = now.difference(createdAt) - holdExcluded;
    return PrepCountdown._(
      elapsed.isNegative ? Duration.zero : elapsed,
      allowedPrepDuration(itemCount),
    );
  }

  /// Time since the order was placed (never negative).
  final Duration elapsed;

  /// Allowed prep time of this order.
  final Duration total;

  /// [total] in whole minutes (what the screens show).
  int get allowedMinutes => total.inMinutes;

  /// Seconds left; negative once the order is late.
  int get remainingSeconds => total.inSeconds - elapsed.inSeconds;

  bool get isOverdue => remainingSeconds < 0;

  PrepBand get band {
    if (isOverdue) return PrepBand.overdue;
    final seconds = elapsed.inSeconds;
    final allowed = total.inSeconds;
    if (seconds * 2 < allowed) return PrepBand.green;
    if (seconds * 4 < allowed * 3) return PrepBand.yellow;
    return PrepBand.lightRed;
  }

  /// How much of the bar is filled: the time left, or all of it when late.
  double get fraction =>
      isOverdue ? 1 : remainingSeconds / total.inSeconds;

  /// `MM:SS` left, or `-MM:SS` of overtime.
  String get label {
    final seconds = remainingSeconds.abs();
    final minutes = (seconds ~/ 60).toString().padLeft(2, '0');
    final rest = (seconds % 60).toString().padLeft(2, '0');
    return '${isOverdue ? '-' : ''}$minutes:$rest';
  }

  /// «الوقت المسموح: 16 د».
  String get allowedLabel => allowedPrepLabel(allowedMinutes);
}

DateTime? _createdAt(Map<String, dynamic> order) =>
    DateTime.tryParse('${order['created_at'] ?? ''}');

/// Whether the prep clock is running for [order]: new or preparing and the
/// prep not yet completed.
bool orderRunsPrepClock(Map<String, dynamic> order) {
  final status = OrderStatus.normalize('${order['status'] ?? ''}');
  if (status != OrderStatus.pending.value &&
      status != OrderStatus.preparing.value) {
    return false;
  }
  if (order['prep_completed_at'] != null) return false;
  return _createdAt(order) != null;
}

/// The countdown of [order], or null when its clock isn't running.
///
/// Official hold seconds ([orderHoldSeconds]) are excluded so punctuality
/// and the visible timer never penalize Admin/Reception hold time.
PrepCountdown? orderPrepCountdown(Map<String, dynamic> order, DateTime now) {
  if (!orderRunsPrepClock(order)) return null;
  final holdSecs = orderHoldSeconds(order, now);
  return PrepCountdown.since(
    _createdAt(order)!,
    now,
    itemCount: orderItemCount(order),
    holdExcluded: Duration(seconds: holdSecs),
  );
}

/// New/preparing for longer than its allowed prep time: listed under «متأخر».
bool orderIsDelayed(Map<String, dynamic> order, {DateTime? now}) =>
    orderPrepCountdown(order, now ?? DateTime.now())?.isOverdue ?? false;

/// Whether [order] belongs to the status filter [filter] (null = all, the
/// [delayedOrderFilter] sentinel, or a status value in either spelling).
bool orderMatchesFilter(
  Map<String, dynamic> order,
  String? filter, {
  DateTime? now,
}) {
  if (filter == null) return true;
  if (filter == delayedOrderFilter) return orderIsDelayed(order, now: now);
  if (filter == activeOrderFilter) return orderIsActive(order);
  return OrderStatus.normalize('${order['status'] ?? ''}') ==
      OrderStatus.normalize(filter);
}
