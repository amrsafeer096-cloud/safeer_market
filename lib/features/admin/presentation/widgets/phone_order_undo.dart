import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/backend/hub_backend.dart';
import '../../../../core/network/supabase_providers.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../profile/presentation/providers/profile_providers.dart';
import '../../data/order_action_log_service.dart';
import '../../domain/entities/order_status.dart';
import '../providers/phone_order_providers.dart';
import '../providers/staff_session_providers.dart';
import 'phone_order_today_panel.dart';

/// How long «تراجع وإرجاع للتعديل» stays on the «تم إرسال الطلب» toast.
const phoneOrderUndoSnackDuration = Duration(seconds: 20);

const _undoCancelReason = 'تراجع من متلقي الطلبات لإعادة التعديل';
const _undoLogReason = 'تراجع من متلقي الطلبات';
const _alreadyStartedMessage =
    'لا يمكن التراجع الآن لأن الطلب بدأ تجهيزه بالفعل — '
    'استخدم "تعديل الطلب" من شاشة حالة الطلب';

/// While «تراجع عن آخر طلب» is running (disables its buttons).
final phoneOrderUndoBusyProvider = StateProvider<bool>((ref) => false);

/// Live columns that decide whether a placed order may still be pulled back.
class PhoneOrderLiveStatus {
  const PhoneOrderLiveStatus({
    required this.status,
    this.posReceiptNumber,
    this.prepStarted = false,
  });

  /// Raw `orders.status` (used as the optimistic-lock value).
  final String status;
  final String? posReceiptNumber;
  final bool prepStarted;

  String get normalized => OrderStatus.normalize(status);
}

String? _text(Object? value) {
  final text = value?.toString().trim();
  return text == null || text.isEmpty ? null : text;
}

Future<PhoneOrderLiveStatus?> _fetchLiveStatus(
  SupabaseClient client,
  String orderId,
) async {
  final hub = HubApi.instance;
  Future<Map<String, dynamic>?> viaHub() async {
    final json = await hub.get('/api/orders/$orderId');
    return json is Map ? Map<String, dynamic>.from(json) : null;
  }

  Map<String, dynamic>? row;
  if (hub.usable && hub.cloudKnownOffline) {
    row = await viaHub();
  } else {
    try {
      row = await client
          .from('orders')
          .select('status, pos_receipt_number, prep_started_at')
          .eq('id', orderId)
          .maybeSingle();
    } catch (error) {
      if (!hub.usable || !looksLikeNetworkError(error)) rethrow;
      row = await viaHub();
    }
  }
  if (row == null) return null;
  return PhoneOrderLiveStatus(
    status: _text(row['status']) ?? OrderStatus.pending.value,
    posReceiptNumber: _text(row['pos_receipt_number']),
    prepStarted: _text(row['prep_started_at']) != null,
  );
}

/// The order changed status between the check and the cancel write.
class _OrderMovedOn implements Exception {
  const _OrderMovedOn();
}

/// Cancels [orderId] only while its status is still [expectedStatus].
/// Hub fallback (offline) queues the same patch in the hub outbox.
Future<void> _cancelForUndo(
  SupabaseClient client,
  String orderId,
  String expectedStatus,
  Map<String, dynamic> patch,
) =>
    gatewayUpdateOrder(
      () async {
        final rows = await client
            .from('orders')
            .update(patch)
            .eq('id', orderId)
            .eq('status', expectedStatus)
            .select('id');
        if ((rows as List).isEmpty) throw const _OrderMovedOn();
      },
      orderId,
      patch,
    );

void _snack(
  ScaffoldMessengerState messenger,
  String message, {
  bool ok = false,
}) {
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      backgroundColor: ok ? AppColors.success : AppColors.secondary,
      content: Text(message),
    ));
}

/// «تراجع عن آخر طلب»: re-checks the live order, cancels it (with an
/// `undo_order` audit row) when nobody started it, and reopens its caller,
/// items, fee and payment in the cart for editing.
///
/// Takes the long-lived [container] / [navigator] / [messenger] because the
/// cart that placed the order is gone by the time the toast action fires.
Future<void> undoLastSubmittedOrder({
  required ProviderContainer container,
  required NavigatorState navigator,
  required ScaffoldMessengerState messenger,
}) async {
  final last = container.read(phoneOrderLastSubmittedProvider);
  if (last == null || container.read(phoneOrderUndoBusyProvider)) return;
  final busy = container.read(phoneOrderUndoBusyProvider.notifier);
  busy.state = true;
  void forget() {
    if (container.read(phoneOrderLastSubmittedProvider)?.orderId ==
        last.orderId) {
      container.read(phoneOrderLastSubmittedProvider.notifier).state = null;
    }
  }

  try {
    final client = container.read(supabaseClientProvider);
    final PhoneOrderLiveStatus? live;
    try {
      live = await _fetchLiveStatus(client, last.orderId);
    } catch (error) {
      _snack(messenger, 'تعذّر التحقق من حالة الطلب: $error');
      return;
    }
    if (live == null) {
      forget();
      _snack(messenger, 'الطلب #${last.code} غير موجود');
      return;
    }
    if (live.normalized == OrderStatus.cancelled.value) {
      forget();
      _snack(messenger, 'الطلب #${last.code} ملغي بالفعل');
      return;
    }
    if (live.normalized != OrderStatus.pending.value || live.prepStarted) {
      forget();
      _snack(messenger, _alreadyStartedMessage);
      return;
    }

    final receipt = live.posReceiptNumber;
    if (receipt != null) {
      if (!navigator.mounted) return;
      final confirmed = await showDialog<bool>(
        context: navigator.context,
        builder: (ctx) => AlertDialog(
          key: const Key('phone-order-undo-receipt-dialog'),
          title: const Text('تراجع عن آخر طلب'),
          content: Text(
            'تم ترحيل الطلب للكاشير برقم إيصال #$receipt — التراجع سيُلغي '
            'الطلب في التطبيق ويعيده للسلة للتعديل، ويرجى إلغاء الإيصال '
            'القديم على الكاشير.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('رجوع'),
            ),
            FilledButton(
              key: const Key('phone-order-undo-receipt-confirm'),
              style:
                  FilledButton.styleFrom(backgroundColor: AppColors.secondary),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('تراجع وإرجاع للتعديل'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }

    final staff = container.read(staffSessionProvider);
    final actor = _text(staff?.name) ??
        _text(container.read(userProfileProvider).valueOrNull?.fullName) ??
        'غير معروف';
    final patch = <String, dynamic>{
      'status': OrderStatus.cancelled.value,
      'preparer_name': null,
      'cancellation_reason': _undoCancelReason,
      'cancelled_by': actor,
      'cancelled_at': DateTime.now().toUtc().toIso8601String(),
    };
    try {
      try {
        await _cancelForUndo(client, last.orderId, live.status, patch);
      } on PostgrestException catch (error) {
        // Before the cancelled_by / cancelled_at migration is applied.
        final text = '${error.message} ${error.code}'.toLowerCase();
        if (!text.contains('cancelled_by') && !text.contains('cancelled_at')) {
          rethrow;
        }
        await _cancelForUndo(
          client,
          last.orderId,
          live.status,
          Map.of(patch)
            ..remove('cancelled_by')
            ..remove('cancelled_at'),
        );
      }
    } on _OrderMovedOn {
      forget();
      _snack(messenger, _alreadyStartedMessage);
      return;
    } catch (error) {
      _snack(messenger, 'تعذّر التراجع عن الطلب: $error');
      return;
    }

    unawaited(logOrderAction(
      client,
      orderId: last.orderId,
      actionType: OrderActionType.undoOrder,
      staff: staff,
      previousValue: live.status,
      newValue: OrderStatus.cancelled.value,
      reason: _undoLogReason,
    ));
    forget();
    container
        .read(phoneOrderControllerProvider.notifier)
        .reopenSubmitted(last.snapshot);
    container.invalidate(takerTodayOrdersProvider);
    _snack(
      messenger,
      'تم إلغاء الطلب #${last.code} وإرجاع محتوياته للسلة للتعديل',
      ok: true,
    );
  } finally {
    busy.state = false;
  }
}

/// «تم إرسال الطلب #XXXX بنجاح» with «تراجع وإرجاع للتعديل».
void showPhoneOrderPlacedSnack({
  required ProviderContainer container,
  required NavigatorState navigator,
  required ScaffoldMessengerState messenger,
  required String code,
}) {
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      key: const Key('phone-order-placed-snack'),
      backgroundColor: AppColors.success,
      duration: phoneOrderUndoSnackDuration,
      content: Text('تم إرسال الطلب #$code بنجاح'),
      action: SnackBarAction(
        key: const Key('phone-order-placed-undo'),
        label: 'تراجع وإرجاع للتعديل',
        textColor: Colors.white,
        onPressed: () => unawaited(undoLastSubmittedOrder(
          container: container,
          navigator: navigator,
          messenger: messenger,
        )),
      ),
    ));
}

// ---------------------------------------------------------------------------
// Top-bar buttons
// ---------------------------------------------------------------------------

/// «تراجع» for the draft being built (cart, `+` cache, caller, fee,
/// payment). Also answers Ctrl+Z / ⌘Z when no text field has focus and no
/// dialog is open.
class PhoneOrderUndoButton extends ConsumerStatefulWidget {
  const PhoneOrderUndoButton({super.key});

  @override
  ConsumerState<PhoneOrderUndoButton> createState() =>
      _PhoneOrderUndoButtonState();
}

class _PhoneOrderUndoButtonState extends ConsumerState<PhoneOrderUndoButton> {
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  static bool _textFieldFocused() {
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused == null) return false;
    return focused.widget is EditableText ||
        focused.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool _onKey(KeyEvent event) {
    if (!mounted || event is! KeyDownEvent) return false;
    if (event.logicalKey != LogicalKeyboardKey.keyZ) return false;
    final keyboard = HardwareKeyboard.instance;
    if (!(keyboard.isControlPressed || keyboard.isMetaPressed) ||
        keyboard.isShiftPressed ||
        keyboard.isAltPressed) {
      return false;
    }
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    if (_textFieldFocused()) return false;
    if (ref.read(phoneOrderLastUndoProvider) == null) return false;
    _undo();
    return true;
  }

  void _undo() {
    final label = ref.read(phoneOrderControllerProvider.notifier).undo();
    if (label == null || !mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        key: const Key('phone-order-undo-snack'),
        duration: const Duration(seconds: 2),
        content: Text('تم التراجع عن: $label'),
      ));
  }

  @override
  Widget build(BuildContext context) {
    final last = ref.watch(phoneOrderLastUndoProvider);
    final enabled = last != null &&
        !ref.watch(phoneOrderControllerProvider
            .select((s) => s.submitting || s.isReadOnly));
    return Tooltip(
      message: last == null
          ? 'لا يوجد ما يمكن التراجع عنه'
          : 'تراجع: ${last.label} (Ctrl+Z)',
      child: OutlinedButton.icon(
        key: const Key('phone-order-undo'),
        onPressed: enabled ? _undo : null,
        style: OutlinedButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 10),
        ),
        icon: const Icon(Icons.undo_rounded, size: 18),
        label: const Text(
          'تراجع',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
    );
  }
}

/// «تراجع عن آخر طلب (#XXXX)» while the last placed order is still new.
class PhoneOrderUndoLastOrderButton extends ConsumerWidget {
  const PhoneOrderUndoLastOrderButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final last = ref.watch(phoneOrderLastSubmittedProvider);
    if (last == null) return const SizedBox.shrink();
    // Today's list refreshes live; hide once the order left «جديد».
    final today = ref.watch(takerTodayOrdersProvider).valueOrNull;
    final row = today?.where((r) => '${r['id']}' == last.orderId).firstOrNull;
    if (row != null) {
      final status = OrderStatus.normalize('${row['status'] ?? ''}');
      if (status != OrderStatus.pending.value) {
        return const SizedBox.shrink();
      }
    }
    final busy = ref.watch(phoneOrderUndoBusyProvider);
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 6),
      child: FilledButton.icon(
        key: const Key('phone-order-undo-last'),
        onPressed: busy
            ? null
            : () => unawaited(undoLastSubmittedOrder(
                  container: ProviderScope.containerOf(context),
                  navigator: Navigator.of(context, rootNavigator: true),
                  messenger: ScaffoldMessenger.of(context),
                )),
        style: FilledButton.styleFrom(
          visualDensity: VisualDensity.compact,
          backgroundColor: Colors.deepOrange,
          padding: const EdgeInsets.symmetric(horizontal: 10),
        ),
        icon: busy
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: Colors.white),
              )
            : const Icon(Icons.settings_backup_restore_rounded, size: 18),
        label: Text(
          'تراجع عن آخر طلب (#${last.code})',
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
      ),
    );
  }
}
