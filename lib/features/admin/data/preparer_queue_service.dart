import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/backend/hub_backend.dart';
import '../domain/business_day.dart';
import '../domain/daily_order_number.dart';
import '../domain/entities/order_status.dart';
import '../domain/preparer_queue_rules.dart';
import '../domain/staff_session.dart';

enum PreparerAction { claim, switchOrder, hold, reassign }

class PreparerQueueRejected implements Exception {
  const PreparerQueueRejected(this.block);

  final PreparerBlock block;

  String get message => block.message;

  @override
  String toString() => message;
}

/// Storage behind [PreparerQueueService].
abstract class PreparerQueueBackend {
  /// Today's waiting and preparing orders, with item counts.
  Future<List<Map<String, dynamic>>> fetchOpenOrders(DateTime now);

  /// Writes [patch] atomically under the queue rules. Throws
  /// [PreparerQueueRejected] when the server refuses.
  Future<void> apply({
    required PreparerAction action,
    required String orderId,
    required StaffSession staff,
    required Map<String, dynamic> patch,
    required DateTime now,
  });
}

/// Claim / switch / hold for a logged-in preparer. Every call re-reads the
/// live queue, and calls from this tab run one at a time.
class PreparerQueueService {
  PreparerQueueService(this.backend, {DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final PreparerQueueBackend backend;
  final DateTime Function() _clock;
  Future<void> _tail = Future.value();

  Future<T> _serial<T>(Future<T> Function() run) {
    final result = _tail.then((_) => run());
    _tail = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<PreparerQueue> liveQueue(StaffSession staff) async {
    final now = _clock();
    final orders = await backend.fetchOpenOrders(now);
    return PreparerQueue(orders, preparerName: staff.name, now: now);
  }

  Future<void> _run(
    PreparerAction action,
    String orderId,
    StaffSession staff,
    PreparerBlock? Function(PreparerQueue queue) check,
    Map<String, dynamic> Function(PreparerQueue queue) build,
  ) =>
      _serial(() async {
        final queue = await liveQueue(staff);
        final block = check(queue);
        if (block != null) throw PreparerQueueRejected(block);
        await backend.apply(
          action: action,
          orderId: orderId,
          staff: staff,
          patch: build(queue),
          now: queue.now,
        );
      });

  Future<void> claim(String orderId, StaffSession staff) => _run(
        PreparerAction.claim,
        orderId,
        staff,
        (q) => q.claimBlock(orderId),
        (q) {
          final existing = q.find(orderId) ?? const {};
          final taker = '${existing['taker_name'] ?? ''}'.trim();
          final profileId = staff.profileId;
          return <String, dynamic>{
            'status': OrderStatus.preparing.value,
            'preparer_name': staff.name,
            if (existing['prep_started_at'] == null)
              'prep_started_at': q.now.toUtc().toIso8601String(),
            if (profileId != null && profileId.isNotEmpty)
              'preparer_id': profileId,
            if (taker.isEmpty) 'taker_name': staff.name,
          };
        },
      );

  Future<void> switchOrder(
    String orderId,
    StaffSession staff,
    String reason,
  ) =>
      _run(
        PreparerAction.switchOrder,
        orderId,
        staff,
        (q) => q.pauseBlock(orderId),
        (q) => <String, dynamic>{
          'is_switched': true,
          'switch_reason': reason.isEmpty ? null : reason,
          'last_switched_by': staff.name,
          'last_switched_at': q.now.toUtc().toIso8601String(),
        },
      );

  Future<void> hold(String orderId, StaffSession staff, String reason) => _run(
        PreparerAction.hold,
        orderId,
        staff,
        (q) => q.pauseBlock(orderId),
        (q) => <String, dynamic>{
          'is_on_hold': true,
          'hold_reason': reason.isEmpty ? null : reason,
          'hold_started_at': q.now.toUtc().toIso8601String(),
        },
      );

  Future<void> reassign(
    String orderId,
    StaffSession staff,
    Map<String, dynamic> patch,
  ) =>
      _run(
        PreparerAction.reassign,
        orderId,
        staff,
        (q) => q.reassignBlock(orderId, '${patch['preparer_name'] ?? ''}'),
        (_) => patch,
      );
}

const openPrepStatuses = ['pending', 'new', 'preparing', 'processing'];

const _blockCodes = {
  'overdue': PreparerBlockReason.overdue,
  'max_orders': PreparerBlockReason.maxOrders,
  'busy': PreparerBlockReason.busy,
  'fifo': PreparerBlockReason.fifo,
  'already_claimed': PreparerBlockReason.alreadyClaimed,
};

PreparerBlock? preparerBlockFromCode(String? code, String message) {
  final reason = _blockCodes[code];
  return reason == null ? null : PreparerBlock(reason, message);
}

/// Supabase (atomic RPC) online, Local Hub (guarded PATCH) offline.
class LivePreparerQueueBackend implements PreparerQueueBackend {
  LivePreparerQueueBackend({SupabaseClient? client}) : _client = client;

  final SupabaseClient? _client;

  SupabaseClient get client => _client ?? Supabase.instance.client;

  Future<List<Map<String, dynamic>>> _hubOrders(String cutoff) async {
    final rows = await HubApi.instance.list('/api/orders', query: {
      'since': cutoff,
      'limit': '1000',
    });
    fillMissingDailyOrderNumbers(rows);
    return rows;
  }

  @override
  Future<List<Map<String, dynamic>>> fetchOpenOrders(DateTime now) async {
    final cutoff = BusinessDay.startUtcIso(now.toLocal());
    final hub = HubApi.instance;
    if (hub.usable && hub.cloudKnownOffline) return _hubOrders(cutoff);
    try {
      final rows = await client
          .from('orders')
          .select('*, order_items(count)')
          .gte('created_at', cutoff)
          .inFilter('status', openPrepStatuses)
          .order('created_at', ascending: true)
          .limit(1000);
      return [for (final r in rows) Map<String, dynamic>.from(r)];
    } catch (error) {
      if (hub.usable && looksLikeNetworkError(error)) {
        return _hubOrders(cutoff);
      }
      rethrow;
    }
  }

  Future<void> _viaHub(String orderId, Map<String, dynamic> patch) async {
    try {
      await HubApi.instance.patchOrder(orderId, patch);
    } on HubApiException catch (error) {
      final block = preparerBlockFromCode(error.code, error.message);
      if (block != null) throw PreparerQueueRejected(block);
      throw PostgrestException(
          message: error.message, code: 'hub_${error.code}');
    }
  }

  @override
  Future<void> apply({
    required PreparerAction action,
    required String orderId,
    required StaffSession staff,
    required Map<String, dynamic> patch,
    required DateTime now,
  }) async {
    final hub = HubApi.instance;
    if (hub.usable && hub.cloudKnownOffline) return _viaHub(orderId, patch);
    try {
      await _viaCloud(action, orderId, staff, patch, now);
    } catch (error) {
      if (error is! PreparerQueueRejected &&
          hub.usable &&
          looksLikeNetworkError(error)) {
        return _viaHub(orderId, patch);
      }
      rethrow;
    }
    if (hub.usable) await hub.echoOrder(orderId, patch);
  }

  Future<void> _viaCloud(
    PreparerAction action,
    String orderId,
    StaffSession staff,
    Map<String, dynamic> patch,
    DateTime now,
  ) async {
    try {
      final result = await client.rpc('preparer_order_action', params: {
        'p_order_id': orderId,
        'p_action': switch (action) {
          PreparerAction.claim => 'claim',
          PreparerAction.switchOrder => 'switch',
          PreparerAction.hold => 'hold',
          PreparerAction.reassign => 'reassign',
        },
        'p_preparer_name': staff.name,
        'p_since': BusinessDay.startUtcIso(now.toLocal()),
        'p_patch': patch,
      });
      if (result is Map && result['ok'] != true) {
        final message = '${result['message'] ?? preparerAlreadyClaimedMessage}';
        throw PreparerQueueRejected(
          preparerBlockFromCode('${result['code']}', message) ??
              PreparerBlock(PreparerBlockReason.alreadyClaimed, message),
        );
      }
      return;
    } on PostgrestException catch (error) {
      final missing = error.code == 'PGRST202' || error.code == '42883';
      if (!missing) rethrow;
    }

    // RPC not deployed: still guard the claim with a conditional update.
    if (action == PreparerAction.claim) {
      final updated = await client
          .from('orders')
          .update(patch)
          .eq('id', orderId)
          .inFilter('status', const ['pending', 'new'])
          .or('preparer_name.is.null,preparer_name.eq.')
          .select('id');
      if (updated.isEmpty) {
        throw const PreparerQueueRejected(PreparerBlock(
          PreparerBlockReason.alreadyClaimed,
          preparerAlreadyClaimedMessage,
        ));
      }
      return;
    }
    await client.from('orders').update(patch).eq('id', orderId);
  }
}

final preparerQueueServiceProvider = Provider<PreparerQueueService>(
  (ref) => PreparerQueueService(LivePreparerQueueBackend()),
);
