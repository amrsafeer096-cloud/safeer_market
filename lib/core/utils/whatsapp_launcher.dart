import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../features/auth/domain/customer_phone.dart';
import '../../features/home/presentation/widgets/whatsapp_icon.dart';

/// Opens WhatsApp chat for [phone] (`wa.me`) in a new tab / external app.
Future<void> openWhatsAppChat(
  BuildContext context,
  String? phone, {
  PhoneCountry? country,
  String? nationalRaw,
}) async {
  final digits = country != null && (nationalRaw ?? '').trim().isNotEmpty
      ? CustomerPhone.whatsAppNumberFromParts(country, nationalRaw!)
      : CustomerPhone.whatsAppNumber(phone);
  if (digits == null) return;
  final uri = Uri.parse('https://wa.me/$digits');
  final ok = await canLaunchUrl(uri) &&
      await launchUrl(uri, mode: LaunchMode.externalApplication);
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('تعذّر فتح واتساب')),
    );
  }
}

/// Compact official WhatsApp mark for phone fields / order headers.
class WhatsAppIconButton extends StatelessWidget {
  const WhatsAppIconButton({
    super.key,
    required this.onPressed,
    this.size = 20,
    this.tooltip = 'واتساب',
  });

  final VoidCallback? onPressed;
  final double size;
  final String tooltip;

  static const green = Color(0xFF25D366);

  @override
  Widget build(BuildContext context) {
    final markSize = size + 4;
    return IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: BoxConstraints(minWidth: size + 12, minHeight: size + 12),
      onPressed: onPressed,
      icon: Opacity(
        opacity: onPressed == null ? 0.45 : 1,
        child: WhatsAppIcon(
          size: markSize,
          color: onPressed == null ? Colors.grey : green,
        ),
      ),
    );
  }
}
