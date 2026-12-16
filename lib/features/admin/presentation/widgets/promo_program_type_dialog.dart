import 'package:flutter/material.dart';

import '../../../../core/theme/app_palette.dart';
import 'item_promo_program_dialog.dart';

/// Entry modal: pick promotion program type (Phase 1 = ترويج صنف only).
Future<void> showPromoProgramTypeDialog(
  BuildContext context, {
  List<Map<String, dynamic>> selectedProducts = const [],
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => _PromoProgramTypeDialog(
      host: context,
      selectedProducts: selectedProducts,
    ),
  );
}

class _PromoProgramTypeDialog extends StatelessWidget {
  const _PromoProgramTypeDialog({
    required this.host,
    required this.selectedProducts,
  });

  final BuildContext host;
  final List<Map<String, dynamic>> selectedProducts;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.local_offer_rounded),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'إنشاء برنامج ترويج',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _TypeCard(
              title: 'ترويج صنف',
              subtitle: 'تحديد سعر عرض لكل باركود خلال فترة زمنية',
              icon: Icons.qr_code_2_rounded,
              enabled: true,
              onTap: () {
                Navigator.of(context).pop();
                showItemPromoProgramDialog(
                  host,
                  selectedProducts: selectedProducts,
                );
              },
            ),
            const SizedBox(height: 10),
            const _TypeCard(
              title: 'ترويج مجموعات',
              subtitle: 'عروض المجموعات والأقسام',
              icon: Icons.category_rounded,
              enabled: false,
              badge: 'المرحلة القادمة',
            ),
            const SizedBox(height: 10),
            const _TypeCard(
              title: 'ترويج أصناف كميات',
              subtitle: 'اشترِ X واحصل على خصم / قطعة مجانية',
              icon: Icons.layers_rounded,
              enabled: false,
              badge: 'المرحلة القادمة',
            ),
            const SizedBox(height: 8),
            Text(
              'Phase 1: ترويج صنف فقط — يُحفظ في فوجيتسو كـ prom_type = 3',
              style: TextStyle(fontSize: 12, color: palette.muted),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('إغلاق'),
        ),
      ],
    );
  }
}

class _TypeCard extends StatelessWidget {
  const _TypeCard({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.enabled,
    this.badge,
    this.onTap,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final bool enabled;
  final String? badge;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final border = enabled ? palette.accent : palette.border;
    return Material(
      color: enabled
          ? palette.accent.withValues(alpha: 0.06)
          : palette.card,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: border),
          ),
          child: Row(
            children: [
              Icon(
                icon,
                size: 28,
                color: enabled ? palette.accent : palette.muted,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            style: TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 16,
                              color: enabled
                                  ? palette.onSurface
                                  : palette.muted,
                            ),
                          ),
                        ),
                        if (badge != null)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: palette.muted.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              badge!,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                color: palette.muted,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: TextStyle(color: palette.muted, fontSize: 13),
                    ),
                  ],
                ),
              ),
              if (enabled)
                Icon(Icons.chevron_left, color: palette.accent),
            ],
          ),
        ),
      ),
    );
  }
}
