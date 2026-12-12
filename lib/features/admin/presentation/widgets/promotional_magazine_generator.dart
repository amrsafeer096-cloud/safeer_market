import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:pasteboard/pasteboard.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../../core/web/web_file_download.dart';
import '../../../../core/web/web_image_clipboard.dart';
import '../../../../core/widgets/app_logo.dart';
import '../../../home/domain/entities/product.dart';
import '../../../home/presentation/widgets/product_image.dart';
import '../../data/promo_magazine_branding_store.dart';

/// Safeer Market branch line printed on every flyer page.
const _branchAddress =
    '77 شارع المهدي بن بركة متفرع من امتداد عباس العقاد - الحي السابع - مدينة نصر';

const _offerPriceRed = Color(0xFFD32F2F);
const _oldPriceAmber = Color(0xFFF59E0B);
const _cardBorder = Color(0xFFE5E7EB);

/// Seasonal / occasion flyer themes for WhatsApp-ready 9:16 pages.
enum PromoMagazineTheme {
  ramadan(
    'رمضان كريم',
    'عروض رمضان كريم',
    Color(0xFF0B3D6E),
    Color(0xFF0F5C4C),
    Color(0xFFD4A017),
  ),
  eidFitr(
    'عيد الفطر المبارك',
    'عروض عيد الفطر',
    Color(0xFF1E3A8A),
    Color(0xFFD32F2F),
    Color(0xFFD4A017),
  ),
  eidAdha(
    'عيد الأضحى المبارك',
    'عروض عيد الأضحى',
    Color(0xFF7F1D1D),
    Color(0xFF0B3D6E),
    Color(0xFFD4A017),
  ),
  summer(
    'الصيف والانتعاش',
    'عروض الصيف',
    Color(0xFF0284C7),
    Color(0xFFE11D48),
    Color(0xFF0B3D6E),
  ),
  winter(
    'الشتاء والدفا',
    'عروض الشتاء',
    Color(0xFF0B3D6E),
    Color(0xFF1E3A5F),
    Color(0xFFDC2626),
  ),
  spring(
    'الربيع',
    'عروض الربيع',
    Color(0xFF0F766E),
    Color(0xFF059669),
    Color(0xFFD32F2F),
  ),
  autumn(
    'الخريف / العودة للمدارس',
    'عروض الخريف',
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

class _FlyerPageModel {
  const _FlyerPageModel._({
    required this.isCover,
    required this.products,
    required this.halfHero,
  });

  const _FlyerPageModel.cover()
      : this._(isCover: true, products: const [], halfHero: false);

  const _FlyerPageModel.products(
    List<Product> products, {
    bool halfHero = false,
  }) : this._(isCover: false, products: products, halfHero: halfHero);

  final bool isCover;
  final List<Product> products;
  final bool halfHero;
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

  var _theme = PromoMagazineTheme.classic;
  var _itemsPerPage = 9; // 3×3 default; 12 = 3×4
  var _page1Layout = PromoMagazinePage1Layout.standard;
  var _showDatesOnCover = true;
  late DateTime? _start;
  late DateTime? _end;
  var _untilStock = false;
  var _pageIndex = 0;
  var _busy = false;
  final _keys = <GlobalKey>[];
  PromoMagazineBranding _branding = const PromoMagazineBranding();

  List<_FlyerPageModel> get _pages {
    final items = widget.products;
    if (items.isEmpty) {
      if (_page1Layout == PromoMagazinePage1Layout.fullCover) {
        return const [_FlyerPageModel.cover()];
      }
      return const [];
    }

    final pages = <_FlyerPageModel>[];
    var offset = 0;

    switch (_page1Layout) {
      case PromoMagazinePage1Layout.fullCover:
        pages.add(const _FlyerPageModel.cover());
      case PromoMagazinePage1Layout.halfCover:
        final take = items.length < 6 ? items.length : 6;
        pages.add(_FlyerPageModel.products(
          items.sublist(0, take),
          halfHero: true,
        ));
        offset = take;
      case PromoMagazinePage1Layout.standard:
        break;
    }

    final per = _itemsPerPage;
    while (offset < items.length) {
      final end = (offset + per).clamp(0, items.length);
      pages.add(_FlyerPageModel.products(items.sublist(offset, end)));
      offset = end;
    }
    return pages;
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
    unawaited(_loadBranding());
    if (widget.initialStart == null && widget.initialEnd == null) {
      unawaited(_loadDefaultPeriod());
    }
  }

  Future<void> _loadBranding() async {
    final branding = await PromoMagazineBrandingStore.loadAll();
    if (!mounted) return;
    setState(() => _branding = branding);
  }

  Future<void> _pickAndSaveSlot(String key) async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp'],
    );
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) return;
    await PromoMagazineBrandingStore.saveBytes(key, bytes);
    await _loadBranding();
  }

  Future<void> _clearSlot(String key) async {
    await PromoMagazineBrandingStore.clear(key);
    await _loadBranding();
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
    final image = await boundary.toImage(pixelRatio: 2.5);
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
                          'كثافة الصفحة',
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            color: palette.muted,
                          ),
                        ),
                        const SizedBox(height: 8),
                        FilterChip(
                          label: const Text('9 أصناف في الصفحة (3×3)'),
                          selected: _itemsPerPage == 9,
                          onSelected: (_) => setState(() {
                            _itemsPerPage = 9;
                            _pageIndex = 0;
                            _ensureKeys();
                          }),
                        ),
                        const SizedBox(height: 6),
                        FilterChip(
                          label: const Text('12 صنف في الصفحة (3×4)'),
                          selected: _itemsPerPage == 12,
                          onSelected: (_) => setState(() {
                            _itemsPerPage = 12;
                            _pageIndex = 0;
                            _ensureKeys();
                          }),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'تخطيط الصفحة الأولى',
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            color: palette.muted,
                          ),
                        ),
                        const SizedBox(height: 8),
                        for (final mode in PromoMagazinePage1Layout.values)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: FilterChip(
                              label: Text(switch (mode) {
                                PromoMagazinePage1Layout.standard =>
                                  'قياسي (هيدر علوي + منتجات)',
                                PromoMagazinePage1Layout.halfCover =>
                                  'نصف صفحة غلاف/هيدر + 6 منتجات',
                                PromoMagazinePage1Layout.fullCover =>
                                  'صفحة غلاف كاملة (منتجات من صفحة 2)',
                              }),
                              selected: _page1Layout == mode,
                              onSelected: (_) => setState(() {
                                _page1Layout = mode;
                                _pageIndex = 0;
                                _ensureKeys();
                              }),
                            ),
                          ),
                        if (_page1Layout == PromoMagazinePage1Layout.fullCover ||
                            _page1Layout == PromoMagazinePage1Layout.halfCover)
                          FilterChip(
                            label: const Text('إظهار تاريخ سريان العرض على الغلاف'),
                            selected: _showDatesOnCover,
                            onSelected: (_) => setState(
                                () => _showDatesOnCover = !_showDatesOnCover),
                          ),
                        const SizedBox(height: 12),
                        Text(
                          'صور مخصصة',
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            color: palette.muted,
                          ),
                        ),
                        const SizedBox(height: 8),
                        _BrandingUploadRow(
                          label: 'رفع صورة هيدر علوي مخصص',
                          hasImage: _branding.headerBytes != null,
                          onUpload: () => unawaited(
                              _pickAndSaveSlot(PromoMagazineBrandingStore.headerKey)),
                          onClear: () => unawaited(
                              _clearSlot(PromoMagazineBrandingStore.headerKey)),
                        ),
                        const SizedBox(height: 6),
                        _BrandingUploadRow(
                          label: 'رفع صورة فوتر سفلي مخصصة',
                          hasImage: _branding.footerBytes != null,
                          onUpload: () => unawaited(
                              _pickAndSaveSlot(PromoMagazineBrandingStore.footerKey)),
                          onClear: () => unawaited(
                              _clearSlot(PromoMagazineBrandingStore.footerKey)),
                        ),
                        const SizedBox(height: 6),
                        _BrandingUploadRow(
                          label: 'رفع غلاف كامل للمجلة',
                          hasImage: _branding.coverBytes != null,
                          onUpload: () => unawaited(
                              _pickAndSaveSlot(PromoMagazineBrandingStore.coverKey)),
                          onClear: () => unawaited(
                              _clearSlot(PromoMagazineBrandingStore.coverKey)),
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
                          label: const Text('تحميل الصورة'),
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
                                                  model: pages[i],
                                                  itemsPerPage: _itemsPerPage,
                                                  branding: _branding,
                                                  showDatesOnCover:
                                                      _showDatesOnCover,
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

class _BrandingUploadRow extends StatelessWidget {
  const _BrandingUploadRow({
    required this.label,
    required this.hasImage,
    required this.onUpload,
    required this.onClear,
  });

  final String label;
  final bool hasImage;
  final VoidCallback onUpload;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton.icon(
          onPressed: onUpload,
          icon: const Icon(Icons.upload_rounded, size: 18),
          label: Text(label, overflow: TextOverflow.ellipsis),
        ),
        if (hasImage)
          TextButton(
            onPressed: onClear,
            child: const Text('إزالة / استعادة الافتراضي'),
          ),
      ],
    );
  }
}

class _FlyerPage extends StatelessWidget {
  const _FlyerPage({
    required this.theme,
    required this.model,
    required this.itemsPerPage,
    required this.branding,
    required this.showDatesOnCover,
    required this.validity,
    required this.pageLabel,
  });

  final PromoMagazineTheme theme;
  final _FlyerPageModel model;
  final int itemsPerPage;
  final PromoMagazineBranding branding;
  final bool showDatesOnCover;
  final String validity;
  final String pageLabel;

  static const _headerH = 307.0; // ~16% of 1920
  static const _halfHeroH = 922.0; // ~48% of 1920
  static const _footerH = 154.0; // ~8% of 1920

  @override
  Widget build(BuildContext context) {
    if (model.isCover) {
      return _buildFullCover();
    }
    final products = model.products;
    final cols = 3;
    final rows = model.halfHero ? 2 : (itemsPerPage ~/ cols);
    final headerH = model.halfHero ? _halfHeroH : _headerH;
    final compact = model.halfHero || itemsPerPage == 12;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: SizedBox(
        width: 1080,
        height: 1920,
        child: Column(
          children: [
            SizedBox(
              height: headerH,
              width: double.infinity,
              child: _buildHeader(large: model.halfHero),
            ),
            Expanded(
              child: ColoredBox(
                color: Colors.white,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(28, 20, 28, 12),
                  child: Column(
                    children: [
                      for (var row = 0; row < rows; row++) ...[
                        if (row > 0) const SizedBox(height: 12),
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var col = 0; col < cols; col++) ...[
                                if (col > 0) const SizedBox(width: 12),
                                Expanded(
                                  child: Builder(
                                    builder: (_) {
                                      final i = row * cols + col;
                                      if (i >= products.length) {
                                        return const SizedBox.shrink();
                                      }
                                      return _FlyerProductCard(
                                        product: products[i],
                                        compact: compact,
                                      );
                                    },
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            SizedBox(
              height: _footerH,
              width: double.infinity,
              child: _buildFooter(),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFullCover() {
    final cover = branding.coverBytes ?? branding.headerBytes;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: SizedBox(
        width: 1080,
        height: 1920,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (cover != null)
              Image.memory(cover, fit: BoxFit.cover)
            else
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topRight,
                    end: Alignment.bottomLeft,
                    colors: [theme.primary, theme.secondary, theme.primary],
                  ),
                ),
              ),
            if (cover == null)
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(24),
                      ),
                      child: const AppLogo(size: 120),
                    ),
                    const SizedBox(height: 28),
                    const Text(
                      'أقوى العروض بأفضل سعر',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 52,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      theme.headline,
                      style: TextStyle(
                        color: theme.accent,
                        fontSize: 34,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
              ),
            if (showDatesOnCover)
              Positioned(
                left: 40,
                right: 40,
                bottom: 56,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text(
                    validity,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 26,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ),
            Positioned(
              top: 28,
              left: 36,
              child: Text(
                pageLabel,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.85),
                  fontWeight: FontWeight.w800,
                  fontSize: 18,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader({required bool large}) {
    final custom = large
        ? (branding.coverBytes ?? branding.headerBytes)
        : branding.headerBytes;
    if (custom != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Image.memory(custom, fit: BoxFit.cover),
          if (large && showDatesOnCover)
            Positioned(
              left: 36,
              right: 36,
              bottom: 24,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  validity,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ),
        ],
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [theme.primary, theme.secondary],
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            left: -40,
            top: -30,
            child: _ThemeAccentOrb(color: theme.accent, size: 160),
          ),
          Positioned(
            right: -20,
            bottom: -40,
            child: _ThemeAccentOrb(
              color: Colors.white.withValues(alpha: 0.12),
              size: 180,
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(40, large ? 48 : 28, 40, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: AppLogo(size: large ? 96 : 72),
                    ),
                    const SizedBox(width: 24),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'أقوى العروض بأفضل سعر',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: large ? 48 : 40,
                              fontWeight: FontWeight.w900,
                              height: 1.15,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: theme.accent,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              theme.headline,
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: large ? 28 : 24,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (large) ...[
                  const SizedBox(height: 28),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.28),
                      borderRadius: BorderRadius.circular(14),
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
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter() {
    final custom = branding.footerBytes;
    if (custom != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          Image.memory(custom, fit: BoxFit.cover),
          Positioned(
            left: 24,
            right: 24,
            bottom: 12,
            child: Text(
              pageLabel,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w900,
                fontSize: 18,
                shadows: [Shadow(blurRadius: 6, color: Colors.black54)],
              ),
            ),
          ),
        ],
      );
    }

    return ColoredBox(
      color: _offerPriceRed,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 16),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Text(
              _branchAddress,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white,
                fontSize: 20,
                fontWeight: FontWeight.w800,
                height: 1.25,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    validity,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Text(
                  pageLabel,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.9),
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ThemeAccentOrb extends StatelessWidget {
  const _ThemeAccentOrb({required this.color, required this.size});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: color.withValues(alpha: color.a < 1 ? color.a : 0.22),
        ),
      ),
    );
  }
}

class _FlyerProductCard extends StatelessWidget {
  const _FlyerProductCard({
    required this.product,
    required this.compact,
  });

  final Product product;
  final bool compact;

  String? get _packBadge {
    if (product.isWeightBased) return '1 KG';
    if (product.effectivePieces > 1) return '${product.effectivePieces}';
    final unit = product.unit.trim();
    if (unit.isEmpty || unit == Product.defaultUnit) return null;
    final grams = RegExp(r'(\d+)\s*(g|gm|جم|جرام)', caseSensitive: false)
        .firstMatch(product.name);
    if (grams != null) return '${grams.group(1)} GM';
    final kilos = RegExp(r'(\d+(?:[.,]\d+)?)\s*(kg|كجم|كيلو)', caseSensitive: false)
        .firstMatch(product.name);
    if (kilos != null) return '${kilos.group(1)} KG';
    if (unit.contains('علبة') || unit.contains('كرتون')) return unit;
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final listPrice = product.discountPrice != null &&
            product.discountPrice! > 0 &&
            product.discountPrice! < product.price
        ? product.price
        : product.oldPrice;
    final offerPrice = product.discountPrice != null &&
            product.discountPrice! > 0 &&
            product.discountPrice! < product.price
        ? product.discountPrice!
        : product.effectivePrice;
    final nameSize = compact ? 13.0 : 15.0;
    final priceSize = compact ? 22.0 : 26.0;
    final badge = _packBadge;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _cardBorder, width: 1.5),
      ),
      clipBehavior: Clip.hardEdge,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 58,
            child: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: Colors.white),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    10,
                    badge == null ? 10 : 28,
                    10,
                    6,
                  ),
                  child: ProductImage(
                    imageUrl:
                        product.hasValidImageUrl ? product.imageUrl : null,
                    fit: BoxFit.contain,
                    placeholderBackground: false,
                  ),
                ),
                if (badge != null)
                  PositionedDirectional(
                    top: 8,
                    start: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.primary,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        badge,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w900,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            flex: 42,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
              child: Column(
                children: [
                  Expanded(
                    child: Center(
                      child: Text(
                        product.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: nameSize,
                          height: 1.2,
                          color: const Color(0xFF111827),
                        ),
                      ),
                    ),
                  ),
                  if (listPrice != null) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: _oldPriceAmber.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        'بدلاً من ${listPrice.toStringAsFixed(2)}',
                        style: TextStyle(
                          fontSize: compact ? 11 : 12,
                          color: const Color(0xFF92400E),
                          decoration: TextDecoration.lineThrough,
                          decorationColor: const Color(0xFF92400E),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                  ],
                  Container(
                    width: double.infinity,
                    padding: EdgeInsets.symmetric(
                      vertical: compact ? 6 : 8,
                    ),
                    decoration: BoxDecoration(
                      color: _offerPriceRed,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${offerPrice.toStringAsFixed(2)} ج.م',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w900,
                        fontSize: priceSize,
                        height: 1,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
