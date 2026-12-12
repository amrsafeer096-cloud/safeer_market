import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:intl/intl.dart' hide TextDirection;
import 'package:pasteboard/pasteboard.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/constants/app_currency.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../../core/web/web_file_download.dart';
import '../../../../core/web/web_image_clipboard.dart';
import '../../../../core/widgets/app_logo.dart';
import '../../../home/domain/entities/product.dart';
import '../../../home/presentation/widgets/product_image.dart';

/// Safeer Market branch line printed on every flyer page.
const _branchAddress = '77 شارع المهدي بن بركة - الحي السابع - مدينة نصر';

/// Seasonal / occasion flyer themes for WhatsApp-ready 9:16 pages.
enum PromoMagazineTheme {
  ramadan(
    'رمضان كريم',
    'عروض رمضان من سفير ماركت',
    Color(0xFF0B3D6E),
    Color(0xFF0F5C4C),
    Color(0xFFD4A017),
  ),
  eidFitr(
    'عيد الفطر المبارك',
    'عروض عيد الفطر من سفير ماركت',
    Color(0xFF1E3A8A),
    Color(0xFFD32F2F),
    Color(0xFFD4A017),
  ),
  eidAdha(
    'عيد الأضحى المبارك',
    'عروض عيد الأضحى من سفير ماركت',
    Color(0xFF7F1D1D),
    Color(0xFF0B3D6E),
    Color(0xFFD4A017),
  ),
  summer(
    'الصيف والانتعاش',
    'عروض الصيف من سفير ماركت',
    Color(0xFF0284C7),
    Color(0xFFE11D48),
    Color(0xFF0B3D6E),
  ),
  winter(
    'الشتاء والدفا',
    'عروض الشتاء من سفير ماركت',
    Color(0xFF0B3D6E),
    Color(0xFF1E3A5F),
    Color(0xFFDC2626),
  ),
  spring(
    'الربيع',
    'عروض الربيع من سفير ماركت',
    Color(0xFF0F766E),
    Color(0xFF059669),
    Color(0xFFD32F2F),
  ),
  autumn(
    'الخريف / العودة للمدارس',
    'عروض الخريف من سفير ماركت',
    Color(0xFF9A3412),
    Color(0xFF0B3D6E),
    Color(0xFFD32F2F),
  ),
  classic(
    'عروض سفير ماركت الرسمية',
    'عروض سفير ماركت',
    AppColors.primary,
    AppColors.primaryDark,
    AppColors.secondary,
  );

  const PromoMagazineTheme(
    this.label,
    this.headline,
    this.primary,
    this.secondary,
    this.accent,
  );

  final String label;
  final String headline;
  final Color primary;
  final Color secondary;
  final Color accent;
}

Future<void> showPromotionalMagazineGenerator(
  BuildContext context, {
  required List<Product> products,
  DateTime? initialStart,
  DateTime? initialEnd,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _PromoMagazineDialog(
      products: products,
      initialStart: initialStart,
      initialEnd: initialEnd,
    ),
  );
}

class _PromoMagazineDialog extends StatefulWidget {
  const _PromoMagazineDialog({
    required this.products,
    this.initialStart,
    this.initialEnd,
  });

  final List<Product> products;
  final DateTime? initialStart;
  final DateTime? initialEnd;

  @override
  State<_PromoMagazineDialog> createState() => _PromoMagazineDialogState();
}

class _PromoMagazineDialogState extends State<_PromoMagazineDialog> {
  static const _pageW = 1080.0;
  static const _pageH = 1920.0;
  static const _perPage = 8;

  var _theme = PromoMagazineTheme.classic;
  late DateTime? _start;
  late DateTime? _end;
  var _untilStock = false;
  var _pageIndex = 0;
  var _busy = false;
  final _keys = <GlobalKey>[];

  List<List<Product>> get _pages {
    final items = widget.products;
    if (items.isEmpty) return const [];
    return [
      for (var i = 0; i < items.length; i += _perPage)
        items.sublist(i, (i + _perPage).clamp(0, items.length)),
    ];
  }

  String get _validityBanner {
    if (_untilStock || (_start == null && _end == null)) {
      return 'العرض ساري حتى نفاذ الكمية';
    }
    final fmt = DateFormat('dd/MM/yyyy');
    if (_start != null && _end != null) {
      return 'العرض ساري من ${fmt.format(_start!)} إلى ${fmt.format(_end!)}';
    }
    if (_end != null) return 'العرض ساري حتى ${fmt.format(_end!)}';
    return 'العرض ساري من ${fmt.format(_start!)}';
  }

  @override
  void initState() {
    super.initState();
    _start = widget.initialStart;
    _end = widget.initialEnd;
    _untilStock = _start == null && _end == null;
    _ensureKeys();
    if (widget.initialStart == null && widget.initialEnd == null) {
      unawaited(_loadDefaultPeriod());
    }
  }

  Future<void> _loadDefaultPeriod() async {
    try {
      final row = await Supabase.instance.client
          .from('app_settings')
          .select('value')
          .eq('key', 'default_offer_period')
          .maybeSingle();
      if (row == null || !mounted) return;
      final value = row['value'];
      if (value is! Map) return;
      final untilStock = value['until_stock'] == true;
      final start = DateTime.tryParse('${value['start'] ?? ''}');
      final end = DateTime.tryParse('${value['end'] ?? ''}');
      setState(() {
        _untilStock = untilStock || (start == null && end == null);
        _start = untilStock ? null : start;
        _end = untilStock ? null : end;
      });
    } catch (_) {}
  }

  void _ensureKeys() {
    final n = _pages.length;
    while (_keys.length < n) {
      _keys.add(GlobalKey());
    }
    if (_keys.length > n) {
      _keys.removeRange(n, _keys.length);
    }
  }

  Future<void> _pickDate({required bool start}) async {
    final initial = (start ? _start : _end) ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2024),
      lastDate: DateTime(2035),
    );
    if (picked == null) return;
    setState(() {
      _untilStock = false;
      if (start) {
        _start = picked;
      } else {
        _end = picked;
      }
    });
  }

  Future<Uint8List?> _capture(GlobalKey key) async {
    final boundary =
        key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return null;
    final image = await boundary.toImage(pixelRatio: 1.5);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    return bytes?.buffer.asUint8List();
  }

  Future<void> _copyCurrent() async {
    if (_keys.isEmpty) return;
    setState(() => _busy = true);
    try {
      final bytes = await _capture(_keys[_pageIndex.clamp(0, _keys.length - 1)]);
      if (bytes == null) throw Exception('capture failed');
      var ok = false;
      if (kIsWeb) {
        ok = await copyImageBlobToWebClipboard(bytes);
      }
      if (!ok) {
        await Pasteboard.writeImage(bytes);
        ok = true;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        backgroundColor: ok ? AppColors.success : AppColors.secondary,
        content: Text(ok
            ? 'تم نسخ صورة الصفحة إلى الحافظة'
            : 'تعذّر النسخ — جرب التحميل'),
      ));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          backgroundColor: AppColors.secondary,
          content: Text('تعذّر نسخ الصورة'),
        ));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<List<Uint8List>> _captureAllPages() async {
    final out = <Uint8List>[];
    for (var i = 0; i < _keys.length; i++) {
      setState(() => _pageIndex = i);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final bytes = await _capture(_keys[i]);
      if (bytes != null) out.add(bytes);
    }
    return out;
  }

  Future<void> _downloadAllPng() async {
    if (_keys.isEmpty) return;
    setState(() => _busy = true);
    try {
      final pages = await _captureAllPages();
      for (var i = 0; i < pages.length; i++) {
        await downloadBytesToDevice(
          pages[i],
          filename: 'safeer-offers-p${i + 1}.png',
          mimeType: 'image/png',
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        backgroundColor: AppColors.success,
        content: Text('تم تحميل ${pages.length} صورة PNG'),
      ));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          backgroundColor: AppColors.secondary,
          content: Text('تعذّر التحميل'),
        ));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _downloadPdf() async {
    if (_keys.isEmpty) return;
    setState(() => _busy = true);
    try {
      final pages = await _captureAllPages();
      final doc = pw.Document();
      const pageFormat = PdfPageFormat(1080, 1920);
      for (final bytes in pages) {
        final image = pw.MemoryImage(bytes);
        doc.addPage(
          pw.Page(
            pageFormat: pageFormat,
            margin: pw.EdgeInsets.zero,
            build: (_) => pw.SizedBox(
              width: pageFormat.width,
              height: pageFormat.height,
              child: pw.Image(image, fit: pw.BoxFit.cover),
            ),
          ),
        );
      }
      final pdfBytes = await doc.save();
      await downloadBytesToDevice(
        Uint8List.fromList(pdfBytes),
        filename: 'safeer-offers-magazine.pdf',
        mimeType: 'application/pdf',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        backgroundColor: AppColors.success,
        content: Text('تم تحميل ملف PDF'),
      ));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          backgroundColor: AppColors.secondary,
          content: Text('تعذّر إنشاء PDF'),
        ));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _persistDefaultPeriod() async {
    try {
      await Supabase.instance.client.from('app_settings').upsert({
        'key': 'default_offer_period',
        'value': {
          'until_stock': _untilStock,
          'start': _start?.toIso8601String(),
          'end': _end?.toIso8601String(),
        },
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
    } catch (_) {
      // Table may not exist yet — magazine still works locally.
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final pages = _pages;
    _ensureKeys();
    final pageCount = pages.length;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1100, maxHeight: 860),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'إنشاء مجلة عروض',
                      style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18),
                    ),
                  ),
                  Text(
                    '${widget.products.length} صنف · $pageCount صفحة',
                    style: TextStyle(color: palette.muted, fontWeight: FontWeight.w700),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 300,
                    child: ListView(
                      padding: const EdgeInsets.all(12),
                      children: [
                        Text(
                          'اختر القالب',
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            color: palette.muted,
                          ),
                        ),
                        const SizedBox(height: 8),
                        for (final theme in PromoMagazineTheme.values)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Material(
                              color: _theme == theme
                                  ? theme.primary.withValues(alpha: 0.12)
                                  : palette.card,
                              borderRadius: BorderRadius.circular(10),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(10),
                                onTap: () => setState(() => _theme = theme),
                                child: Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: _theme == theme
                                          ? theme.primary
                                          : palette.border,
                                      width: _theme == theme ? 2 : 1,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 28,
                                        height: 28,
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            colors: [theme.primary, theme.secondary],
                                          ),
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          theme.label,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w800,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        const SizedBox(height: 12),
                        Text(
                          'مدة سريان العرض',
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            color: palette.muted,
                          ),
                        ),
                        const SizedBox(height: 8),
                        FilterChip(
                          label: const Text('حتى نفاذ الكمية'),
                          selected: _untilStock,
                          onSelected: (_) => setState(() {
                            _untilStock = true;
                            _start = null;
                            _end = null;
                          }),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: () => _pickDate(start: true),
                          icon: const Icon(Icons.event_rounded, size: 18),
                          label: Text(
                            _start == null
                                ? 'من تاريخ…'
                                : 'من ${DateFormat('dd/MM/yyyy').format(_start!)}',
                          ),
                        ),
                        const SizedBox(height: 6),
                        OutlinedButton.icon(
                          onPressed: () => _pickDate(start: false),
                          icon: const Icon(Icons.event_available_rounded, size: 18),
                          label: Text(
                            _end == null
                                ? 'إلى تاريخ…'
                                : 'إلى ${DateFormat('dd/MM/yyyy').format(_end!)}',
                          ),
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: _busy || pageCount == 0 ? null : _copyCurrent,
                          icon: const Icon(Icons.copy_rounded),
                          label: const Text('نسخ الصورة'),
                        ),
                        const SizedBox(height: 8),
                        FilledButton.tonalIcon(
                          onPressed: _busy || pageCount == 0
                              ? null
                              : () async {
                                  await _downloadAllPng();
                                  await _persistDefaultPeriod();
                                },
                          icon: const Icon(Icons.download_rounded),
                          label: const Text('تحميل الصور (PNG)'),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: _busy || pageCount == 0
                              ? null
                              : () async {
                                  await _downloadPdf();
                                  await _persistDefaultPeriod();
                                },
                          icon: const Icon(Icons.picture_as_pdf_rounded),
                          label: const Text('تحميل PDF'),
                        ),
                      ],
                    ),
                  ),
                  VerticalDivider(width: 1, color: palette.border),
                  Expanded(
                    child: pageCount == 0
                        ? Center(
                            child: Text(
                              'لا توجد أصناف لإنشاء المجلة',
                              style: TextStyle(color: palette.muted),
                            ),
                          )
                        : Column(
                            children: [
                              Expanded(
                                child: Center(
                                  child: AspectRatio(
                                    aspectRatio: 9 / 16,
                                    child: FittedBox(
                                      fit: BoxFit.contain,
                                      child: SizedBox(
                                        width: _pageW,
                                        height: _pageH,
                                        child: IndexedStack(
                                          index: _pageIndex.clamp(0, pageCount - 1),
                                          children: [
                                            for (var i = 0; i < pageCount; i++)
                                              RepaintBoundary(
                                                key: _keys[i],
                                                child: _FlyerPage(
                                                  theme: _theme,
                                                  products: pages[i],
                                                  validity: _validityBanner,
                                                  pageLabel:
                                                      'صفحة ${i + 1} من $pageCount',
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              if (pageCount > 1)
                                Padding(
                                  padding: const EdgeInsets.all(10),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      IconButton(
                                        onPressed: _pageIndex <= 0
                                            ? null
                                            : () => setState(() => _pageIndex--),
                                        icon: const Icon(Icons.chevron_right),
                                      ),
                                      Text(
                                        '${_pageIndex + 1} / $pageCount',
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w900,
                                        ),
                                      ),
                                      IconButton(
                                        onPressed: _pageIndex >= pageCount - 1
                                            ? null
                                            : () => setState(() => _pageIndex++),
                                        icon: const Icon(Icons.chevron_left),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FlyerPage extends StatelessWidget {
  const _FlyerPage({
    required this.theme,
    required this.products,
    required this.validity,
    required this.pageLabel,
  });

  final PromoMagazineTheme theme;
  final List<Product> products;
  final String validity;
  final String pageLabel;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Container(
        width: 1080,
        height: 1920,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              theme.primary,
              theme.secondary,
              theme.primary.withValues(alpha: 0.92),
            ],
          ),
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(48, 48, 48, 24),
              child: Column(
                children: [
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: const AppLogo(size: 88, fallbackColor: Colors.white),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    theme.headline,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 42,
                      fontWeight: FontWeight.w900,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    _branchAddress,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.9),
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
                    decoration: BoxDecoration(
                      color: theme.accent,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      validity,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 36),
                child: GridView.builder(
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: products.length,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: 18,
                    crossAxisSpacing: 18,
                    childAspectRatio: 0.72,
                  ),
                  itemBuilder: (context, i) => _FlyerProductCard(
                    product: products[i],
                    accent: theme.accent,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(36, 8, 36, 36),
              child: Text(
                pageLabel,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.75),
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FlyerProductCard extends StatelessWidget {
  const _FlyerProductCard({required this.product, required this.accent});

  final Product product;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final oldPrice = product.oldPrice;
    final pct = product.discountPercentage;
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            blurRadius: 12,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: ProductImage(
                    imageUrl: product.hasValidImageUrl ? product.imageUrl : null,
                    fit: BoxFit.contain,
                  ),
                ),
                if (pct > 0)
                  PositionedDirectional(
                    top: 10,
                    start: 10,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: accent,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        'وفر $pct%',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w900,
                          fontSize: 18,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
            child: Column(
              children: [
                Text(
                  product.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 22,
                    height: 1.25,
                    color: Color(0xFF0F172A),
                  ),
                ),
                const SizedBox(height: 8),
                if (oldPrice != null)
                  Text(
                    AppCurrency.of(oldPrice),
                    style: const TextStyle(
                      fontSize: 18,
                      color: Color(0xFF64748B),
                      decoration: TextDecoration.lineThrough,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  decoration: BoxDecoration(
                    color: accent,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    AppCurrency.of(product.effectivePrice),
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w900,
                      fontSize: 26,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
