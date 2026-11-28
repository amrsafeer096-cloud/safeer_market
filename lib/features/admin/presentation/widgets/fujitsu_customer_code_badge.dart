import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/app_palette.dart';
import '../../domain/phone_order.dart';

/// Compact «كود: 2002215» pill for Fujitsu `fujitsu_customer_no`.
/// Hidden when the customer is not synced yet (null / 0).
class FujitsuCustomerCodeBadge extends StatelessWidget {
  const FujitsuCustomerCodeBadge({
    super.key,
    required this.customer,
    this.compact = false,
    this.showCopy = true,
  });

  final PhoneOrderCustomer customer;
  final bool compact;
  final bool showCopy;

  @override
  Widget build(BuildContext context) {
    if (!customer.hasFujitsuCustomerCode) {
      return const SizedBox.shrink();
    }
    final code = customer.fujitsuCustomerNo!;
    final palette = context.palette;
    final label = 'كود: $code';

    Future<void> copy() async {
      await Clipboard.setData(ClipboardData(text: '$code'));
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(
          duration: Duration(seconds: 2),
          content: Text('تم نسخ كود العميل'),
        ));
    }

    return Material(
      color: palette.accent.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        key: const Key('fujitsu-customer-code-badge'),
        borderRadius: BorderRadius.circular(999),
        onTap: showCopy ? copy : null,
        child: Padding(
          padding: EdgeInsetsDirectional.fromSTEB(
            compact ? 8 : 10,
            compact ? 3 : 4,
            showCopy ? 4 : (compact ? 8 : 10),
            compact ? 3 : 4,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: compact ? 11.5 : 12.5,
                  fontWeight: FontWeight.w900,
                  color: palette.accent,
                  height: 1.1,
                ),
              ),
              if (showCopy) ...[
                const SizedBox(width: 2),
                Icon(Icons.copy, size: compact ? 13 : 14, color: palette.accent),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
