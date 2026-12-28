import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'hub_backend.dart';

enum _LinkState { hubFast, hubLocalOnly, hubDown, cloud }

/// «متصل داخلي / محلي فقط / متصل كلاود» beside the active-staff badge.
class HubStatusPill extends ConsumerWidget {
  const HubStatusPill({super.key, this.onSynced});

  /// Called after «مزامنة الآن» so screens can refetch.
  final VoidCallback? onSynced;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final health = ref.watch(hubHealthProvider).valueOrNull;
    final state = _stateOf(health);
    final (color, label) = switch (state) {
      _LinkState.hubFast => (const Color(0xFF2E7D32), 'متصل داخلي (سريع)'),
      _LinkState.hubLocalOnly => (
          const Color(0xFFEF6C00),
          'محلي فقط — النت فاصل (بانتظار رفع ${health?.pendingOutbox ?? 0})',
        ),
      _LinkState.hubDown => (const Color(0xFFC62828), 'الهب المحلي غير متاح'),
      _LinkState.cloud => (const Color(0xFF1565C0), 'متصل كلاود'),
    };
    if (MediaQuery.sizeOf(context).width < 768) {
      final dot = switch (state) {
        _LinkState.hubFast || _LinkState.cloud => const Color(0xFF4ADE80),
        _LinkState.hubLocalOnly => const Color(0xFFFBBF24),
        _LinkState.hubDown => const Color(0xFFF87171),
      };
      return Tooltip(
        message: '$label — تفاصيل الاتصال والمزامنة',
        child: Semantics(
          button: true,
          label: label,
          child: InkWell(
            key: const Key('hub-status-pill'),
            borderRadius: BorderRadius.circular(999),
            onTap: () => _showDetails(context, ref),
            child: Container(
              width: 26,
              height: 20,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                    color: Colors.white.withValues(alpha: 0.35)),
              ),
              child: Icon(Icons.circle, size: 10, color: dot),
            ),
          ),
        ),
      );
    }
    return Tooltip(
      message: 'تفاصيل الاتصال والمزامنة',
      child: InkWell(
        key: const Key('hub-status-pill'),
        borderRadius: BorderRadius.circular(999),
        onTap: () => _showDetails(context, ref),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: Colors.white.withValues(alpha: 0.45)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.circle, size: 8, color: Colors.white),
              const SizedBox(width: 5),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                  height: 1.2,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static _LinkState _stateOf(HubHealth? health) {
    if (!HubApi.instance.enabled) return _LinkState.cloud;
    if (health == null || !health.reachable) {
      return health == null ? _LinkState.hubFast : _LinkState.hubDown;
    }
    return health.cloudOnline ? _LinkState.hubFast : _LinkState.hubLocalOnly;
  }

  void _showDetails(BuildContext context, WidgetRef ref) {
    showDialog<void>(
      context: context,
      builder: (_) => _HubDetailsDialog(onSynced: onSynced),
    );
  }
}

class _HubDetailsDialog extends ConsumerStatefulWidget {
  const _HubDetailsDialog({this.onSynced});

  final VoidCallback? onSynced;

  @override
  ConsumerState<_HubDetailsDialog> createState() => _HubDetailsDialogState();
}

class _HubDetailsDialogState extends ConsumerState<_HubDetailsDialog> {
  var _syncing = false;
  String? _message;

  String _ago(DateTime? at) {
    if (at == null) return 'لم تتم بعد';
    final d = DateTime.now().difference(at);
    if (d.inSeconds < 60) return 'منذ ${d.inSeconds.clamp(0, 59)} ثانية';
    if (d.inMinutes < 60) return 'منذ ${d.inMinutes} دقيقة';
    return 'منذ ${d.inHours} ساعة';
  }

  Future<void> _syncNow() async {
    setState(() {
      _syncing = true;
      _message = null;
    });
    try {
      if (HubApi.instance.usable) {
        await HubApi.instance.triggerSync();
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        await HubApi.instance.health();
      }
      widget.onSynced?.call();
      ref.invalidate(hubHealthProvider);
      if (mounted) setState(() => _message = 'تم طلب المزامنة');
    } catch (error) {
      if (mounted) setState(() => _message = '$error');
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final hubMode = HubApi.instance.enabled;
    final health = ref.watch(hubHealthProvider).valueOrNull;
    final rows = <(String, String)>[
      if (!hubMode) ('الوضع', 'متصل مباشرة بالكلاود (Supabase)'),
      if (hubMode) ...[
        (
          'الهب المحلي',
          health?.reachable == false ? 'غير متاح' : 'يعمل${health?.dryRun == true ? ' (تجربة)' : ''}',
        ),
        ('الإنترنت / الكلاود', health?.cloudOnline == true ? 'متصل' : 'فاصل'),
        ('آخر مزامنة مع الكلاود', _ago(health?.lastCloudSyncAt)),
        (
          'حالة فوجيتسو',
          switch (health?.fujitsuOnline) {
            true => 'متصل',
            false => 'غير متصل',
            null => 'غير معروف',
          },
        ),
        ('عدد العمليات بانتظار الرفع', '${health?.pendingOutbox ?? 0}'),
        if (health != null && health.lanUrls.isNotEmpty)
          ('روابط الشبكة', health.lanUrls.join('\n')),
        if (!HubApi.instance.usable)
          ('جلسة الهب', 'سجّل دخول الموظف مرة أخرى لتفعيل الوضع المحلي'),
      ],
    ];
    return AlertDialog(
      title: const Text('حالة الاتصال والمزامنة'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (k, v) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 170,
                      child: Text(k,
                          style: const TextStyle(fontWeight: FontWeight.w700)),
                    ),
                    Expanded(child: SelectableText(v)),
                  ],
                ),
              ),
            if (_message != null) ...[
              const SizedBox(height: 8),
              Text(_message!, style: const TextStyle(fontSize: 12)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('إغلاق'),
        ),
        FilledButton.icon(
          onPressed: _syncing ? null : () => unawaited(_syncNow()),
          icon: _syncing
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.sync),
          label: const Text('مزامنة الآن'),
        ),
      ],
    );
  }
}
