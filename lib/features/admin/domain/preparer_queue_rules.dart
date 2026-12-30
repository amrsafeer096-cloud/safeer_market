/// Preparer queue discipline for «حالة الطلب»: at most two unfinished orders,
/// no new work while one is overdue, and oldest-first claiming.
///
/// The SQL twin is `public.preparer_order_action`; the hub twin is
/// `local_hub/hub/preparer_queue.py`.
library;

import 'daily_order_number.dart';
import 'entities/order_status.dart';
import 'order_hold_switch.dart';
import 'order_prep_timer.dart';

const maxPreparerOrders = 2;

const preparerMaxOrdersMessage =
    '⛔ وصلت للحد الأقصى (طلبين كحد أقصى للمحضر) — يجب إنهاء أحد الطلبين الحاليين أولاً';

const preparerBusyMessage =
    'لديك طلب قيد التجهيز حالياً، بدّل الأوردر أولاً أو أتمّ تجهيزه قبل بدء طلب جديد';

const preparerAlreadyClaimedMessage =
    'تم استلام هذا الطلب بالفعل — تم تحديث قائمة الطلبات';

const fifoPriorityBadgeLabel = 'الأولوية الآن (الأقدم)';

/// `#10` from the daily number, else the short id shown on the card.
String queueOrderNumber(Map<String, dynamic> order) {
  final daily = storedDailyOrderNumber(order);
  if (daily != null) return '#$daily';
  final id = '${order['id'] ?? ''}';
  return '#${id.length >= 6 ? id.substring(0, 6) : id}';
}

String preparerOverdueMessage(Map<String, dynamic> order) =>
    '⛔ لديك طلب متأخر (${queueOrderNumber(order)}) — يجب إنهاؤه أولاً قبل تبديل أو استلام أي طلب آخر';

String fifoClaimMessage(Map<String, dynamic> oldest) =>
    'يجب استلام الطلب الأقدم أولاً (${queueOrderNumber(oldest)})';

String fifoLockedLabel(Map<String, dynamic> oldest) =>
    '🔒 ${fifoClaimMessage(oldest)}';

String fifoSnackMessage(Map<String, dynamic> oldest) =>
    'حسب أولوية الحضور، ${fifoClaimMessage(oldest)}';

enum PreparerBlockReason { overdue, maxOrders, busy, fifo, alreadyClaimed }

class PreparerBlock {
  const PreparerBlock(this.reason, this.message, {this.order});

  final PreparerBlockReason reason;
  final String message;

  /// The overdue order or the oldest waiting order behind this block.
  final Map<String, dynamic>? order;

  String get snackMessage => reason == PreparerBlockReason.fifo && order != null
      ? fifoSnackMessage(order!)
      : message;
}

String _status(Map<String, dynamic> order) =>
    OrderStatus.normalize('${order['status'] ?? ''}');

String _preparer(Map<String, dynamic> order) =>
    '${order['preparer_name'] ?? ''}'.trim();

DateTime? _time(Object? raw) {
  if (raw is DateTime) return raw;
  final text = raw?.toString().trim();
  if (text == null || text.isEmpty) return null;
  return DateTime.tryParse(text);
}

/// Unfinished prep owned by [preparerName]: active, switched or held.
/// Ownership is by name: reassignment rewrites `preparer_name` only.
bool isPreparerUnfinished(Map<String, dynamic> order, String preparerName) {
  final name = preparerName.trim();
  if (name.isEmpty || _preparer(order) != name) return false;
  if (order['prep_completed_at'] != null) return false;
  return _status(order) == OrderStatus.preparing.value;
}

bool _isFutureScheduled(Map<String, dynamic> order, DateTime now) {
  for (final key in const [
    'scheduled_at',
    'scheduled_for',
    'scheduled_delivery_at'
  ]) {
    final at = _time(order[key]);
    if (at != null && at.isAfter(now)) return true;
  }
  return false;
}

bool isWaitingForPreparer(Map<String, dynamic> order, DateTime now) =>
    _status(order) == OrderStatus.pending.value &&
    _preparer(order).isEmpty &&
    order['prep_completed_at'] == null &&
    !_isFutureScheduled(order, now);

/// `created_at ASC`, then `id ASC`.
int compareQueueOrder(Map<String, dynamic> a, Map<String, dynamic> b) {
  final at = _time(a['created_at']);
  final bt = _time(b['created_at']);
  if (at != null && bt != null) {
    final byTime = at.compareTo(bt);
    if (byTime != 0) return byTime;
  } else if (at != null) {
    return -1;
  } else if (bt != null) {
    return 1;
  }
  return '${a['id']}'.compareTo('${b['id']}');
}

List<Map<String, dynamic>> waitingQueue(
  Iterable<Map<String, dynamic>> orders,
  DateTime now,
) =>
    [
      for (final o in orders)
        if (isWaitingForPreparer(o, now)) o,
    ]..sort(compareQueueOrder);

Map<String, dynamic>? oldestWaitingOrder(
  Iterable<Map<String, dynamic>> orders,
  DateTime now,
) {
  final queue = waitingQueue(orders, now);
  return queue.isEmpty ? null : queue.first;
}

bool preparerOrderIsOverdue(Map<String, dynamic> order, DateTime now) =>
    order['is_overdue'] == true || orderIsDelayed(order, now: now);

/// Snapshot of one preparer's queue position.
class PreparerQueue {
  PreparerQueue(
    Iterable<Map<String, dynamic>> orders, {
    required this.preparerName,
    required this.now,
  })  : _orders = List.of(orders),
        waiting = waitingQueue(orders, now),
        owned = [
          for (final o in orders)
            if (isPreparerUnfinished(o, preparerName)) o,
        ]..sort(compareQueueOrder);

  final String preparerName;
  final DateTime now;
  final List<Map<String, dynamic>> _orders;
  final List<Map<String, dynamic>> waiting;
  final List<Map<String, dynamic>> owned;

  int get activeAndHeldCount => owned.length;

  Map<String, dynamic>? get oldest => waiting.isEmpty ? null : waiting.first;

  Map<String, dynamic>? get overdue {
    for (final o in owned) {
      if (preparerOrderIsOverdue(o, now)) return o;
    }
    return null;
  }

  bool isPriority(Map<String, dynamic> order) =>
      oldest != null && '${oldest!['id']}' == '${order['id']}';

  Map<String, dynamic>? find(String orderId) {
    for (final o in _orders) {
      if ('${o['id']}' == orderId) return o;
    }
    return null;
  }

  /// Overdue first, then the two-order cap.
  PreparerBlock? get workloadBlock {
    final late = overdue;
    if (late != null) {
      return PreparerBlock(
        PreparerBlockReason.overdue,
        preparerOverdueMessage(late),
        order: late,
      );
    }
    if (activeAndHeldCount >= maxPreparerOrders) {
      return const PreparerBlock(
        PreparerBlockReason.maxOrders,
        preparerMaxOrdersMessage,
      );
    }
    return null;
  }

  /// Null when [orderId] may be claimed now.
  PreparerBlock? claimBlock(String orderId) {
    final target = find(orderId);
    if (target == null || !isWaitingForPreparer(target, now)) {
      return const PreparerBlock(
        PreparerBlockReason.alreadyClaimed,
        preparerAlreadyClaimedMessage,
      );
    }
    final load = workloadBlock;
    if (load != null) return load;
    // One active order at a time: the current one must be switched first.
    for (final o in owned) {
      if (!orderIsSwitched(o)) {
        return PreparerBlock(PreparerBlockReason.busy, preparerBusyMessage,
            order: o);
      }
    }
    final first = oldest!;
    if ('${first['id']}' != orderId) {
      return PreparerBlock(PreparerBlockReason.fifo, fifoClaimMessage(first),
          order: first);
    }
    return null;
  }

  /// Null when the preparer may switch or hold [orderId].
  PreparerBlock? pauseBlock(String orderId) => workloadBlock;

  /// A preparer moving an order between preparers.
  PreparerBlock? reassignBlock(String orderId, String newPreparer) {
    final target = find(orderId);
    final me = preparerName.trim();
    if (newPreparer.trim() == me) return workloadBlock;
    if (target != null &&
        isPreparerUnfinished(target, me) &&
        preparerOrderIsOverdue(target, now)) {
      return PreparerBlock(
        PreparerBlockReason.overdue,
        preparerOverdueMessage(target),
        order: target,
      );
    }
    return null;
  }
}
