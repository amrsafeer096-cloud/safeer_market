import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/backend/hub_backend.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../../core/widgets/top_countdown_notification.dart';
import '../../../../services/order_voice_announcement_formatter.dart';
import '../../../../services/preparer_switch_notifications.dart';
import '../../../../services/voice_notification_service.dart';
import '../../data/order_action_log_service.dart';
import '../providers/admin_providers.dart';
import '../providers/order_alternatives_providers.dart';
import '../providers/staff_session_providers.dart';
import '../screens/unified_dashboard_screen.dart';
import 'preparer_queue_widgets.dart';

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
  late final TextEditingController _voiceId;
  late final TextEditingController _apiKey;
  var _hideKey = true;
  var _wasSpeaking = false;

  static const _fieldBorder = OutlineInputBorder(
    borderRadius: BorderRadius.all(Radius.circular(10)),
    borderSide: BorderSide(color: Color(0xFF94A3B8)),
  );

  @override
  void initState() {
    super.initState();
    _voiceId = TextEditingController(text: _service.elevenLabsVoiceId);
    _apiKey = TextEditingController(text: _service.elevenLabsApiKey);
    _service.addListener(_refresh);
    unawaited(_service.load().then((_) {
      if (!mounted) return;
      _voiceId.text = _service.elevenLabsVoiceId;
      _apiKey.text = _service.elevenLabsApiKey;
    }));
    if (HubApi.instance.enabled) {
      unawaited(HubApi.instance.health().then((_) {
        if (mounted) setState(() {});
      }));
    }
  }

  @override
  void dispose() {
    _service.removeListener(_refresh);
    _voiceId.dispose();
    _apiKey.dispose();
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    if (_wasSpeaking && !_service.speaking && _service.lastError != null) {
      final message = _service.lastError!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(message),
          backgroundColor: Colors.red.shade700,
        ));
      });
    }
    _wasSpeaking = _service.speaking;
    setState(() {});
  }

  InputDecoration _decoration(String label) => InputDecoration(
        labelText: label,
        filled: true,
        fillColor: Colors.white,
        border: _fieldBorder,
        enabledBorder: _fieldBorder,
        focusedBorder: _fieldBorder.copyWith(
          borderSide: const BorderSide(color: Color(0xFF1D4ED8), width: 1.6),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      );

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final voices = _service.maleArabicVoices;
    final selectedMale = _service.activeMaleVoice?.id;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Dialog(
        key: const Key('voice-notification-settings'),
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440, maxHeight: 640),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'الإذاعة الصوتية للإشعارات',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            _modeChip(VoiceAlertMode.voice, 'إشعار ناطق'),
                            _modeChip(VoiceAlertMode.beep, 'صوت اسكانر فقط'),
                            _modeChip(VoiceAlertMode.mute, 'صامت'),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            _engineChip(
                              VoiceEngine.elevenLabs,
                              'ElevenLabs (صوت احترافي)',
                            ),
                            _engineChip(
                              VoiceEngine.hub,
                              'صوت مصري مجاني (السيرفر)',
                            ),
                            _engineChip(
                              VoiceEngine.browser,
                              'صوت المتصفح (راجل فقط)',
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        if (_service.engine == VoiceEngine.elevenLabs) ...[
                          TextField(
                            controller: _voiceId,
                            decoration: _decoration('Voice ID'),
                            onChanged: (v) =>
                                unawaited(_service.setElevenLabsVoiceId(v)),
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            controller: _apiKey,
                            obscureText: _hideKey,
                            decoration: _decoration('ElevenLabs API Key').copyWith(
                              suffixIcon: IconButton(
                                tooltip: _hideKey ? 'إظهار' : 'إخفاء',
                                onPressed: () =>
                                    setState(() => _hideKey = !_hideKey),
                                icon: Icon(_hideKey
                                    ? Icons.visibility_rounded
                                    : Icons.visibility_off_rounded),
                              ),
                            ),
                            onChanged: (v) =>
                                unawaited(_service.setElevenLabsApiKey(v)),
                          ),
                          if (_service.hubElevenLabsConfigured)
                            const Padding(
                              padding: EdgeInsets.only(top: 8),
                              child: Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: Chip(
                                  label: Text('مفعّل من السيرفر'),
                                  backgroundColor: Color(0xFFDCFCE7),
                                ),
                              ),
                            ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            children: [
                              ChoiceChip(
                                label: const Text('سريع (Flash v2.5)'),
                                selected: _service.elevenLabsModel ==
                                    VoiceNotificationService.flashModel,
                                onSelected: (_) => unawaited(
                                  _service.setElevenLabsModel(
                                    VoiceNotificationService.flashModel,
                                  ),
                                ),
                              ),
                              ChoiceChip(
                                label: const Text('جودة عالية (Multilingual v2)'),
                                selected: _service.elevenLabsModel ==
                                    VoiceNotificationService.richModel,
                                onSelected: (_) => unawaited(
                                  _service.setElevenLabsModel(
                                    VoiceNotificationService.richModel,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                        if (_service.engine == VoiceEngine.hub)
                          Text(
                            _service.hubEdgeAvailable
                                ? 'السيرفر المحلي جاهز لصوت شاكر المصري.'
                                : 'ثبّت edge-tts على السيرفر المحلي: pip install edge-tts',
                            style: const TextStyle(fontSize: 13),
                          ),
                        if (_service.engine != VoiceEngine.browser &&
                            _service.maleArabicVoices.isEmpty &&
                            !_service.elevenLabsReady &&
                            !_service.hubEdgeAvailable)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: const Color(0xFFFFFBEB),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: const Color(0xFFF59E0B)),
                              ),
                              child: const Text(
                                VoiceNotificationService.missingMaleVoiceNotice,
                                style: TextStyle(fontSize: 12.5, height: 1.45),
                              ),
                            ),
                          ),
                        if (_service.engine == VoiceEngine.browser) ...[
                          if (voices.isEmpty)
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: const Color(0xFFFFFBEB),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: const Color(0xFFF59E0B)),
                              ),
                              child: const Text(
                                VoiceNotificationService.missingMaleVoiceNotice,
                                style: TextStyle(fontSize: 12.5, height: 1.45),
                              ),
                            )
                          else
                            DropdownButtonFormField<String>(
                              key: const Key('voice-picker'),
                              initialValue: selectedMale != null &&
                                      voices.any((v) => v.id == selectedMale)
                                  ? selectedMale
                                  : voices.first.id,
                              isExpanded: true,
                              decoration: _decoration('صوت المتصفح'),
                              items: [
                                for (final voice in voices)
                                  DropdownMenuItem(
                                    value: voice.id,
                                    child: Text(
                                      ArabicVoicePicker.label(voice),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                              ],
                              onChanged: (id) =>
                                  unawaited(_service.setVoice(id)),
                            ),
                        ],
                        const SizedBox(height: 8),
                        Text('سرعة الكلام  ${_service.rate.toStringAsFixed(2)}×'),
                        Slider(
                          min: 0.75,
                          max: 1.4,
                          value: _service.rate,
                          onChanged: (v) => unawaited(_service.setRate(v)),
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('ذكر رقم الأوردر في الصوت'),
                          value: _service.includeOrderNumberInVoice,
                          onChanged: (v) =>
                              unawaited(_service.setIncludeOrderNumber(v)),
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
                          value: _service.announcePrepStart,
                          onChanged: (v) =>
                              unawaited(_service.setAnnouncePrepStart(v)),
                        ),
                        const PreparerSwitchNotificationToggle(),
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
                              Flexible(
                                child: Text(
                                  'جاري الإذاعة...',
                                  style: TextStyle(
                                    color: palette.accent,
                                    fontWeight: FontWeight.w800,
                                  ),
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
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('إغلاق'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _modeChip(VoiceAlertMode mode, String label) {
    return ChoiceChip(
      label: Text(label),
      selected: _service.mode == mode,
      onSelected: (_) => unawaited(_service.setMode(mode)),
    );
  }

  Widget _engineChip(VoiceEngine engine, String label) {
    return ChoiceChip(
      label: Text(label),
      selected: _service.engine == engine,
      onSelected: (_) => unawaited(_service.setEngine(engine)),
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
    unawaited(PreparerSwitchNotifications.instance.load());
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
    ref.invalidate(pendingAlternativeOrderIdsProvider);
    ref.invalidate(orderAlternativesProvider(orderId));
    ref.invalidate(pendingOrderAlternativesProvider(orderId));
    ref.invalidate(adminOrderItemsProvider(orderId));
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
      'rejected' => OrderVoiceKind.substituteRejected,
      'removed' => OrderVoiceKind.itemCancelled,
      _ => null,
    };
    if (kind == null) return;
    final actor = status == 'pending'
        ? (order?['preparer_name']?.toString())
        : (order?['taker_name']?.toString());
    if (status == 'rejected') {
      final itemId = '${row['original_order_item_id'] ?? ''}';
      if (itemId.isNotEmpty) {
        ref.read(originalItemRequiredProvider.notifier).update(
              (state) => {...state, itemId: DateTime.now()},
            );
      }
      // Voice and the top alert come from the action log, which carries
      // the receiver's name. The status row only marks the original item.
      return;
    }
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

  void _showSubstituteRejectedAlert({
    required Map<String, dynamic>? order,
    required String productName,
    required String? actorName,
  }) {
    final staff = ref.read(staffSessionProvider);
    if (staff == null || !staff.isPreparer) return;
    final assigned = '${order?['preparer_name'] ?? ''}'.trim();
    if (assigned.isNotEmpty && assigned != staff.name.trim()) return;
    final item = productName.trim().isEmpty ? 'الصنف الأصلي' : productName.trim();
    final actor = (actorName ?? '').trim();
    final by = actor.isEmpty ? '' : ' (بواسطة $actor)';
    unawaited(TopCountdownNotification.show(
      context,
      title: 'تم رفض البديل',
      message: 'تم رفض البديل — يرجى إحضار الصنف الأصلي: $item$by',
    ));
  }

  void _onOrders(List<Map<String, dynamic>> orders) {
    final events = _diff.diff(orders);
    for (final event in events) {
      if (OrderVoiceSelfActions.recent(event.orderId)) continue;
      _speak(event);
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
    if (log.actionType == OrderActionType.rejectSubstitute) {
      final itemId = log.previousValue ?? '';
      if (itemId.isNotEmpty) {
        ref.read(originalItemRequiredProvider.notifier).update(
              (state) => {...state, itemId: DateTime.now()},
            );
      }
      _showSubstituteRejectedAlert(
        order: order,
        productName: log.newValue ?? '',
        actorName: log.actorName,
      );
      _speak(OrderVoiceEvent(
        key: 'reject-sub:${log.id}',
        orderId: log.orderId,
        kind: OrderVoiceKind.substituteRejected,
        actorName: log.actorName,
        actorStaffId: log.actorStaffId,
        preparerName: order?['preparer_name']?.toString(),
        orderNum: num,
      ));
      return;
    }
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

  void _speak(OrderVoiceEvent event) {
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
      includeOrderNumber:
          VoiceNotificationService.instance.includeOrderNumberInVoice,
    );
    if (phrase == null) return;
    void announce() => VoiceNotificationService.instance
        .announce(phrase.text, eventKey: phrase.key);
    if (event.kind == OrderVoiceKind.waitingWarehouse ||
        event.kind == OrderVoiceKind.warehouseProvided) {
      PreparerSwitchNotifications.instance.dispatch(voice: announce);
      return;
    }
    announce();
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
