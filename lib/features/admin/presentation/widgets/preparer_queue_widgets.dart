import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../services/preparer_switch_notifications.dart';
import '../../domain/preparer_queue_rules.dart';

/// «الأولوية الآن (الأقدم)» on the oldest waiting order.
class FifoPriorityBadge extends StatelessWidget {
  const FifoPriorityBadge({super.key, this.large = false});

  final bool large;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
          horizontal: large ? 12 : 8, vertical: large ? 6 : 4),
      decoration: BoxDecoration(
        color: const Color(0xFF0F2A4A),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFF22C55E), width: 1.4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.flag_rounded,
              size: large ? 16 : 13, color: const Color(0xFF4ADE80)),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              fifoPriorityBadgeLabel,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white,
                fontSize: large ? 13 : 11,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

void showPreparerBlockSnack(BuildContext context, PreparerBlock block) {
  final messenger = ScaffoldMessenger.of(context);
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(SnackBar(
    content: Text(block.snackMessage),
    backgroundColor: block.reason == PreparerBlockReason.fifo
        ? const Color(0xFF0F2A4A)
        : Colors.red.shade700,
    duration: const Duration(seconds: 3),
  ));
}

/// Red warning above a blocked claim / switch button.
class PreparerBlockBanner extends StatelessWidget {
  const PreparerBlockBanner({super.key, required this.block, this.onTap});

  final PreparerBlock block;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.red.shade50,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: Colors.red.shade400, width: 1.4),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.block_rounded, color: Colors.red.shade700, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  block.message,
                  style: TextStyle(
                    color: Colors.red.shade800,
                    fontWeight: FontWeight.w900,
                    fontSize: 13,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Looks disabled; tapping only explains why the action is locked.
class PreparerLockedButton extends StatelessWidget {
  const PreparerLockedButton({
    super.key,
    required this.title,
    required this.block,
  });

  final String title;
  final PreparerBlock block;

  @override
  Widget build(BuildContext context) {
    final fifo =
        block.reason == PreparerBlockReason.fifo && block.order != null;
    final color = fifo ? Colors.blueGrey.shade700 : Colors.red.shade700;
    return Tooltip(
      message: block.message,
      child: Semantics(
        button: true,
        enabled: false,
        child: InkWell(
          onTap: () => showPreparerBlockSnack(context, block),
          borderRadius: BorderRadius.circular(14),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            decoration: BoxDecoration(
              color: Colors.grey.shade200,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: color.withValues(alpha: 0.45)),
            ),
            child: Row(
              children: [
                Icon(Icons.lock_rounded, color: color, size: 26),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        fifo ? fifoLockedLabel(block.order!) : title,
                        style: TextStyle(
                          color: color,
                          fontWeight: FontWeight.w900,
                          fontSize: 15,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        fifo ? title : block.message,
                        style: TextStyle(
                          color: Colors.grey.shade700,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class PreparerSwitchNotificationToggle extends StatefulWidget {
  const PreparerSwitchNotificationToggle({
    super.key,
    this.contentPadding = EdgeInsets.zero,
  });

  final EdgeInsetsGeometry contentPadding;

  @override
  State<PreparerSwitchNotificationToggle> createState() =>
      _PreparerSwitchNotificationToggleState();
}

class _PreparerSwitchNotificationToggleState
    extends State<PreparerSwitchNotificationToggle> {
  final _prefs = PreparerSwitchNotifications.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_prefs.load());
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _prefs,
      builder: (context, _) => SwitchListTile(
        key: const Key('notify-preparer-order-switch'),
        contentPadding: widget.contentPadding,
        title: const Text(
          PreparerSwitchNotifications.label,
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        subtitle: const Text(PreparerSwitchNotifications.subtitle),
        value: _prefs.enabled,
        onChanged: (v) => unawaited(_prefs.setEnabled(v)),
      ),
    );
  }
}

Future<void> showPreparerSwitchNotificationMenu(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        key: const Key('bell-notification-menu'),
        title: const Text('إعدادات التنبيهات'),
        content: const SizedBox(
          width: 380,
          child: PreparerSwitchNotificationToggle(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    ),
  );
}
