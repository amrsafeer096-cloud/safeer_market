import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:image/image.dart' as img;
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
import '../../../catalog/domain/main_categories.dart';
import '../../../home/domain/entities/product.dart';
import '../../../home/presentation/widgets/product_image.dart';
import '../../data/promo_magazine_branding_store.dart';

/// Safeer Market branch line printed on every flyer page.
const _branchAddress =
    '77 شارع المهدي بن بركة متفرع من امتداد عباس العقاد - الحي السابع - مدينة نصر';

const _offerPriceRed = Color(0xFFD32F2F);
const _oldPriceAmber = Color(0xFFF59E0B);
const _cardBorder = Color(0xFFE5E7EB);
const _titleNavy = Color(0xFF0F172A);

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

class PageCustomOverride {
  const PageCustomOverride({
    this.headerBytes,
    this.headerAspect,
    this.footerBytes,
    this.footerAspect,
    this.sectionTitle,
    this.categoryId,
  });

  final Uint8List? headerBytes;
  final double? headerAspect;
  final Uint8List? footerBytes;
  final double? footerAspect;
  final String? sectionTitle;

  /// Optional MainCategory.id assigned to this page.
  final String? categoryId;

  PageCustomOverride copyWith({
    Uint8List? headerBytes,
    double? headerAspect,
    Uint8List? footerBytes,
    double? footerAspect,
    String? sectionTitle,
    String? categoryId,
    bool clearHeader = false,
    bool clearFooter = false,
    bool clearTitle = false,
    bool clearCategory = false,
  }) {
    return PageCustomOverride(
      headerBytes: clearHeader ? null : (headerBytes ?? this.headerBytes),
      headerAspect: clearHeader ? null : (headerAspect ?? this.headerAspect),
      footerBytes: clearFooter ? null : (footerBytes ?? this.footerBytes),
      footerAspect: clearFooter ? null : (footerAspect ?? this.footerAspect),
      sectionTitle: clearTitle ? null : (sectionTitle ?? this.sectionTitle),
      categoryId: clearCategory ? null : (categoryId ?? this.categoryId),
    );
  }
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
    required this.categoryLabel,
  });

  const _FlyerPageModel.cover()
      : this._(
          isCover: true,
          products: const [],
          halfHero: false,
          categoryLabel: null,
        );

  const _FlyerPageModel.products(
    List<Product> products, {
    bool halfHero = false,
    String? categoryLabel,
  }) : this._(
          isCover: false,
          products: products,
          halfHero: halfHero,
          categoryLabel: categoryLabel,
        );

  final bool isCover;
  final List<Product> products;
  final bool halfHero;
  final String? categoryLabel;
}

Uint8List _encodeJpegIsolate(Uint8List pngBytes) {
  final decoded = img.decodeImage(pngBytes);
  if (decoded == null) return pngBytes;
  return Uint8List.fromList(img.encodeJpg(decoded, quality: 88));
}

Future<(Uint8List bytes, double aspect)> _readImageAspect(
  Uint8List bytes,
) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final image = frame.image;
  final aspect = image.width / image.height;
  image.dispose();
  return (bytes, aspect);
}

double _clampHeaderAspect(double aspect) => aspect.clamp(1.8, 6.0);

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
  /// Logical 9:16 canvas → 1080×1920 at pixelRatio 1.5.
  static const _pageW = 720.0;
  static const _pageH = 1280.0;
  static const _capturePixelRatio = 1.5;

  var _theme = PromoMagazineTheme.classic;
  var _itemsPerPage = 9;
  var _page1Layout = PromoMagazinePage1Layout.standard;
  var _showDatesOnCover = true;
  var _preferDesignedCover = false;
  var _separateCategoriesByPage = true;
  final _coverTitleCtrl =
      TextEditingController(text: 'أقوى عروض سفير ماركت');
  late DateTime? _start;
  late DateTime? _end;
  var _untilStock = false;
  var _pageIndex = 0;
  var _busy = false;
  String? _progressLabel;
  final _keys = <GlobalKey>[];
  PromoMagazineBranding _branding = const PromoMagazineBranding();
  double? _globalHeaderAspect;
  double? _globalFooterAspect;
  final _pageOverrides = <int, PageCustomOverride>{};

  static String _categorySortKey(Product p) {
    final main = MainCategories.byProductCategory(p.category);
    if (main != null) return main.name;
    final raw = p.category?.trim();
    if (raw != null && raw.isNotEmpty) return raw;
    return 'أخرى';
  }

  static String _categoryPill(String key) => 'قسم: $key';

  List<Product> get _sortedProducts {
    final list = [...widget.products];
    list.sort((a, b) {
      final byCat = _categorySortKey(a).compareTo(_categorySortKey(b));
      if (byCat != 0) return byCat;
      return a.name.compareTo(b.name);
    });
    return list;
  }

  int get _uniqueCategoryCount =>
      {for (final p in widget.products) _categorySortKey(p)}.length;

  List<_FlyerPageModel> _paginateGrouped(List<Product> items) {
    if (items.isEmpty) return const [];
    final per = _itemsPerPage;
    final pages = <_FlyerPageModel>[];

    if (_separateCategoriesByPage) {
      final orderedKeys = <String>[];
      final groups = <String, List<Product>>{};
      for (final p in items) {
        final key = _categorySortKey(p);
        if (!orderedKeys.contains(key)) orderedKeys.add(key);
        (groups[key] ??= []).add(p);
      }
      for (final key in orderedKeys) {
        final group = groups[key]!;
        for (var i = 0; i < group.length; i += per) {
          final end = (i + per).clamp(0, group.length);
          pages.add(_FlyerPageModel.products(
            group.sublist(i, end),
            categoryLabel: _categoryPill(key),
          ));
        }
      }
      return pages;
    }

    for (var i = 0; i < items.length; i += per) {
      final end = (i + per).clamp(0, items.length);
      final chunk = items.sublist(i, end);
      final keys = {for (final p in chunk) _categorySortKey(p)};
      pages.add(_FlyerPageModel.products(
        chunk,
        categoryLabel: keys.length == 1 ? _categoryPill(keys.first) : null,
      ));
    }
    return pages;
  }

  List<_FlyerPageModel> get _pages {
    final items = _sortedProducts;
    if (items.isEmpty) {
      if (_page1Layout == PromoMagazinePage1Layout.fullCover) {
        return const [_FlyerPageModel.cover()];
      }
      return const [];
    }

    final pages = <_FlyerPageModel>[];
    var remaining = items;

    switch (_page1Layout) {
      case PromoMagazinePage1Layout.fullCover:
        pages.add(const _FlyerPageModel.cover());
      case PromoMagazinePage1Layout.halfCover:
        final take = items.length < 6 ? items.length : 6;
        final first = items.sublist(0, take);
        final keys = {for (final p in first) _categorySortKey(p)};
        pages.add(_FlyerPageModel.products(
          first,
          halfHero: true,
          categoryLabel: keys.length == 1 ? _categoryPill(keys.first) : null,
        ));
        remaining = items.sublist(take);
      case PromoMagazinePage1Layout.standard:
        break;
    }

    pages.addAll(_paginateGrouped(remaining));
    return pages;
  }

  List<Product> _productsForPage(int index, _FlyerPageModel model) {
    final override = _pageOverrides[index];
    final categoryId = override?.categoryId;
    if (categoryId == null || model.isCover) return model.products;
    final cat = MainCategories.byId(categoryId);
    if (cat == null) return model.products;
    final filtered = [
      for (final p in _sortedProducts)
        if (MainCategories.byProductCategory(p.category)?.id == categoryId) p,
    ];
    if (filtered.isEmpty) return model.products;
    final end = filtered.length < _itemsPerPage
        ? filtered.length
        : _itemsPerPage;
    return filtered.sublist(0, end);
  }

  String? _labelForPage(int index, _FlyerPageModel model) {
    final override = _pageOverrides[index];
    final custom = override?.sectionTitle?.trim();
    if (custom != null && custom.isNotEmpty) return custom;
    if (override?.categoryId != null) {
      final cat = MainCategories.byId(override!.categoryId!);
      if (cat != null) return _categoryPill(cat.name);
    }
    return model.categoryLabel;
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
    _separateCategoriesByPage = _uniqueCategoryCount > 1;
    _ensureKeys();
    unawaited(_loadBranding());
    if (widget.initialStart == null && widget.initialEnd == null) {
      unawaited(_loadDefaultPeriod());
    }
  }

  @override
  void dispose() {
    _coverTitleCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadBranding() async {
    final branding = await PromoMagazineBrandingStore.loadAll();
    double? headerAspect;
    double? footerAspect;
    if (branding.headerBytes != null) {
      headerAspect =
          _clampHeaderAspect((await _readImageAspect(branding.headerBytes!)).$2);
    }
    if (branding.footerBytes != null) {
      footerAspect =
          _clampHeaderAspect((await _readImageAspect(branding.footerBytes!)).$2);
    }
    if (!mounted) return;
    setState(() {
      _branding = branding;
      _globalHeaderAspect = headerAspect;
      _globalFooterAspect = footerAspect;
      if (branding.coverBytes != null) {
        _page1Layout = PromoMagazinePage1Layout.fullCover;
        _preferDesignedCover = false;
        _pageIndex = 0;
      }
    });
    _ensureKeys();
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
    if (key == PromoMagazineBrandingStore.coverKey && mounted) {
      setState(() {
        _page1Layout = PromoMagazinePage1Layout.fullCover;
        _preferDesignedCover = false;
        _pageIndex = 0;
      });
      _ensureKeys();
    }
    await _loadBranding();
  }

  Future<void> _clearSlot(String key) async {
    await PromoMagazineBrandingStore.clear(key);
    await _loadBranding();
  }

  Future<void> _pickPageHeader() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp'],
    );
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) return;
    final aspect = _clampHeaderAspect((await _readImageAspect(bytes)).$2);
    final page = _pageIndex;
    setState(() {
      final current = _pageOverrides[page] ?? const PageCustomOverride();
      _pageOverrides[page] = current.copyWith(
        headerBytes: bytes,
        headerAspect: aspect,
      );
    });
  }

  Future<void> _pickPageFooter() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp'],
    );
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) return;
    final aspect = _clampHeaderAspect((await _readImageAspect(bytes)).$2);
    final page = _pageIndex;
    setState(() {
      final current = _pageOverrides[page] ?? const PageCustomOverride();
      _pageOverrides[page] = current.copyWith(
        footerBytes: bytes,
        footerAspect: aspect,
      );
    });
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
    final image = await boundary.toImage(pixelRatio: _capturePixelRatio);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return bytes?.buffer.asUint8List();
  }

  Future<void> _setProgress(String? label) async {
    if (!mounted) return;
    setState(() => _progressLabel = label);
    await Future<void>.delayed(const Duration(milliseconds: 16));
  }

  Future<void> _copyCurrent() async {
    if (_keys.isEmpty) return;
    setState(() => _busy = true);
    try {
      await _setProgress('جاري نسخ الصفحة…');
      final bytes =
          await _capture(_keys[_pageIndex.clamp(0, _keys.length - 1)]);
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
      if (mounted) {
        setState(() {
          _busy = false;
          _progressLabel = null;
        });
      }
    }
  }

  Future<List<Uint8List>> _captureAllPages({required bool forPdf}) async {
    final out = <Uint8List>[];
    final total = _keys.length;
    for (var i = 0; i < total; i++) {
      await _setProgress('جاري تجهيز صفحة ${i + 1} من $total...');
      setState(() => _pageIndex = i);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final png = await _capture(_keys[i]);
      if (png == null) continue;
      if (forPdf) {
        final jpeg = await compute(_encodeJpegIsolate, png);
        out.add(jpeg);
      } else {
        out.add(png);
      }
      await Future<void>.delayed(const Duration(milliseconds: 80));
    }
    return out;
  }

  Future<void> _downloadAllPng() async {
    if (_keys.isEmpty) return;
    setState(() => _busy = true);
    try {
      final pages = await _captureAllPages(forPdf: false);
      for (var i = 0; i < pages.length; i++) {
        await _setProgress('جاري تحميل صفحة ${i + 1} من ${pages.length}...');
        await downloadBytesToDevice(
          pages[i],
          filename: 'safeer-offers-p${i + 1}.png',
          mimeType: 'image/png',
        );
        await Future<void>.delayed(const Duration(milliseconds: 40));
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
      if (mounted) {
        setState(() {
          _busy = false;
          _progressLabel = null;
        });
      }
    }
  }

  Future<void> _downloadPdf() async {
    if (_keys.isEmpty) return;
    setState(() => _busy = true);
    try {
      final pages = await _captureAllPages(forPdf: true);
      await _setProgress('جاري تجميع ملف PDF...');
      await Future<void>.delayed(const Duration(milliseconds: 80));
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
        await Future<void>.delayed(const Duration(milliseconds: 16));
      }
      await _setProgress('جاري حفظ PDF...');
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final pdfBytes = await doc.save();
      await Future<void>.delayed(const Duration(milliseconds: 80));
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
      if (mounted) {
        setState(() {
          _busy = false;
          _progressLabel = null;
        });
      }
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
    } catch (_) {}
  }

  Future<void> _openPageCustomizeDialog(int page) async {
    var draft = _pageOverrides[page] ?? const PageCustomOverride();
    final titleCtrl = TextEditingController(text: draft.sectionTitle ?? '');
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            return AlertDialog(
              title: Text('تخصيص صفحة ${page + 1}'),
              content: SizedBox(
                width: 420,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      DropdownButtonFormField<String?>(
                        value: draft.categoryId,
                        decoration: const InputDecoration(
                          labelText: 'تحديد قسم معين لهذه الصفحة',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: [
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text('تلقائي (حسب التجميع)'),
                          ),
                          for (final cat in MainCategories.all)
                            DropdownMenuItem<String?>(
                              value: cat.id,
                              child: Text(cat.name),
                            ),
                        ],
                        onChanged: (v) => setLocal(() {
                          draft = draft.copyWith(
                            categoryId: v,
                            clearCategory: v == null,
                            sectionTitle: v == null
                                ? draft.sectionTitle
                                : (titleCtrl.text.trim().isEmpty
                                    ? _categoryPill(
                                        MainCategories.byId(v)?.name ?? '')
                                    : draft.sectionTitle),
                          );
                          if (v != null && titleCtrl.text.trim().isEmpty) {
                            titleCtrl.text = _categoryPill(
                                MainCategories.byId(v)?.name ?? '');
                          }
                        }),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: titleCtrl,
                        decoration: const InputDecoration(
                          labelText: 'عنوان القسم للصفحة',
                          hintText: 'مثال: عروض الأجبان والألبان',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: () async {
                          Navigator.pop(ctx, false);
                          await _pickPageHeader();
                          if (mounted) unawaited(_openPageCustomizeDialog(page));
                        },
                        icon: const Icon(Icons.upload_rounded, size: 18),
                        label: Text(
                          draft.headerBytes != null
                              ? 'تغيير هيدر مخصص لهذه الصفحة'
                              : 'رفع هيدر مخصص لهذه الصفحة',
                        ),
                      ),
                      if (draft.headerBytes != null)
                        TextButton(
                          onPressed: () => setLocal(() {
                            draft = draft.copyWith(clearHeader: true);
                          }),
                          child: const Text('مسح هيدر الصفحة'),
                        ),
                      const SizedBox(height: 6),
                      OutlinedButton.icon(
                        onPressed: () async {
                          Navigator.pop(ctx, false);
                          await _pickPageFooter();
                          if (mounted) unawaited(_openPageCustomizeDialog(page));
                        },
                        icon: const Icon(Icons.upload_rounded, size: 18),
                        label: Text(
                          draft.footerBytes != null
                              ? 'تغيير فوتر مخصص لهذه الصفحة'
                              : 'رفع فوتر مخصص لهذه الصفحة',
                        ),
                      ),
                      if (draft.footerBytes != null)
                        TextButton(
                          onPressed: () => setLocal(() {
                            draft = draft.copyWith(clearFooter: true);
                          }),
                          child: const Text('مسح فوتر الصفحة'),
                        ),
                      const SizedBox(height: 8),
                      FilledButton.tonal(
                        onPressed: () {
                          final title = titleCtrl.text.trim();
                          draft = draft.copyWith(
                            sectionTitle: title.isEmpty ? null : title,
                            clearTitle: title.isEmpty,
                          );
                          setState(() {
                            _pageOverrides[page] = draft;
                            for (var i = 0; i < _pages.length; i++) {
                              if (_pages[i].isCover) continue;
                              _pageOverrides[i] = draft;
                            }
                          });
                          Navigator.pop(ctx, true);
                        },
                        child: const Text('تطبيق على كل الصفحات'),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('إلغاء'),
                ),
                FilledButton(
                  onPressed: () {
                    final title = titleCtrl.text.trim();
                    draft = draft.copyWith(
                      sectionTitle: title.isEmpty ? null : title,
                      clearTitle: title.isEmpty,
                    );
                    Navigator.pop(ctx, true);
                  },
                  child: const Text('حفظ'),
                ),
              ],
            );
          },
        );
      },
    );
    titleCtrl.dispose();
    if (saved != true || !mounted) return;
    setState(() {
      final title = draft.sectionTitle?.trim();
      _pageOverrides[page] = draft.copyWith(
        sectionTitle: (title == null || title.isEmpty) ? null : title,
        clearTitle: title == null || title.isEmpty,
      );
      final o = _pageOverrides[page]!;
      if (o.headerBytes == null &&
          o.footerBytes == null &&
          (o.sectionTitle == null || o.sectionTitle!.isEmpty) &&
          o.categoryId == null) {
        _pageOverrides.remove(page);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final pages = _pages;
    _ensureKeys();
    final pageCount = pages.length;
    final safeIndex = pageCount == 0 ? 0 : _pageIndex.clamp(0, pageCount - 1);

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1100, maxHeight: 860),
        child: Stack(
          children: [
            Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'إنشاء مجلة عروض',
                          style: TextStyle(
                              fontWeight: FontWeight.w900, fontSize: 18),
                        ),
                      ),
                      Text(
                        '${widget.products.length} صنف · $pageCount صفحة',
                        style: TextStyle(
                            color: palette.muted, fontWeight: FontWeight.w700),
                      ),
                      IconButton(
                        onPressed: _busy ? null : () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: Row(
                    children: [
                      SizedBox(
                        width: 300,
                        child: ListView(
                          padding: const EdgeInsets.all(12),
                          children: [
                            Text(
                              'الثيم',
                              style: TextStyle(
                                fontWeight: FontWeight.w900,
                                color: palette.muted,
                              ),
                            ),
                            const SizedBox(height: 8),
                            for (final theme in PromoMagazineTheme.values)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 6),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(10),
                                  onTap: () => setState(() => _theme = theme),
                                  child: Container(
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: _theme == theme
                                            ? palette.accent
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
                                              colors: [
                                                theme.primary,
                                                theme.secondary
                                              ],
                                            ),
                                            borderRadius:
                                                BorderRadius.circular(8),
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
                            FilterChip(
                              label: const Text('فصل كل قسم في صفحات مستقلة'),
                              selected: _separateCategoriesByPage,
                              onSelected: (_) => setState(() {
                                _separateCategoriesByPage =
                                    !_separateCategoriesByPage;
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
                            if (_page1Layout ==
                                    PromoMagazinePage1Layout.fullCover ||
                                _page1Layout ==
                                    PromoMagazinePage1Layout.halfCover) ...[
                              FilterChip(
                                label: const Text(
                                    'إظهار تاريخ سريان العرض على الغلاف'),
                                selected: _showDatesOnCover,
                                onSelected: (_) => setState(() =>
                                    _showDatesOnCover = !_showDatesOnCover),
                              ),
                              const SizedBox(height: 6),
                              FilterChip(
                                label:
                                    const Text('تصميم غلاف جاهز بدون صورة'),
                                selected: _preferDesignedCover ||
                                    (_page1Layout ==
                                            PromoMagazinePage1Layout
                                                .fullCover &&
                                        _branding.coverBytes == null),
                                onSelected: (_) => setState(() {
                                  _preferDesignedCover = !_preferDesignedCover;
                                  _page1Layout =
                                      PromoMagazinePage1Layout.fullCover;
                                  _pageIndex = 0;
                                  _ensureKeys();
                                }),
                              ),
                              const SizedBox(height: 8),
                              TextField(
                                controller: _coverTitleCtrl,
                                decoration: const InputDecoration(
                                  labelText: 'عنوان الغلاف',
                                  border: OutlineInputBorder(),
                                  isDense: true,
                                ),
                                onChanged: (_) => setState(() {}),
                              ),
                            ],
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
                              bytes: _branding.headerBytes,
                              onUpload: () => unawaited(_pickAndSaveSlot(
                                  PromoMagazineBrandingStore.headerKey)),
                              onClear: () => unawaited(_clearSlot(
                                  PromoMagazineBrandingStore.headerKey)),
                            ),
                            const SizedBox(height: 6),
                            _BrandingUploadRow(
                              label: 'رفع صورة فوتر سفلي مخصصة',
                              bytes: _branding.footerBytes,
                              onUpload: () => unawaited(_pickAndSaveSlot(
                                  PromoMagazineBrandingStore.footerKey)),
                              onClear: () => unawaited(_clearSlot(
                                  PromoMagazineBrandingStore.footerKey)),
                            ),
                            const SizedBox(height: 6),
                            _BrandingUploadRow(
                              label: 'رفع غلاف كامل للمجلة',
                              bytes: _branding.coverBytes,
                              onUpload: () => unawaited(_pickAndSaveSlot(
                                  PromoMagazineBrandingStore.coverKey)),
                              onClear: () => unawaited(_clearSlot(
                                  PromoMagazineBrandingStore.coverKey)),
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
                              icon: const Icon(Icons.event_available_rounded,
                                  size: 18),
                              label: Text(
                                _end == null
                                    ? 'إلى تاريخ…'
                                    : 'إلى ${DateFormat('dd/MM/yyyy').format(_end!)}',
                              ),
                            ),
                            const SizedBox(height: 16),
                            FilledButton.icon(
                              onPressed:
                                  _busy || pageCount == 0 ? null : _copyCurrent,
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
                                              index: safeIndex,
                                              children: [
                                                for (var i = 0;
                                                    i < pageCount;
                                                    i++)
                                                  RepaintBoundary(
                                                    key: _keys[i],
                                                    child: _FlyerPage(
                                                      theme: _theme,
                                                      model: pages[i],
                                                      products:
                                                          _productsForPage(
                                                              i, pages[i]),
                                                      itemsPerPage:
                                                          _itemsPerPage,
                                                      branding: _branding,
                                                      pageOverride:
                                                          _pageOverrides[i],
                                                      sectionLabel:
                                                          _labelForPage(
                                                              i, pages[i]),
                                                      globalHeaderAspect:
                                                          _globalHeaderAspect,
                                                      globalFooterAspect:
                                                          _globalFooterAspect,
                                                      showDatesOnCover:
                                                          _showDatesOnCover,
                                                      preferDesignedCover:
                                                          _preferDesignedCover,
                                                      coverTitle:
                                                          _coverTitleCtrl.text
                                                                  .trim()
                                                                  .isEmpty
                                                              ? 'أقوى عروض سفير ماركت'
                                                              : _coverTitleCtrl
                                                                  .text
                                                                  .trim(),
                                                      validity:
                                                          _validityBanner,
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
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                        10, 6, 10, 10),
                                    child: Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        if (pageCount > 1) ...[
                                          IconButton(
                                            onPressed: _pageIndex <= 0
                                                ? null
                                                : () => setState(
                                                    () => _pageIndex--),
                                            icon: const Icon(
                                                Icons.chevron_right),
                                          ),
                                          Text(
                                            '${safeIndex + 1} / $pageCount',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w900,
                                            ),
                                          ),
                                          IconButton(
                                            onPressed: _pageIndex >=
                                                    pageCount - 1
                                                ? null
                                                : () => setState(
                                                    () => _pageIndex++),
                                            icon: const Icon(
                                                Icons.chevron_left),
                                          ),
                                          const SizedBox(width: 8),
                                        ],
                                        FilledButton.tonalIcon(
                                          key: const Key(
                                              'promo-page-customize'),
                                          onPressed: pages[safeIndex].isCover
                                              ? null
                                              : () => unawaited(
                                                    _openPageCustomizeDialog(
                                                      safeIndex,
                                                    ),
                                                  ),
                                          icon: const Icon(
                                              Icons.tune_rounded, size: 18),
                                          label: const Text('تخصيص الصفحة'),
                                          style: FilledButton.styleFrom(
                                            visualDensity:
                                                VisualDensity.compact,
                                            padding:
                                                const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 8,
                                            ),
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
              ],
            ),
            if (_busy)
              Positioned.fill(
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: 0.35),
                  child: Center(
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 28, vertical: 22),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const CircularProgressIndicator(),
                            const SizedBox(height: 14),
                            Text(
                              _progressLabel ?? 'جاري التجهيز…',
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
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
    required this.bytes,
    required this.onUpload,
    required this.onClear,
  });

  final String label;
  final Uint8List? bytes;
  final VoidCallback onUpload;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (bytes != null) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: Image.memory(
                  bytes!,
                  width: 48,
                  height: 48,
                  fit: BoxFit.cover,
                ),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: OutlinedButton.icon(
                onPressed: onUpload,
                icon: const Icon(Icons.upload_rounded, size: 18),
                label: Text(label, overflow: TextOverflow.ellipsis),
              ),
            ),
          ],
        ),
        if (bytes != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: IconButton(
              tooltip: 'إزالة / استعادة الافتراضي',
              onPressed: onClear,
              icon: const Icon(Icons.delete_outline_rounded, size: 20),
            ),
          ),
      ],
    );
  }
}

class _FlyerPage extends StatelessWidget {
  const _FlyerPage({
    required this.theme,
    required this.model,
    required this.products,
    required this.itemsPerPage,
    required this.branding,
    required this.pageOverride,
    required this.sectionLabel,
    required this.globalHeaderAspect,
    required this.globalFooterAspect,
    required this.showDatesOnCover,
    required this.preferDesignedCover,
    required this.coverTitle,
    required this.validity,
    required this.pageLabel,
  });

  final PromoMagazineTheme theme;
  final _FlyerPageModel model;
  final List<Product> products;
  final int itemsPerPage;
  final PromoMagazineBranding branding;
  final PageCustomOverride? pageOverride;
  final String? sectionLabel;
  final double? globalHeaderAspect;
  final double? globalFooterAspect;
  final bool showDatesOnCover;
  final bool preferDesignedCover;
  final String coverTitle;
  final String validity;
  final String pageLabel;

  static const _defaultHeaderH = 204.0; // ~16% of 1280
  static const _halfHeroH = 614.0; // ~48% of 1280
  static const _defaultFooterH = 102.0; // ~8% of 1280

  @override
  Widget build(BuildContext context) {
    if (model.isCover) return _buildFullCover();

    final cols = 3;
    final rows = model.halfHero ? 2 : (itemsPerPage ~/ cols);
    final compact = model.halfHero || itemsPerPage == 12;
    final sectionTitle = sectionLabel;

    final headerBytes =
        pageOverride?.headerBytes ?? branding.headerBytes;
    final headerAspect =
        pageOverride?.headerAspect ?? globalHeaderAspect;
    final footerBytes =
        pageOverride?.footerBytes ?? branding.footerBytes;
    final footerAspect =
        pageOverride?.footerAspect ?? globalFooterAspect;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: SizedBox(
        width: 720,
        height: 1280,
        child: Column(
          children: [
            _buildHeaderBand(
              large: model.halfHero,
              customBytes: model.halfHero
                  ? (branding.coverBytes ?? headerBytes)
                  : headerBytes,
              customAspect: model.halfHero ? null : headerAspect,
            ),
            if (sectionTitle != null && sectionTitle.trim().isNotEmpty)
              ColoredBox(
                color: Colors.white,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 7),
                      decoration: BoxDecoration(
                        color: theme.primary,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        sectionTitle.trim(),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w900,
                          fontSize: 15,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            Expanded(
              child: ColoredBox(
                color: Colors.white,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Column(
                    children: [
                      for (var row = 0; row < rows; row++) ...[
                        if (row > 0) const SizedBox(height: 8),
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var col = 0; col < cols; col++) ...[
                                if (col > 0) const SizedBox(width: 8),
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
            _buildFooterBand(
              customBytes: footerBytes,
              customAspect: footerAspect,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFullCover() {
    final useDesigned =
        preferDesignedCover || branding.coverBytes == null;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: SizedBox(
        width: 720,
        height: 1280,
        child: ColoredBox(
          color: Colors.white,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (!useDesigned && branding.coverBytes != null)
                Center(
                  child: Image.memory(
                    branding.coverBytes!,
                    fit: BoxFit.contain,
                    width: double.infinity,
                    height: double.infinity,
                  ),
                )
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
              if (useDesigned)
                Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 36),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: const AppLogo(size: 88),
                        ),
                        const SizedBox(height: 22),
                        Text(
                          coverTitle,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 36,
                            fontWeight: FontWeight.w900,
                            height: 1.2,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          theme.headline,
                          style: TextStyle(
                            color: theme.accent,
                            fontSize: 24,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 18),
                        Text(
                          _branchAddress,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.92),
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (showDatesOnCover)
                Positioned(
                  left: 28,
                  right: 28,
                  bottom: 40,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 10),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(
                      validity,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ),
              Positioned(
                top: 20,
                left: 24,
                child: Text(
                  pageLabel,
                  style: TextStyle(
                    color: (useDesigned ? Colors.white : _titleNavy)
                        .withValues(alpha: 0.85),
                    fontWeight: FontWeight.w800,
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

  Widget _buildHeaderBand({
    required bool large,
    required Uint8List? customBytes,
    required double? customAspect,
  }) {
    if (customBytes != null && !large) {
      final aspect = customAspect ?? 3.2;
      return ColoredBox(
        color: Colors.white,
        child: AspectRatio(
          aspectRatio: aspect,
          child: Image.memory(customBytes, fit: BoxFit.contain),
        ),
      );
    }

    if (customBytes != null && large) {
      return SizedBox(
        height: _halfHeroH,
        width: double.infinity,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.memory(customBytes, fit: BoxFit.contain),
            if (showDatesOnCover)
              Positioned(
                left: 24,
                right: 24,
                bottom: 16,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    validity,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    return SizedBox(
      height: large ? _halfHeroH : _defaultHeaderH,
      width: double.infinity,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
            colors: [theme.primary, theme.secondary],
          ),
        ),
        child: Padding(
          padding: EdgeInsets.fromLTRB(24, large ? 28 : 18, 24, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: AppLogo(size: large ? 64 : 48),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'أقوى العروض بأفضل سعر',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: large ? 28 : 22,
                            fontWeight: FontWeight.w900,
                            height: 1.15,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: theme.accent,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            theme.headline,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: large ? 16 : 14,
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
                const SizedBox(height: 18),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.28),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    validity,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFooterBand({
    required Uint8List? customBytes,
    required double? customAspect,
  }) {
    if (customBytes != null) {
      final aspect = customAspect ?? 4.5;
      return ColoredBox(
        color: Colors.white,
        child: Stack(
          alignment: Alignment.bottomCenter,
          children: [
            AspectRatio(
              aspectRatio: aspect,
              child: Image.memory(customBytes, fit: BoxFit.contain),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                pageLabel,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                  fontSize: 12,
                  shadows: [Shadow(blurRadius: 6, color: Colors.black54)],
                ),
              ),
            ),
          ],
        ),
      );
    }

    return SizedBox(
      height: _defaultFooterH,
      width: double.infinity,
      child: ColoredBox(
        color: _offerPriceRed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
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
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  height: 1.25,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      validity,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    pageLabel,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.9),
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ],
          ),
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
    if (product.effectivePieces > 1) return '${product.effectivePieces} قطعة';
    final unit = product.unit.trim();
    final grams = RegExp(r'(\d+)\s*(g|gm|جم|جرام)', caseSensitive: false)
        .firstMatch(product.name);
    if (grams != null) return '${grams.group(1)} GM';
    final kilos =
        RegExp(r'(\d+(?:[.,]\d+)?)\s*(kg|كجم|كيلو)', caseSensitive: false)
            .firstMatch(product.name);
    if (kilos != null) return '${kilos.group(1)} KG';
    if (unit.contains('علبة') || unit.contains('كرتون')) return unit;
    if (unit == Product.defaultUnit || unit == 'قطعة') return 'قطعة';
    if (unit.isNotEmpty) return unit;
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
    final pct = listPrice != null && listPrice > 0
        ? (((listPrice - offerPrice) / listPrice) * 100).round()
        : 0;
    final nameSize = compact ? 13.5 : 15.5;
    final badge = _packBadge;
    final pounds = offerPrice.floor();
    final piasters =
        ((offerPrice - pounds) * 100).round().toString().padLeft(2, '0');

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _cardBorder, width: 1.2),
      ),
      clipBehavior: Clip.hardEdge,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 56,
            child: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: Colors.white),
                Padding(
                  padding: EdgeInsets.fromLTRB(8, badge == null ? 8 : 22, 8, 4),
                  child: ProductImage(
                    imageUrl:
                        product.hasValidImageUrl ? product.imageUrl : null,
                    fit: BoxFit.contain,
                    placeholderBackground: false,
                  ),
                ),
                if (badge != null)
                  PositionedDirectional(
                    top: 6,
                    start: 6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 3),
                      decoration: BoxDecoration(
                        color: AppColors.primary,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        badge,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w900,
                          fontSize: 10,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            flex: 44,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 2, 6, 6),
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
                          fontWeight: FontWeight.w800,
                          fontSize: nameSize,
                          height: 1.15,
                          color: _titleNavy,
                        ),
                      ),
                    ),
                  ),
                  if (listPrice != null) ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: _oldPriceAmber.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              'بدلاً من ${listPrice.toStringAsFixed(2)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: compact ? 9.5 : 10.5,
                                color: const Color(0xFF92400E),
                                decoration: TextDecoration.lineThrough,
                                decorationColor: const Color(0xFF92400E),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                        if (pct > 0) ...[
                          const SizedBox(width: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 5, vertical: 2),
                            decoration: BoxDecoration(
                              color: AppColors.primary,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              'وفر $pct%',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 9,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                  ],
                  Transform.rotate(
                    angle: -0.035,
                    child: Container(
                      width: double.infinity,
                      padding: EdgeInsets.symmetric(
                        vertical: compact ? 5 : 6,
                        horizontal: 6,
                      ),
                      decoration: BoxDecoration(
                        color: _offerPriceRed,
                        borderRadius: BorderRadius.circular(8),
                        boxShadow: [
                          BoxShadow(
                            color: _offerPriceRed.withValues(alpha: 0.28),
                            blurRadius: 4,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            '$pounds',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w900,
                              fontSize: compact ? 20 : 24,
                              height: 1,
                            ),
                          ),
                          const SizedBox(width: 2),
                          Padding(
                            padding: const EdgeInsets.only(bottom: 2),
                            child: Text(
                              '.$piasters ج.م',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.95),
                                fontWeight: FontWeight.w800,
                                fontSize: compact ? 10 : 11,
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
            ),
          ),
        ],
      ),
    );
  }
}
