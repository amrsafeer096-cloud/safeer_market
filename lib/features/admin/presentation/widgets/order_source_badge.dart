import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';

/// Compact source pill: orange «تليفون» or indigo «التطبيق».
class OrderSourceBadge extends StatelessWidget {
  const OrderSourceBadge({
    super.key,
    required this.isPhoneOrder,
    this.compact = false,
  });

  final bool isPhoneOrder;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final phone = isPhoneOrder;
    final bg = phone
        ? Colors.orange.withValues(alpha: 0.15)
        : const Color(0xFF3949AB).withValues(alpha: 0.14);
    final fg = phone ? Colors.orange.shade800 : const Color(0xFF303F9F);
    final label = phone ? l10n.phoneOrderBadge : l10n.appOrderBadge;
    final icon = phone ? Icons.phone_in_talk_rounded : Icons.smartphone_rounded;

    return Container(
      key: Key(phone ? 'order-source-phone' : 'order-source-app'),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 8,
        vertical: compact ? 2 : 3,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: compact ? 11 : 13, color: fg),
          SizedBox(width: compact ? 3 : 4),
          Text(
            label,
            style: TextStyle(
              fontSize: compact ? 10 : 11,
              fontWeight: FontWeight.w800,
              color: fg,
            ),
          ),
        ],
      ),
    );
  }
}
