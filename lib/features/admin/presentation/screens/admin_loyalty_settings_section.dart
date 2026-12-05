import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/network/supabase_providers.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../rewards/domain/loyalty_redemption.dart';
import '../../../rewards/domain/repositories/loyalty_repository.dart';
import '../../../rewards/presentation/providers/rewards_providers.dart';

/// «نقاط الولاء» rates card under إدارة النظام.
class AdminLoyaltySettingsSection extends ConsumerStatefulWidget {
  const AdminLoyaltySettingsSection({super.key});

  @override
  ConsumerState<AdminLoyaltySettingsSection> createState() =>
      _AdminLoyaltySettingsSectionState();
}

class _AdminLoyaltySettingsSectionState
    extends ConsumerState<AdminLoyaltySettingsSection> {
  final _earnCtrl = TextEditingController();
  final _redeemCtrl = TextEditingController();
  final _minCtrl = TextEditingController();
  var _loaded = false;
  var _saving = false;

  @override
  void dispose() {
    _earnCtrl.dispose();
    _redeemCtrl.dispose();
    _minCtrl.dispose();
    super.dispose();
  }

  void _apply(LoyaltySettings s) {
    _earnCtrl.text = '${s.pointsPerEgpEarn}';
    _redeemCtrl.text = '${s.pointsPerEgpRedeem}';
    _minCtrl.text = '${s.minRedeemPoints}';
    _loaded = true;
  }

  Future<void> _save() async {
    final earn = int.tryParse(_earnCtrl.text.trim()) ?? 0;
    final redeem = int.tryParse(_redeemCtrl.text.trim()) ?? 0;
    final minPts = int.tryParse(_minCtrl.text.trim()) ?? 0;
    if (earn < 1 || redeem < 1 || minPts < 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('أدخل قيماً صحيحة أكبر من صفر')),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      await ref.read(supabaseClientProvider).from('loyalty_settings').update({
        'points_per_egp_earn': earn,
        'points_per_egp_redeem': redeem,
        'min_redeem_points': minPts,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }).eq('id', 1);
      ref.invalidate(loyaltySettingsProvider);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم حفظ إعدادات نقاط الولاء')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تعذر الحفظ: $e')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final async = ref.watch(loyaltySettingsProvider);
    async.whenData((s) {
      if (!_loaded) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_loaded) setState(() => _apply(s));
        });
      }
    });

    return async.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('تعذر التحميل: $e')),
      data: (_) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'إعدادات نقاط الولاء',
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 20,
            ),
          ),
          const SizedBox(height: 12),
          Container(
            key: const Key('loyalty-settings-card'),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: palette.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: palette.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'نموذج الكاش باك 1%',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 17),
                ),
                const SizedBox(height: 6),
                Text(
                  'كل 1 جنيه مشتريات = ${_earnCtrl.text.isEmpty ? LoyaltyRates.pointsPerEgpEarn : _earnCtrl.text} نقطة • '
                  'كل ${_redeemCtrl.text.isEmpty ? LoyaltyRates.pointsPerEgpRedeem : _redeemCtrl.text} نقطة = 1 جنيه خصم',
                  style: TextStyle(color: palette.muted, fontSize: 13),
                ),
                const SizedBox(height: 16),
                _numField(
                  controller: _earnCtrl,
                  label: 'نقاط لكل جنيه مشتريات (points_per_egp)',
                  hint: '1',
                ),
                const SizedBox(height: 12),
                _numField(
                  controller: _redeemCtrl,
                  label: 'نقاط لكل جنيه خصم (points_per_egp_redeem)',
                  hint: '100',
                ),
                const SizedBox(height: 12),
                _numField(
                  controller: _minCtrl,
                  label: 'الحد الأدنى للاستبدال (min_redeem_points)',
                  hint: '2500',
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  key: const Key('save-loyalty-settings'),
                  onPressed: _saving ? null : _save,
                  icon: _saving
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.save_rounded),
                  label: Text(_saving ? 'جاري الحفظ…' : 'حفظ الإعدادات'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _numField({
    required TextEditingController controller,
    required String label,
    required String hint,
  }) {
    return TextField(
      controller: controller,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }
}
