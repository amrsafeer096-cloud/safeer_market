import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/backend/hub_backend.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../../services/order_voice_announcement_formatter.dart';
import '../../../../services/voice_notification_service.dart';
import '../../data/order_action_log_service.dart';
import '../providers/staff_session_providers.dart';
import '../screens/unified_dashboard_screen.dart';

/// Orders this device just changed, so the actor does not hear their own echo.
class OrderVoiceSelfActions {
  OrderVoiceSelfActions._();

  static final Map<String, DateTime> _marks = {};

  static void mark(String orderId) {
    final id = orderId.trim();
    if (id.isEmpty) return;
    _marks[id] = DateTime.now();
  }

  static bool recent(String orderId) {
    final at = _marks[orderId];
    if (at == null) return false;
    if (DateTime.now().difference(at) > const Duration(seconds: 4)) {
      _marks.remove(orderId);
      return false;
    }
    return true;
  }
}

/// Compact AppBar button. Opens the voice settings dialog.
class VoiceNotificationButton extends StatefulWidget {
  const VoiceNotificationButton({super.key});

  @override
  State<VoiceNotificationButton> createState() => _VoiceNotificationButtonState();
}

class _VoiceNotificationButtonState extends State<VoiceNotificationButton> {
  @override
  void initState() {
    super.initState();
    VoiceNotificationService.instance.addListener(_refresh);
    unawaited(VoiceNotificationService.instance.load());
  }

  @override
  void dispose() {
    VoiceNotificationService.instance.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final service = VoiceNotificationService.instance;
    final (icon, color, tip) = switch (service.mode) {
      VoiceAlertMode.voice => (
          Icons.record_voice_over_rounded,
          const Color(0xFF86EFAC),
          'إشعار ناطق',
        ),
      VoiceAlertMode.beep => (
          Icons.notifications_active_outlined,
          Colors.white,
          'صوت اسكانر فقط',
        ),
      VoiceAlertMode.mute => (
          Icons.volume_off_rounded,
          const Color(0xFFFCA5A5),
          'صامت',
        ),
    };
    return IconButton(
      key: const Key('voice-notification-button'),
      tooltip: tip,
      onPressed: () => showVoiceNotificationSettings(context),
      icon: Icon(icon, color: color),
    );
  }
}

Future<void> showVoiceNotificationSettings(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => const _VoiceSettingsDialog(),
  );
}

class _VoiceSettingsDialog extends StatefulWidget {
  const _VoiceSettingsDialog();

  @override
  State<_VoiceSettingsDialog> createState() => _VoiceSettingsDialogState();
}

class _VoiceSettingsDialogState extends State<_VoiceSettingsDialog> {
  final _service = VoiceNotificationService.instance;

  @override
  void initState() {
    super.initState();
    _service.addListener(_refresh);
    unawaited(_service.load());
  }

  @override
  void dispose() {
    _service.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final hub = HubApi.instance;
    final healthTts = hub.lastHealth?.ttsAvailable == true;
    final voices = _service.arabicVoices;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        key: const Key('voice-notification-settings'),
        title: const Text('الإذاعة الصوتية للإشعارات'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _modeChip(VoiceAlertMode.voice, '🔊 إشعار ناطق'),
                    _modeChip(VoiceAlertMode.beep, '🔔 صوت اسكانر فقط'),
                    _modeChip(VoiceAlertMode.mute, '🔇 صامت'),
                  ],
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: ValueKey('voice-picker-${_dropdownValue(voices)}'),
                  initialValue: _dropdownValue(voices),
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'الصوت'),
                  items: [
                    if (hub.usable && (healthTts || _service.useHubVoice))
                      const DropdownMenuItem(
                        value: VoiceNotificationService.hubVoiceId,
                        child: Text('صوت السيرفر المحلي (مصري - رجل)'),
                      ),
                    for (final voice in voices)
                      DropdownMenuItem(
                        value: voice.id,
                        child: Text(
                          ArabicVoicePicker.label(voice),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    if (voices.isEmpty)
                      const DropdownMenuItem(
                        value: '',
                        child: Text('الصوت الافتراضي للمتصفح'),
                      ),
                  ],
                  onChanged: (id) {
                    if (id == VoiceNotificationService.hubVoiceId) {
                      unawaited(_service.setUseHubVoice(true));
                      return;
                    }
                    unawaited(_service.setUseHubVoice(false));
                    unawaited(_service.setVoice(id == '' ? null : id));
                  },
                ),
                if (hub.usable)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'استخدام صوت مصري فائق الوضوح (السيرفر المحلي)',
                      style: TextStyle(fontSize: 13),
                    ),
                    value: _service.useHubVoice,
                    onChanged: (v) => unawaited(_service.setUseHubVoice(v)),
                  ),
                const SizedBox(height: 8),
                Text('سرعة الكلام  ${_service.rate.toStringAsFixed(2)}×'),
                Slider(
                  min: 0.75,
                  max: 1.4,
                  value: _service.rate,
                  onChanged: (v) => unawaited(_service.setRate(v)),
                ),
                Text(
                  'طبقة الصوت (خشونة الصوت)  ${_service.pitch.toStringAsFixed(2)}',
                ),
                Slider(
                  min: 0.7,
                  max: 1.15,
                  value: _service.pitch,
                  onChanged: (v) => unawaited(_service.setPitch(v)),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('نغمة تنبيه قصيرة قبل الكلام'),
                  value: _service.chimeBeforeSpeech,
                  onChanged: (v) => unawaited(_service.setChime(v)),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('إعلان بدء التحضير'),
                  subtitle: const Text('اختياري حتى لا تتكرر التنبيهات'),
                  value: _service.announcePrepStart,
                  onChanged: (v) => unawaited(_service.setAnnouncePrepStart(v)),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    FilledButton.icon(
                      key: const Key('voice-test-button'),
                      onPressed: () => unawaited(_service.testVoice()),
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text('تجربة الصوت'),
                    ),
                    const SizedBox(width: 8),
                    if (_service.speaking) ...[
                      Text(
                        '🎙️ جاري الإذاعة...',
                        style: TextStyle(
                          color: palette.accent,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      TextButton(
                        onPressed: _service.stop,
                        child: const Text('إيقاف'),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  String? _dropdownValue(List voices) {
    if (_service.useHubVoice) return VoiceNotificationService.hubVoiceId;
    final id = _service.selectedVoiceId;
    if (id != null && voices.any((v) => v.id == id)) return id;
    if (voices.isEmpty) return '';
    return voices.first.id as String;
  }

  Widget _modeChip(VoiceAlertMode mode, String label) {
    return ChoiceChip(
      label: Text(label),
      selected: _service.mode == mode,
      onSelected: (_) => unawaited(_service.setMode(mode)),
    );
  }
}

/// One-tap unlock when the browser blocked speech before a user gesture.
class VoiceUnlockBanner extends StatefulWidget {
  const VoiceUnlockBanner({super.key});

  @override
  State<VoiceUnlockBanner> createState() => _VoiceUnlockBannerState();
}

class _VoiceUnlockBannerState extends State<VoiceUnlockBanner> {
  @override
  void initState() {
    super.initState();
    VoiceNotificationService.instance.addListener(_refresh);
  }

  @override
  void dispose() {
    VoiceNotificationService.instance.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (!VoiceNotificationService.instance.needsUnlock) {
      return const SizedBox.shrink();
    }
    return Material(
      color: const Color(0xFF1D4ED8),
      child: InkWell(
        key: const Key('voice-unlock-banner'),
        onTap: VoiceNotificationService.instance.unlock,
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Text(
            '🔊 اضغط هنا لتفعيل الإذاعة الصوتية',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
          ),
        ),
      ),
    );
  }
}

/// Watches live orders and staff action logs, then speaks role-filtered lines.
class OrderVoiceListener extends ConsumerStatefulWidget {
  const OrderVoiceListener({super.key});

  @override
  ConsumerState<OrderVoiceListener> createState() => _OrderVoiceListenerState();
}

class _OrderVoiceListenerState extends ConsumerState<OrderVoiceListener> {
  final _diff = OrderVoiceDiff();
  final _seenLogs = <String>{};
  final _seenAlternatives = <String>{};
  RealtimeChannel? _altChannel;
  var _logsPrimed = false;
  var _ordersPrimed = false;

  @override
  void initState() {
    super.initState();
    unawaited(VoiceNotificationService.instance.load());
    _subscribeAlternatives();
  }

  @override
  void dispose() {
    final channel = _altChannel;
    _altChannel = null;
    if (channel != null) {
      unawaited(Supabase.instance.client.removeChannel(channel));
    }
    super.dispose();
  }

  void _subscribeAlternatives() {
    try {
      final client = Supabase.instance.client;
      _altChannel = client
          .channel('order-voice-alternatives')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'order_item_alternatives',
            callback: (payload) {
              final row = payload.newRecord;
              if (row.isEmpty) return;
              _onAlternative(Map<String, dynamic>.from(row));
            },
          )
          .subscribe();
    } catch (_) {}
  }

  void _onAlternative(Map<String, dynamic> row) {
    final id = '${row['id'] ?? ''}';
    final status = '${row['status'] ?? ''}';
    final orderId = '${row['order_id'] ?? ''}';
    if (id.isEmpty || orderId.isEmpty) return;
    final key = '$id:$status';
    if (!_seenAlternatives.add(key)) return;
    if (OrderVoiceSelfActions.recent(orderId)) return;
    final orders = ref.read(liveOrdersProvider).valueOrNull ?? const [];
    Map<String, dynamic>? order;
    for (final item in orders) {
      if ('${item['id']}' == orderId) {
        order = item;
        break;
      }
    }
    final kind = switch (status) {
      'pending' => OrderVoiceKind.itemSubstituted,
      'selected' => OrderVoiceKind.itemSubstituted,
      'removed' || 'rejected' => OrderVoiceKind.itemCancelled,
      _ => null,
    };
    if (kind == null) return;
    final actor = status == 'pending'
        ? (order?['preparer_name']?.toString())
        : (order?['taker_name']?.toString());
    _speak(OrderVoiceEvent(
      key: 'alt:$key',
      orderId: orderId,
      kind: kind,
      actorName: actor,
      actorStaffId: row['created_by_staff_id']?.toString(),
      preparerName: order?['preparer_name']?.toString(),
      orderNum: order == null
          ? orderId
          : OrderVoiceAnnouncementFormatter.shortOrderNumber(order),
    ));
  }

  void _onOrders(List<Map<String, dynamic>> orders) {
    final events = _diff.diff(orders);
    final openCount = orders.length;
    for (final event in events) {
      if (OrderVoiceSelfActions.recent(event.orderId)) continue;
      _speak(event, multipleOrders: openCount > 1);
    }
  }

  void _onLog(OrderActionLog log) {
    if (!_logsPrimed) return;
    if (!_seenLogs.add(log.id)) return;
    if (OrderVoiceSelfActions.recent(log.orderId)) return;
    final orders = ref.read(liveOrdersProvider).valueOrNull ?? const [];
    Map<String, dynamic>? order;
    for (final item in orders) {
      if ('${item['id']}' == log.orderId) {
        order = item;
        break;
      }
    }
    final num = order == null
        ? log.orderId
        : OrderVoiceAnnouncementFormatter.shortOrderNumber(order);
    if (log.actionType == OrderActionType.changePreparer) {
      _speak(OrderVoiceEvent(
        key: 'reassign:${log.orderId}:${log.newValue}',
        orderId: log.orderId,
        kind: OrderVoiceKind.reassigned,
        actorName: log.actorName,
        actorStaffId: log.actorStaffId,
        preparerName: log.newValue,
        previousPreparerName: log.previousValue,
        orderNum: num,
      ));
      return;
    }
    final warehouse = OrderVoiceAnnouncementFormatter.isWarehouseReason(log.reason);
    if (!warehouse) return;
    if (log.actionType != OrderActionType.switchOrder &&
        log.actionType != OrderActionType.holdOrder) {
      return;
    }
    _speak(OrderVoiceEvent(
      key: 'warehouse:${log.orderId}:${log.reason}',
      orderId: log.orderId,
      kind: OrderVoiceKind.waitingWarehouse,
      actorName: log.actorName,
      actorStaffId: log.actorStaffId,
      preparerName: order?['preparer_name']?.toString(),
      reason: log.actionType == OrderActionType.switchOrder ? 'switch' : log.reason,
      orderNum: num,
    ));
  }

  void _speak(OrderVoiceEvent event, {bool multipleOrders = true}) {
    final staff = ref.read(staffSessionProvider);
    if (staff == null) return;
    final reception = staff.isAdmin || staff.isTaker;
    final phrase = OrderVoiceRouter.phraseFor(
      event: event,
      staffName: staff.name,
      staffId: staff.id,
      reception: reception,
      preparer: staff.isPreparer,
      announcePrepStart: VoiceNotificationService.instance.announcePrepStart,
      multipleOrders: multipleOrders,
    );
    if (phrase == null) return;
    VoiceNotificationService.instance.announce(phrase.text, eventKey: phrase.key);
  }

  @override
  Widget build(BuildContext context) {
    final staff = ref.watch(staffSessionProvider);
    if (staff == null || staff.isDriver) return const SizedBox.shrink();
    final orders = ref.watch(liveOrdersProvider).valueOrNull;
    if (orders != null && !_ordersPrimed) {
      _ordersPrimed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onOrders(orders);
      });
    }
    ref.listen(liveOrdersProvider, (previous, next) {
      next.whenData(_onOrders);
    });
    ref.listen(orderActionAlertsProvider, (previous, next) {
      next.whenData(_onLog);
    });
    // First log stream value should not replay history; the provider emits
    // only new inserts, so priming after the first frame is enough.
    if (!_logsPrimed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _logsPrimed = true;
      });
    }
    return const SizedBox.shrink();
  }
}
