import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';

/// Compact source pill: orange «تليفون», indigo «التطبيق», or teal «أوردر خارجي».
class OrderSourceBadge extends StatelessWidget {
  const OrderSourceBadge({
    super.key,
    this.orderSource,
    @Deprecated('Pass orderSource instead') this.isPhoneOrder,
    this.compact = false,
  });

  /// Raw `orders.order_source` (`phone`, `app`, `external`, …).
  final String? orderSource;

  /// Legacy binary flag when [orderSource] is null.
  @Deprecated('Pass orderSource instead')
  final bool? isPhoneOrder;

  final bool compact;

  String get _source {
    final raw = (orderSource ?? '').trim().toLowerCase();
    if (raw.isNotEmpty) return raw;
    // ignore: deprecated_member_use_from_same_package
    if (isPhoneOrder == true) return 'phone';
    // ignore: deprecated_member_use_from_same_package
    if (isPhoneOrder == false) return 'app';
    return 'app';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final source = _source;
    final isExternal = source == 'external';
    final isPhone = source == 'phone' ||
        source == 'call' ||
        source == 'call_center';

    final Color bg;
    final Color fg;
    final String label;
    final IconData icon;
    final String keyId;

    if (isExternal) {
      bg = const Color(0xFF00695C).withValues(alpha: 0.14);
      fg = const Color(0xFF004D40);
      label = 'أوردر خارجي';
      icon = Icons.delivery_dining_rounded;
      keyId = 'order-source-external';
    } else if (isPhone) {
      bg = Colors.orange.withValues(alpha: 0.15);
      fg = Colors.orange.shade800;
      label = l10n.phoneOrderBadge;
      icon = Icons.phone_in_talk_rounded;
      keyId = 'order-source-phone';
    } else {
      bg = const Color(0xFF3949AB).withValues(alpha: 0.14);
      fg = const Color(0xFF303F9F);
      label = l10n.appOrderBadge;
      icon = Icons.smartphone_rounded;
      keyId = 'order-source-app';
    }

    return Container(
      key: Key(keyId),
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
