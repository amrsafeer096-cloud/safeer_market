// keyMessageHandler is the only hook that runs before the focus tree and the
// text-input channel; HardwareKeyboard handlers cannot stop that dispatch.
// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

enum TopNotificationTone {
  /// Amber — held orders and other "needs attention" alerts.
  warning(
    accent: Color(0xFFF59E0B),
    tint: Color(0xFFFFF8E1),
    border: Color(0xFFFFD54F),
    icon: Icons.pause_circle_filled_rounded,
  ),

  /// Indigo — preparer swap / reassignment and other info alerts.
  info(
    accent: Color(0xFF3F51B5),
    tint: Color(0xFFE8EAF6),
    border: Color(0xFF9FA8DA),
    icon: Icons.swap_horiz_rounded,
  );

  const TopNotificationTone({
    required this.accent,
    required this.tint,
    required this.border,
    required this.icon,
  });

  final Color accent;
  final Color tint;
  final Color border;
  final IconData icon;
}

/// Non-blocking top-center banner with a slim progress bar and a seconds
/// countdown. Enter / Numpad Enter / Escape close the newest one.
///
/// Every `HardwareKeyboard` handler sees every key, so other global handlers
/// must skip keys for which [claimsKey] is true. The focus tree (buttons,
/// Shortcuts) is shielded here, but a focused text field submits through the
/// text-input channel: its `onSubmitted` must check [suppressesSubmit].
class TopCountdownNotification {
  TopCountdownNotification._();

  static final _items = ValueNotifier<List<_NotificationItem>>(const []);
  static OverlayEntry? _host;
  static KeyEvent? _consumedEvent;
  static DateTime? _consumedAt;
  static var _keyHandlerOn = false;

  /// Physical key whose down closed a banner; swallowed until its key-up.
  static PhysicalKeyboardKey? _swallowKey;
  static KeyMessageHandler? _innerMessageHandler;
  static var _messageFilterOn = false;

  static const maxVisible = 3;

  static bool get isShowing => _items.value.any((i) => !i.closing);

  /// True when [event] dismisses (or just dismissed) a notification.
  static bool claimsKey(KeyEvent event) =>
      identical(event, _consumedEvent) ||
      (isShowing && event is KeyDownEvent && _isDismissKey(event));

  /// For text fields' `onSubmitted`: the Enter belongs to a banner (one is
  /// showing, or one was just closed by a key).
  static bool get suppressesSubmit {
    if (isShowing) return true;
    final at = _consumedAt;
    return at != null &&
        DateTime.now().difference(at) < const Duration(milliseconds: 400);
  }

  /// Root overlay of [context]; grab it before an `await` and pass it to
  /// [show] as `overlay`.
  static OverlayState overlayOf(BuildContext context) =>
      Overlay.of(context, rootOverlay: true);

  /// Completes once the notification is gone (timeout, key, or button).
  static Future<void> show(
    BuildContext? context, {
    OverlayState? overlay,
    required String title,
    Widget? body,
    String? message,
    TopNotificationTone tone = TopNotificationTone.info,
    Duration duration = const Duration(seconds: 5),
    String? actionLabel,
    VoidCallback? onAction,
    String dismissLabel = 'موافق',
    Key? key,
    Key? dismissKey,
  }) {
    final target = overlay ?? overlayOf(context!);
    if (!target.mounted) return Future.value();
    final item = _NotificationItem(
      key: key,
      dismissKey: dismissKey,
      title: title,
      body: body ??
          (message == null
              ? null
              : Text(
                  message,
                  style: const TextStyle(
                    fontSize: 13.5,
                    height: 1.35,
                    color: Color(0xFF1F2937),
                  ),
                )),
      tone: tone,
      duration: duration,
      actionLabel: actionLabel,
      onAction: onAction,
      dismissLabel: dismissLabel,
    );
    final live = _items.value.where((i) => !i.closing).toList();
    for (final old in live.skip(maxVisible - 1)) {
      old.dismiss();
    }
    _items.value = [item, ..._items.value];
    if (_host == null) {
      _host = OverlayEntry(builder: (_) => const _NotificationHost());
      target.insert(_host!);
    }
    if (!_keyHandlerOn) {
      HardwareKeyboard.instance.addHandler(_onKey);
      _keyHandlerOn = true;
    }
    _installMessageFilter();
    return item.done.future;
  }

  /// Closes every visible notification (e.g. on sign-out).
  static void dismissAll() {
    for (final item in _items.value) {
      item.dismiss();
    }
  }

  static bool _isDismissKey(KeyEvent event) {
    final key = event.logicalKey;
    return key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.escape;
  }

  static bool _onKey(KeyEvent event) {
    if (!_isDismissKey(event)) return false;
    final top = _items.value.where((i) => !i.closing).firstOrNull;
    if (top == null) return false;
    if (event is KeyDownEvent) {
      _consumedEvent = event;
      _consumedAt = DateTime.now();
      _swallowKey = event.physicalKey;
      top.dismiss();
    }
    // Swallow the repeat / key-up too so nothing underneath submits.
    return true;
  }

  static void _installMessageFilter() {
    if (_messageFilterOn) return;
    final manager = ServicesBinding.instance.keyEventManager;
    _innerMessageHandler = manager.keyMessageHandler;
    manager.keyMessageHandler = _filterMessage;
    _messageFilterOn = true;
  }

  static void _maybeRemoveMessageFilter() {
    if (!_messageFilterOn || _items.value.isNotEmpty || _swallowKey != null) {
      return;
    }
    final manager = ServicesBinding.instance.keyEventManager;
    if (identical(manager.keyMessageHandler, _filterMessage)) {
      manager.keyMessageHandler = _innerMessageHandler;
    }
    _innerMessageHandler = null;
    _messageFilterOn = false;
  }

  /// Keeps the dismissing key away from the focus tree (focused buttons,
  /// Shortcuts / Actions, Focus.onKeyEvent).
  static bool _filterMessage(KeyMessage message) {
    final at = _consumedAt;
    if (_swallowKey != null &&
        (at == null ||
            DateTime.now().difference(at) > const Duration(milliseconds: 1500))) {
      // Key-up never arrived (e.g. window lost focus): stop swallowing.
      _swallowKey = null;
      final inner = _innerMessageHandler;
      _maybeRemoveMessageFilter();
      return inner?.call(message) ?? false;
    }
    final swallow = _swallowKey;
    if (swallow != null &&
        message.events.isNotEmpty &&
        message.events.every((e) => e.physicalKey == swallow)) {
      if (message.events.any((e) => e is KeyUpEvent)) {
        _swallowKey = null;
        _maybeRemoveMessageFilter();
      }
      return true;
    }
    return _innerMessageHandler?.call(message) ?? false;
  }

  static void _remove(_NotificationItem item) {
    _items.value = [
      for (final i in _items.value)
        if (!identical(i, item)) i,
    ];
    if (!item.done.isCompleted) item.done.complete();
    if (_items.value.isNotEmpty) return;
    _host?.remove();
    _host = null;
    if (_keyHandlerOn) {
      HardwareKeyboard.instance.removeHandler(_onKey);
      _keyHandlerOn = false;
    }
    _maybeRemoveMessageFilter();
  }
}

class _NotificationItem {
  _NotificationItem({
    required this.key,
    required this.dismissKey,
    required this.title,
    required this.body,
    required this.tone,
    required this.duration,
    required this.actionLabel,
    required this.onAction,
    required this.dismissLabel,
  });

  final Key? key;
  final Key? dismissKey;
  final String title;
  final Widget? body;
  final TopNotificationTone tone;
  final Duration duration;
  final String? actionLabel;
  final VoidCallback? onAction;
  final String dismissLabel;

  final done = Completer<void>();
  var closing = false;

  /// Set by the card while mounted; runs the exit animation.
  VoidCallback? _close;

  void dismiss() {
    if (closing) return;
    closing = true;
    final close = _close;
    if (close != null) {
      close();
    } else {
      TopCountdownNotification._remove(this);
    }
  }
}

class _NotificationHost extends StatelessWidget {
  const _NotificationHost();

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return Positioned(
      top: media.padding.top + 16,
      left: 0,
      right: 0,
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 500,
              maxHeight: media.size.height * 0.8,
            ),
            child: ValueListenableBuilder<List<_NotificationItem>>(
              valueListenable: TopCountdownNotification._items,
              builder: (context, items, _) => Directionality(
                textDirection: TextDirection.rtl,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final item in items)
                      Flexible(
                        child: _CountdownCard(key: ObjectKey(item), item: item),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CountdownCard extends StatefulWidget {
  const _CountdownCard({super.key, required this.item});

  final _NotificationItem item;

  @override
  State<_CountdownCard> createState() => _CountdownCardState();
}

class _CountdownCardState extends State<_CountdownCard>
    with TickerProviderStateMixin {
  late final AnimationController _entrance = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 250),
    reverseDuration: const Duration(milliseconds: 200),
  );
  late final AnimationController _countdown = AnimationController(
    vsync: this,
    duration: widget.item.duration,
    value: 1,
  );
  late final Animation<double> _curve = CurvedAnimation(
    parent: _entrance,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  @override
  void initState() {
    super.initState();
    widget.item._close = _close;
    _entrance.forward();
    _countdown.reverse().whenComplete(() {
      if (mounted && _countdown.value == 0) widget.item.dismiss();
    });
  }

  Future<void> _close() async {
    _countdown.stop();
    if (mounted) {
      try {
        await _entrance.reverse().orCancel;
      } on TickerCanceled {
        // Disposed mid-animation; still remove below.
      }
    }
    TopCountdownNotification._remove(widget.item);
  }

  @override
  void dispose() {
    widget.item._close = null;
    _entrance.dispose();
    _countdown.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final tone = item.tone;
    final totalSeconds = math.max(1, item.duration.inSeconds);
    return FadeTransition(
      opacity: _curve,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, -0.35),
          end: Offset.zero,
        ).animate(_curve),
        child: Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Material(
            key: item.key,
            color: Colors.transparent,
            child: Container(
              decoration: BoxDecoration(
                color: Color.alphaBlend(
                  tone.tint.withValues(alpha: 0.55),
                  Colors.white,
                ),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: tone.border),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x33000000),
                    blurRadius: 18,
                    offset: Offset(0, 6),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(13),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AnimatedBuilder(
                      animation: _countdown,
                      builder: (context, _) => Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: FractionallySizedBox(
                          widthFactor: _countdown.value,
                          child: Container(height: 4, color: tone.accent),
                        ),
                      ),
                    ),
                    Flexible(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Icon(tone.icon, color: tone.accent, size: 22),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    item.title,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w900,
                                      color: Color(0xFF111827),
                                    ),
                                  ),
                                ),
                                AnimatedBuilder(
                                  animation: _countdown,
                                  builder: (context, _) => _CountdownPill(
                                    seconds: math.min(
                                      totalSeconds,
                                      (_countdown.value * totalSeconds).ceil(),
                                    ),
                                    color: tone.accent,
                                  ),
                                ),
                              ],
                            ),
                            if (item.body != null) ...[
                              const SizedBox(height: 8),
                              Flexible(
                                child: SingleChildScrollView(child: item.body),
                              ),
                            ],
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Text(
                                  'Enter أو Esc للإغلاق',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: Colors.grey.shade600,
                                  ),
                                ),
                                const Spacer(),
                                if (item.actionLabel != null)
                                  TextButton(
                                    onPressed: () {
                                      item.onAction?.call();
                                      item.dismiss();
                                    },
                                    style: TextButton.styleFrom(
                                      foregroundColor: tone.accent,
                                      visualDensity: VisualDensity.compact,
                                    ),
                                    child: Text(
                                      item.actionLabel!,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                const SizedBox(width: 4),
                                FilledButton(
                                  key: item.dismissKey,
                                  onPressed: item.dismiss,
                                  style: FilledButton.styleFrom(
                                    backgroundColor: tone.accent,
                                    foregroundColor: Colors.white,
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                    ),
                                  ),
                                  child: Text(item.dismissLabel),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CountdownPill extends StatelessWidget {
  const _CountdownPill({required this.seconds, required this.color});

  final int seconds;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('top-notification-countdown'),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.timer_outlined, size: 14, color: color),
          const SizedBox(width: 4),
          Text(
            '$seconds',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w900,
              color: color,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
