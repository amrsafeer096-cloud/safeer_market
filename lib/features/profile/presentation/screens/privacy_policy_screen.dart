import 'package:flutter/material.dart';

import '../../../../core/config/support_contact.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../../core/widgets/app_logo.dart';
import '../../../../core/widgets/mobile_frame.dart';
import '../../../../l10n/app_localizations.dart';

/// Full Arabic «سياسة الخصوصية والشروط» for the customer app.
class PrivacyPolicyScreen extends StatelessWidget {
  const PrivacyPolicyScreen({super.key});

  static const _lastUpdated = '٨ ديسمبر ٢٠٢٥';

  static const _sections = <_PolicySection>[
    _PolicySection(
      icon: Icons.shield_outlined,
      title: 'حماية البيانات والخصوصية',
      body:
          'نلتزم في سفير ماركت بحماية جميع بياناتك الشخصية بشكل صارم، بما في ذلك '
          'الاسم ورقم الهاتف وعناوين التوصيل وسجل الطلبات. تُحفظ هذه البيانات '
          'مشفّرة وتُستخدم فقط لتنفيذ طلباتك، وتحسين الخدمة، وإبلاغك بتحديثات '
          'التوصيل والحالة.\n\n'
          'لا نبيع بياناتك ولا نشاركها مع أي طرف ثالث غير مخوّل، ولا نستخدمها '
          'لأغراض أخرى دون موافقتك أو ما يقتضيه القانون.',
    ),
    _PolicySection(
      icon: Icons.credit_card_rounded,
      title: 'الدفع الإلكتروني واسترجاع المدفوعات البنكية',
      body:
          'تتم معالجة المدفوعات الإلكترونية ببطاقات فيزا وماستركارد عبر بوابات '
          'دفع بنكية معتمدة وآمنة. لا تحتفظ سفير ماركت بأرقام البطاقات الكاملة '
          'أو رموز CVV على أنظمتها.\n\n'
          'في حالة إلغاء أو استرجاع طلب مدفوع بالبطاقة البنكية (الفيزا / ماستركارد)، '
          'يتم رد المبلغ المستحق إلى نفس البطاقة خلال مدة تصل إلى ١٤ يوم عمل '
          '(حسب دورة التسوية الخاصة بالبنك المصدر للبطاقة).',
    ),
    _PolicySection(
      icon: Icons.stars_rounded,
      title: 'نظام نقاط الولاء والمكافآت',
      body:
          'يحصل العملاء على نقاط ولاء تلقائياً عند إتمام الطلبات المؤهّلة عبر '
          'التطبيق، وكذلك من خلال الألعاب والعروض الترويجية داخل التطبيق.\n\n'
          'يمكن استبدال النقاط المتراكمة عند وصول رصيد الحساب إلى الحد الأدنى '
          'البالغ ٢٬٥٠٠ نقطة، وذلك من الفرع أو عبر خيارات الاستبدال المتاحة '
          'في التطبيق.\n\n'
          'ليس للنقاط قيمة نقدية مستقلة للسحب خارج عمليات الاستبدال لدى سفير '
          'ماركت. وتحتفظ سفير ماركت بحق تحديث شروط البرنامج أو تعديل رصيد '
          'النقاط في حال إرجاع أو إلغاء الطلبات المرتبطة بها.',
    ),
    _PolicySection(
      icon: Icons.local_shipping_outlined,
      title: 'الطلبات والتوصيل والاسترجاع',
      body:
          'يتحمّل العميل مسؤولية إدخال عنوان توصيل دقيق ورقم هاتف فعّال ضمن '
          'مناطق التوصيل المدعومة في مدينة نصر، والالتزام بتعليمات التوصيل '
          'المذكورة عند الطلب.\n\n'
          'عند الاستلام، يُرجى فحص الأصناف الطازجة والمجمدة فوراً. أما '
          'المنتجات المعبّأة والمغلقة فيمكن إرجاعها أو استبدالها وهي بحالتها '
          'الأصلية مع إيصال الشراء وفقاً لسياسة الاسترجاع المتبعة في السوبر ماركت.',
    ),
    _PolicySection(
      icon: Icons.support_agent_rounded,
      title: 'التواصل والدعم',
      body:
          'للاستفسارات المتعلقة بالخصوصية أو الطلبات أو نقاط الولاء، يمكنكم '
          'التواصل مع فريق خدمة عملاء سفير ماركت:\n\n'
          '• الفرع: الحي السابع، مدينة نصر\n'
          '• الهاتف / واتساب: ${SupportContact.phone}\n'
          '• الدعم داخل التطبيق من قائمة حسابي / المزيد',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final palette = context.palette;

    return MobileFrame(
      child: Scaffold(
        backgroundColor: palette.surface,
        appBar: AppBar(
          title: Text(l10n.privacyAndTerms),
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            _HeaderCard(lastUpdated: _lastUpdated),
            const SizedBox(height: 16),
            for (final section in _sections) ...[
              _SectionCard(section: section),
              const SizedBox(height: 12),
            ],
            Text(
              'باستخدامك لتطبيق سفير ماركت فإنك تقرّ باطلاعك على هذه السياسة '
              'والموافقة على بنودها.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                height: 1.6,
                color: palette.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HeaderCard extends StatelessWidget {
  const _HeaderCard({required this.lastUpdated});

  final String lastUpdated;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
          colors: [AppColors.primary, AppColors.primaryDark],
        ),
        borderRadius: BorderRadius.circular(22),
        boxShadow: palette.isDark
            ? null
            : [
                BoxShadow(
                  color: AppColors.primary.withValues(alpha: 0.22),
                  blurRadius: 18,
                  offset: const Offset(0, 8),
                ),
              ],
      ),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.14),
              shape: BoxShape.circle,
            ),
            child: const AppLogo(size: 52, fallbackColor: Colors.white),
          ),
          const SizedBox(height: 14),
          const Text(
            'سفير ماركت',
            style: TextStyle(
              color: Colors.white,
              fontSize: 22,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'سياسة الخصوصية والشروط',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.92),
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text(
              'آخر تحديث: $lastUpdated',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.88),
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.section});

  final _PolicySection section;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: palette.muted.withValues(alpha: 0.12),
        ),
        boxShadow: palette.isDark
            ? null
            : [
                BoxShadow(
                  color: AppColors.primary.withValues(alpha: 0.05),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  section.icon,
                  color: AppColors.primary,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  section.title,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: palette.onSurface,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            section.body,
            style: TextStyle(
              fontSize: 14,
              height: 1.75,
              color: palette.onSurface.withValues(alpha: 0.88),
            ),
          ),
        ],
      ),
    );
  }
}

class _PolicySection {
  const _PolicySection({
    required this.icon,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final String title;
  final String body;
}
