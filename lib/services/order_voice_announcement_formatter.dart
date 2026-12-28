/// Builds short Arabic spoken lines for reception and preparer alerts.
class OrderVoiceAnnouncementFormatter {
  const OrderVoiceAnnouncementFormatter._();

  static const warehouseReason = 'بانتظار صنف من المخزن';

  /// Last 3–4 digits of a Fujitsu / receipt number, otherwise the tail of the id.
  static String shortOrderNumber(Map<String, dynamic> order) {
    final raw =
        '${order['fujitsu_order_id'] ?? order['pos_receipt_number'] ?? ''}'
            .trim();
    final digits = raw.replaceAll(RegExp(r'\D'), '');
    if (digits.length >= 3) {
      return digits.length <= 4 ? digits : digits.substring(digits.length - 4);
    }
    if (raw.isNotEmpty) return raw;
    final id = '${order['id'] ?? ''}'.trim();
    if (id.length <= 4) return id;
    return id.substring(id.length - 4);
  }

  /// First two name parts so a long staff name stays quick to hear.
  static String spokenName(String? name) {
    final parts = (name ?? '')
        .trim()
        .split(RegExp(r'\s+'))
        .where((part) => part.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '';
    if (parts.length == 1) return parts.first;
    return '${parts[0]} ${parts[1]}';
  }

  static String _by(String? actor) {
    final name = spokenName(actor);
    return name.isEmpty ? '' : '، بواسطة $name';
  }

  static String _withOrder(String phrase, String orderNum, bool include) {
    if (!include || orderNum.trim().isEmpty) return phrase;
    return '$phrase، أوردر $orderNum';
  }

  static bool isWarehouseReason(String? reason) {
    final text = (reason ?? '').trim();
    return text.contains(warehouseReason);
  }

  static String newOrder({
    String orderNum = '',
    bool includeOrderNumber = false,
  }) =>
      _withOrder('طلب جديد', orderNum, includeOrderNumber);

  static String itemSubstituted({
    String orderNum = '',
    String? actor,
    bool includeOrderNumber = false,
  }) =>
      _withOrder('تبديل صنف${_by(actor)}', orderNum, includeOrderNumber);

  static String waitingWarehouse({
    String orderNum = '',
    String? actor,
    bool switched = false,
    bool includeOrderNumber = false,
  }) {
    final base = switched
        ? 'تبديل بانتظار المخزن${_by(actor)}'
        : 'بانتظار صنف من المخزن${_by(actor)}';
    return _withOrder(base, orderNum, includeOrderNumber);
  }

  static String substituteRejected({
    String orderNum = '',
    String? actor,
    bool includeOrderNumber = false,
  }) =>
      _withOrder(
        'رفض البديل، إحضار الصنف الأصلي${_by(actor)}',
        orderNum,
        includeOrderNumber,
      );

  static String itemCancelled({
    String orderNum = '',
    String? actor,
    bool includeOrderNumber = false,
  }) =>
      _withOrder('إلغاء صنف${_by(actor)}', orderNum, includeOrderNumber);

  static String itemAdded({
    String orderNum = '',
    String? actor,
    bool includeOrderNumber = false,
  }) =>
      _withOrder('إضافة صنف${_by(actor)}', orderNum, includeOrderNumber);

  static String orderReassigned({
    String orderNum = '',
    required String newPreparer,
    bool includeOrderNumber = false,
  }) {
    final to = spokenName(newPreparer);
    final target = to.isEmpty ? newPreparer.trim() : to;
    return _withOrder('تحويل أوردر إلى $target', orderNum, includeOrderNumber);
  }

  static String orderPrepared({
    String orderNum = '',
    String? actor,
    bool includeOrderNumber = false,
  }) =>
      _withOrder('تم تجهيز الأوردر${_by(actor)}', orderNum, includeOrderNumber);

  static String orderCancelled({
    String orderNum = '',
    String? actor,
    bool includeOrderNumber = false,
  }) =>
      _withOrder('إلغاء أوردر${_by(actor)}', orderNum, includeOrderNumber);

  static String prepStarted({
    String orderNum = '',
    String? actor,
    bool includeOrderNumber = false,
  }) =>
      _withOrder('بدأ التحضير${_by(actor)}', orderNum, includeOrderNumber);

  static String assignedToMe({
    String orderNum = '',
    bool includeOrderNumber = false,
  }) =>
      _withOrder('أوردر جديد لك', orderNum, includeOrderNumber);

  static String transferredToMe({
    String orderNum = '',
    String? actor,
    bool includeOrderNumber = false,
  }) =>
      _withOrder('تحويل أوردر إليك${_by(actor)}', orderNum, includeOrderNumber);

  static String warehouseProvided({
    String orderNum = '',
    bool includeOrderNumber = false,
  }) =>
      _withOrder('تم توفير الصنف من المخزن', orderNum, includeOrderNumber);

  static String statusUpdated({
    String orderNum = '',
    String? actor,
    bool includeOrderNumber = false,
  }) =>
      _withOrder(
        'تم تحديث حالة الأوردر${_by(actor)}',
        orderNum,
        includeOrderNumber,
      );

  static const testSample = 'تبديل صنف، بواسطة أحمد';
}

/// One detected staff event, before role filtering.
class OrderVoiceEvent {
  const OrderVoiceEvent({
    required this.key,
    required this.orderId,
    required this.kind,
    this.actorName,
    this.actorStaffId,
    this.preparerName,
    this.previousPreparerName,
    this.reason,
    this.orderNum = '',
    this.orderSource,
  });

  final String key;
  final String orderId;
  final OrderVoiceKind kind;
  final String? actorName;
  final String? actorStaffId;
  final String? preparerName;
  final String? previousPreparerName;
  final String? reason;
  final String orderNum;
  final String? orderSource;
}

enum OrderVoiceKind {
  newOrder,
  itemAdded,
  itemSubstituted,
  substituteRejected,
  itemCancelled,
  waitingWarehouse,
  warehouseProvided,
  reassigned,
  prepared,
  cancelled,
  prepStarted,
  statusUpdated,
}

class OrderVoicePhrase {
  const OrderVoicePhrase(this.key, this.text);
  final String key;
  final String text;
}

/// Turns detected events into the line this staff member should hear.
class OrderVoiceRouter {
  const OrderVoiceRouter._();

  static OrderVoicePhrase? phraseFor({
    required OrderVoiceEvent event,
    required String staffName,
    required String staffId,
    required bool reception,
    required bool preparer,
    required bool announcePrepStart,
    bool includeOrderNumber = false,
  }) {
    final me = staffName.trim();
    final actor = (event.actorName ?? '').trim();
    final actorId = (event.actorStaffId ?? '').trim();
    if (actorId.isNotEmpty && actorId == staffId) return null;
    if (actor.isNotEmpty && actor == me) return null;

    final assigned = (event.preparerName ?? '').trim();
    final previous = (event.previousPreparerName ?? '').trim();
    final mine = assigned.isNotEmpty && assigned == me;
    final wasMine = previous.isNotEmpty && previous == me;
    final unassigned = assigned.isEmpty;

    if (preparer && !reception) {
      return _preparerPhrase(
        event: event,
        mine: mine,
        wasMine: wasMine,
        unassigned: unassigned,
        includeOrderNumber: includeOrderNumber,
      );
    }
    if (!reception) return null;
    return _receptionPhrase(
      event: event,
      announcePrepStart: announcePrepStart,
      includeOrderNumber: includeOrderNumber,
    );
  }

  static OrderVoicePhrase? _receptionPhrase({
    required OrderVoiceEvent event,
    required bool announcePrepStart,
    required bool includeOrderNumber,
  }) {
    final num = event.orderNum;
    final actor = event.actorName;
    final text = switch (event.kind) {
      OrderVoiceKind.newOrder => OrderVoiceAnnouncementFormatter.newOrder(
          orderNum: num,
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.itemAdded => OrderVoiceAnnouncementFormatter.itemAdded(
          orderNum: num,
          actor: actor,
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.itemSubstituted =>
        OrderVoiceAnnouncementFormatter.itemSubstituted(
          orderNum: num,
          actor: actor,
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.substituteRejected =>
        OrderVoiceAnnouncementFormatter.substituteRejected(
          orderNum: num,
          actor: actor,
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.itemCancelled =>
        OrderVoiceAnnouncementFormatter.itemCancelled(
          orderNum: num,
          actor: actor,
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.waitingWarehouse =>
        OrderVoiceAnnouncementFormatter.waitingWarehouse(
          orderNum: num,
          actor: actor,
          switched: (event.reason ?? '').contains('تبديل') ||
              event.reason == 'switch',
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.warehouseProvided =>
        OrderVoiceAnnouncementFormatter.warehouseProvided(
          orderNum: num,
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.reassigned =>
        OrderVoiceAnnouncementFormatter.orderReassigned(
          orderNum: num,
          newPreparer: event.preparerName ?? '',
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.prepared => OrderVoiceAnnouncementFormatter.orderPrepared(
          orderNum: num,
          actor: actor,
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.cancelled => OrderVoiceAnnouncementFormatter.orderCancelled(
          orderNum: num,
          actor: actor,
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.prepStarted => announcePrepStart
          ? OrderVoiceAnnouncementFormatter.prepStarted(
              orderNum: num,
              actor: actor,
              includeOrderNumber: includeOrderNumber,
            )
          : null,
      OrderVoiceKind.statusUpdated => null,
    };
    if (text == null || text.trim().isEmpty) return null;
    return OrderVoicePhrase(event.key, text);
  }

  static OrderVoicePhrase? _preparerPhrase({
    required OrderVoiceEvent event,
    required bool mine,
    required bool wasMine,
    required bool unassigned,
    required bool includeOrderNumber,
  }) {
    final num = event.orderNum;
    final actor = event.actorName;
    final visible =
        mine || wasMine || (unassigned && event.kind == OrderVoiceKind.newOrder);
    if (!visible && event.kind != OrderVoiceKind.reassigned) return null;

    final text = switch (event.kind) {
      OrderVoiceKind.newOrder when unassigned || mine =>
        OrderVoiceAnnouncementFormatter.assignedToMe(
          orderNum: num,
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.reassigned when mine && !wasMine =>
        OrderVoiceAnnouncementFormatter.transferredToMe(
          orderNum: num,
          actor: actor,
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.itemAdded when mine =>
        OrderVoiceAnnouncementFormatter.itemAdded(
          orderNum: num,
          actor: actor,
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.itemSubstituted when mine =>
        OrderVoiceAnnouncementFormatter.itemSubstituted(
          orderNum: num,
          actor: actor,
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.substituteRejected when mine =>
        OrderVoiceAnnouncementFormatter.substituteRejected(
          orderNum: num,
          actor: actor,
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.itemCancelled when mine =>
        OrderVoiceAnnouncementFormatter.itemCancelled(
          orderNum: num,
          actor: actor,
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.waitingWarehouse when mine =>
        OrderVoiceAnnouncementFormatter.waitingWarehouse(
          orderNum: num,
          actor: actor,
          switched: (event.reason ?? '').contains('تبديل') ||
              event.reason == 'switch',
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.warehouseProvided when mine =>
        OrderVoiceAnnouncementFormatter.warehouseProvided(
          orderNum: num,
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.cancelled when mine || wasMine =>
        OrderVoiceAnnouncementFormatter.orderCancelled(
          orderNum: num,
          actor: actor,
          includeOrderNumber: includeOrderNumber,
        ),
      OrderVoiceKind.statusUpdated when mine =>
        OrderVoiceAnnouncementFormatter.statusUpdated(
          orderNum: num,
          actor: actor,
          includeOrderNumber: includeOrderNumber,
        ),
      _ => null,
    };
    if (text == null || text.trim().isEmpty) return null;
    return OrderVoicePhrase(event.key, text);
  }
}

/// Diffs two live order snapshots into voice events. The first snapshot
/// only seeds state and does not announce.
class OrderVoiceDiff {
  OrderVoiceDiff();

  final Map<String, _OrderSnap> _seen = {};
  var _primed = false;

  List<OrderVoiceEvent> diff(List<Map<String, dynamic>> orders) {
    final next = <String, _OrderSnap>{
      for (final order in orders) '${order['id']}': _OrderSnap.from(order),
    };
    if (!_primed) {
      _seen
        ..clear()
        ..addAll(next);
      _primed = true;
      return const [];
    }
    final events = <OrderVoiceEvent>[];
    for (final entry in next.entries) {
      final prev = _seen[entry.key];
      final cur = entry.value;
      if (prev == null) {
        if (cur.status == 'pending') {
          events.add(cur.event(OrderVoiceKind.newOrder, 'new:${cur.id}'));
        }
        continue;
      }
      events.addAll(_changes(prev, cur));
    }
    _seen
      ..clear()
      ..addAll(next);
    return events;
  }

  List<OrderVoiceEvent> _changes(_OrderSnap prev, _OrderSnap cur) {
    final out = <OrderVoiceEvent>[];
    if (prev.status != 'cancelled' && cur.status == 'cancelled') {
      out.add(cur.event(
        OrderVoiceKind.cancelled,
        'cancel:${cur.id}',
        actor: cur.actorForCancel(prev),
        previousPreparer: prev.preparer,
      ));
    }
    if (prev.preparer != cur.preparer && cur.preparer.isNotEmpty) {
      if (prev.status == 'pending' && cur.status == 'preparing') {
        out.add(cur.event(
          OrderVoiceKind.prepStarted,
          'start:${cur.id}:${cur.preparer}',
          actor: cur.preparer,
        ));
      } else if (prev.preparer.isNotEmpty || prev.status == 'preparing') {
        out.add(cur.event(
          OrderVoiceKind.reassigned,
          'reassign:${cur.id}:${cur.preparer}',
          actor: cur.changedBy,
          previousPreparer: prev.preparer,
        ));
      }
    } else if (prev.status == 'pending' && cur.status == 'preparing') {
      out.add(cur.event(
        OrderVoiceKind.prepStarted,
        'start:${cur.id}:${cur.preparer}',
        actor: cur.preparer,
      ));
    }
    if (!prev.prepDone && cur.prepDone) {
      out.add(cur.event(
        OrderVoiceKind.prepared,
        'ready:${cur.id}',
        actor: cur.preparer,
      ));
    }
    final warehouse = OrderVoiceAnnouncementFormatter.isWarehouseReason(
          cur.switchReason,
        ) ||
        OrderVoiceAnnouncementFormatter.isWarehouseReason(cur.holdReason);
    final wasWarehouse = OrderVoiceAnnouncementFormatter.isWarehouseReason(
          prev.switchReason,
        ) ||
        OrderVoiceAnnouncementFormatter.isWarehouseReason(prev.holdReason);
    if (warehouse && !wasWarehouse) {
      out.add(cur.event(
        OrderVoiceKind.waitingWarehouse,
        'warehouse:${cur.id}:${cur.switchReason}|${cur.holdReason}',
        actor: cur.switchedBy.isNotEmpty ? cur.switchedBy : cur.preparer,
        reason: cur.switched && !prev.switched ? 'switch' : cur.holdReason,
      ));
    } else if (wasWarehouse && !warehouse && cur.status != 'cancelled') {
      out.add(cur.event(
        OrderVoiceKind.warehouseProvided,
        'warehouse-done:${cur.id}',
        actor: cur.preparer,
      ));
    }
    final itemActor = cur.itemsUpdatedBy.isNotEmpty
        ? cur.itemsUpdatedBy
        : cur.taker;
    if (cur.itemCount > prev.itemCount) {
      out.add(cur.event(
        OrderVoiceKind.itemAdded,
        'add:${cur.id}:${cur.itemCount}:${cur.itemsUpdated}',
        actor: itemActor,
      ));
    } else if (cur.itemCount < prev.itemCount) {
      out.add(cur.event(
        OrderVoiceKind.itemCancelled,
        'remove:${cur.id}:${cur.itemCount}:${cur.itemsUpdated}',
        actor: itemActor.isNotEmpty ? itemActor : cur.preparer,
      ));
    } else if (cur.itemsUpdated.isNotEmpty &&
        cur.itemsUpdated != prev.itemsUpdated) {
      out.add(cur.event(
        OrderVoiceKind.itemSubstituted,
        'edit:${cur.id}:${cur.itemsUpdated}',
        actor: itemActor,
      ));
    }
    return out;
  }
}

class _OrderSnap {
  _OrderSnap({
    required this.id,
    required this.status,
    required this.preparer,
    required this.taker,
    required this.changedBy,
    required this.switchedBy,
    required this.switchReason,
    required this.holdReason,
    required this.switched,
    required this.prepDone,
    required this.itemCount,
    required this.itemsUpdated,
    required this.itemsUpdatedBy,
    required this.source,
    required this.orderNum,
  });

  final String id;
  final String status;
  final String preparer;
  final String taker;
  final String changedBy;
  final String switchedBy;
  final String switchReason;
  final String holdReason;
  final bool switched;
  final bool prepDone;
  final int itemCount;
  final String itemsUpdated;
  final String itemsUpdatedBy;
  final String source;
  final String orderNum;

  factory _OrderSnap.from(Map<String, dynamic> order) {
    String text(String key) => '${order[key] ?? ''}'.trim();
    return _OrderSnap(
      id: '${order['id']}',
      status: text('status'),
      preparer: text('preparer_name'),
      taker: text('taker_name'),
      changedBy: text('last_preparer_changed_by'),
      switchedBy: text('last_switched_by'),
      switchReason: text('switch_reason'),
      holdReason: text('hold_reason'),
      switched: order['is_switched'] == true,
      prepDone: order['prep_completed_at'] != null,
      itemCount: _count(order),
      itemsUpdated: text('items_updated_at'),
      itemsUpdatedBy: text('items_updated_by'),
      source: text('order_source'),
      orderNum: OrderVoiceAnnouncementFormatter.shortOrderNumber(order),
    );
  }

  static int _count(Map<String, dynamic> order) {
    final embedded = order['order_items'];
    if (embedded is List && embedded.isNotEmpty) {
      final first = embedded.first;
      if (first is Map && first['count'] is num) {
        return (first['count'] as num).toInt();
      }
      return embedded.length;
    }
    final stored = order['item_count'] ?? order['prep_item_count'];
    if (stored is num) return stored.toInt();
    return int.tryParse('$stored') ?? 0;
  }

  String actorForCancel(_OrderSnap prev) {
    if (taker.isNotEmpty) return taker;
    return prev.taker;
  }

  OrderVoiceEvent event(
    OrderVoiceKind kind,
    String key, {
    String? actor,
    String? previousPreparer,
    String? reason,
  }) {
    return OrderVoiceEvent(
      key: key,
      orderId: id,
      kind: kind,
      actorName: actor,
      preparerName: preparer,
      previousPreparerName: previousPreparer,
      reason: reason,
      orderNum: orderNum,
      orderSource: source,
    );
  }
}
