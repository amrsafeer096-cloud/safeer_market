import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:intl/intl.dart' hide TextDirection;
import 'package:pasteboard/pasteboard.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../../core/web/web_file_download.dart';
import '../../../../core/web/web_image_clipboard.dart';
import '../../../../core/widgets/app_logo.dart';
import '../../../catalog/domain/main_categories.dart';
import '../../../home/domain/entities/product.dart';
import '../../../home/presentation/widgets/product_image.dart';
import '../../data/promo_brand_ad_models.dart';
import '../../data/promo_magazine_branding_store.dart';
import '../../data/promo_magazine_studio_models.dart';
import '../../data/promo_program_service.dart';
import '../../data/promo_white_bg_cutout.dart';
import '../../domain/product_search_filter.dart';
import 'magazine_program_sources.dart';

part 'promo_brand_zone_widgets.dart';
part 'promo_flyer_badges.dart';
part 'promo_magazine_history.dart';
part 'promo_magazine_pickers.dart';

/// Safeer Market branch line printed on every flyer page.
const _branchAddress =
    '77 شارع المهدي بن بركة متفرع من امتداد عباس العقاد - الحي السابع - مدينة نصر';

const _offerPriceRed = Color(0xFFD32F2F);
const _cardBorder = Color(0xFFE5E7EB);
const _titleNavy = Color(0xFF0F172A);

/// Preview scale for the center stage. Fit fills the pane; the other modes
/// keep the logical A4 canvas and let it scroll instead of shrinking.
enum _CanvasZoom {
  fit('ملاءمة'),
  x100('100%'),
  x125('125%');

  const _CanvasZoom(this.label);
  final String label;

  double get scale => switch (this) {
        _CanvasZoom.fit => 1,
        _CanvasZoom.x100 => 1,
        _CanvasZoom.x125 => 1.25,
      };
}

/// Price printed on a flyer card: active discount when it is a real markdown,
/// otherwise the charged price.
double _magazineOfferPrice(Product product) {
  final discount = product.discountPrice;
  if (discount != null && discount > 0 && discount < product.price) {
    return discount;
  }
  return product.effectivePrice;
}

int _roundedMagazinePrice(Product product) =>
    _magazineOfferPrice(product).round();

String _magazineNamePrefix(String name) {
  final parts = name.trim().split(RegExp(r'\s+'));
  if (parts.isEmpty) return '';
  return parts.first;
}

String _shortMagazineName(String name) {
  final words =
      name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.length <= 4) return words.join(' ');
  return words.take(4).join(' ');
}

/// Common prefix + differing middles + shared suffix, or shortened names.
String mergedMagazineTitle(List<String> names) {
  final cleaned = [
    for (final name in names)
      if (name.trim().isNotEmpty) name.trim(),
  ];
  if (cleaned.isEmpty) return '';
  if (cleaned.length == 1) return cleaned.first;
  final tokenized = [
    for (final name in cleaned)
      name.split(RegExp(r'\s+')).where((word) => word.isNotEmpty).toList(),
  ];
  if (tokenized.any((tokens) => tokens.isEmpty)) {
    return cleaned.map(_shortMagazineName).join(' / ');
  }
  final first = tokenized.first;
  var prefixLen = 0;
  for (var i = 0; i < first.length; i++) {
    final word = first[i];
    if (tokenized.every((tokens) => i < tokens.length && tokens[i] == word)) {
      prefixLen++;
    } else {
      break;
    }
  }
  var suffixLen = 0;
  for (var i = 1; i <= first.length - prefixLen; i++) {
    final word = first[first.length - i];
    final ok = tokenized.every((tokens) {
      final index = tokens.length - i;
      return index >= prefixLen && tokens[index] == word;
    });
    if (!ok) break;
    suffixLen++;
  }
  final middles = <String>[];
  for (final tokens in tokenized) {
    final end = tokens.length - suffixLen;
    if (end <= prefixLen) continue;
    final mid = tokens.sublist(prefixLen, end).join(' ');
    if (mid.isNotEmpty && !middles.contains(mid)) middles.add(mid);
  }
  if (middles.isEmpty) {
    if (prefixLen == first.length) return first.join(' ');
    return cleaned.map(_shortMagazineName).join(' / ');
  }
  final prefix = first.take(prefixLen).join(' ');
  final suffix =
      suffixLen == 0 ? '' : first.sublist(first.length - suffixLen).join(' ');
  return [
    if (prefix.isNotEmpty) prefix,
    middles.join(' / '),
    if (suffix.isNotEmpty) suffix,
  ].join(' ');
}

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
    this.layout,
    this.sticker = PromoPageSticker.none,
    this.sectionPillColor,
    this.imageScale,
    this.nameFontSize,
    this.priceBadgeScale,
    this.gridGap,
    this.priceBadgeStyle,
  });

  final Uint8List? headerBytes;
  final double? headerAspect;
  final Uint8List? footerBytes;
  final double? footerAspect;
  final String? sectionTitle;

  /// Optional MainCategory.id assigned to this page.
  final String? categoryId;
  final PromoFlyerLayout? layout;
  final PromoPageSticker sticker;
  final Color? sectionPillColor;
  final double? imageScale;
  final double? nameFontSize;
  final double? priceBadgeScale;
  final PromoGridGap? gridGap;
  final PromoPriceBadgeStyle? priceBadgeStyle;

  bool get isBlank =>
      headerBytes == null &&
      footerBytes == null &&
      (sectionTitle == null || sectionTitle!.trim().isEmpty) &&
      categoryId == null &&
      layout == null &&
      sticker == PromoPageSticker.none &&
      sectionPillColor == null &&
      imageScale == null &&
      nameFontSize == null &&
      priceBadgeScale == null &&
      gridGap == null &&
      priceBadgeStyle == null;

  PageCustomOverride copyWith({
    Uint8List? headerBytes,
    double? headerAspect,
    Uint8List? footerBytes,
    double? footerAspect,
    String? sectionTitle,
    String? categoryId,
    PromoFlyerLayout? layout,
    PromoPageSticker? sticker,
    Color? sectionPillColor,
    double? imageScale,
    double? nameFontSize,
    double? priceBadgeScale,
    PromoGridGap? gridGap,
    PromoPriceBadgeStyle? priceBadgeStyle,
    bool clearHeader = false,
    bool clearFooter = false,
    bool clearTitle = false,
    bool clearCategory = false,
    bool clearLayout = false,
    bool clearPillColor = false,
    bool clearImageScale = false,
    bool clearNameFontSize = false,
    bool clearPriceBadgeScale = false,
    bool clearGridGap = false,
    bool clearPriceBadgeStyle = false,
  }) {
    return PageCustomOverride(
      headerBytes: clearHeader ? null : (headerBytes ?? this.headerBytes),
      headerAspect: clearHeader ? null : (headerAspect ?? this.headerAspect),
      footerBytes: clearFooter ? null : (footerBytes ?? this.footerBytes),
      footerAspect: clearFooter ? null : (footerAspect ?? this.footerAspect),
      sectionTitle: clearTitle ? null : (sectionTitle ?? this.sectionTitle),
      categoryId: clearCategory ? null : (categoryId ?? this.categoryId),
      layout: clearLayout ? null : (layout ?? this.layout),
      sticker: sticker ?? this.sticker,
      sectionPillColor:
          clearPillColor ? null : (sectionPillColor ?? this.sectionPillColor),
      imageScale: clearImageScale ? null : (imageScale ?? this.imageScale),
      nameFontSize:
          clearNameFontSize ? null : (nameFontSize ?? this.nameFontSize),
      priceBadgeScale: clearPriceBadgeScale
          ? null
          : (priceBadgeScale ?? this.priceBadgeScale),
      gridGap: clearGridGap ? null : (gridGap ?? this.gridGap),
      priceBadgeStyle: clearPriceBadgeStyle
          ? null
          : (priceBadgeStyle ?? this.priceBadgeStyle),
    );
  }
}

const _studioSwatches = <Color>[
  Color(0xFF0B3D6E),
  Color(0xFF1E3A8A),
  Color(0xFF0F766E),
  Color(0xFF059669),
  Color(0xFF0284C7),
  Color(0xFF7F1D1D),
  Color(0xFFD32F2F),
  Color(0xFFE11D48),
  Color(0xFF9A3412),
  Color(0xFFD4A017),
  Color(0xFF111827),
  Color(0xFF0F172A),
];

Color? _parseHexColor(String raw) {
  var s = raw.trim().replaceAll('#', '');
  if (s.toLowerCase().startsWith('0x')) s = s.substring(2);
  if (s.length == 6) s = 'FF$s';
  if (s.length != 8) return null;
  final v = int.tryParse(s, radix: 16);
  if (v == null) return null;
  return Color(v);
}

String _hexColor(Color color) {
  final rgb = color.toARGB32() & 0xFFFFFF;
  return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
}

/// Opens «إنشاء مجلة عروض». With [programs], pages come from those promo
/// programs in that order (program 1's pages, then program 2's, …) and more
/// programs can be added, removed or reordered inside the studio; otherwise
/// [products] are paginated as before until programs are picked.
Future<void> showPromotionalMagazineGenerator(
  BuildContext context, {
  required List<Product> products,
  DateTime? initialStart,
  DateTime? initialEnd,
  Map<String, int>? programPageOf,
  Map<int, String> programPageNotes = const {},
  Map<int, String> programPageNames = const {},
  List<MagazineProgramSource> programs = const [],
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _MagazineProgramsHost(
      products: products,
      initialStart: initialStart,
      initialEnd: initialEnd,
      programPageOf: programPageOf ?? const {},
      programPageNotes: programPageNotes,
      programPageNames: programPageNames,
      programs: programs,
    ),
  );
}

/// Owns the ordered program selection; rebuilds the studio when it changes.
class _MagazineProgramsHost extends StatefulWidget {
  const _MagazineProgramsHost({
    required this.products,
    this.initialStart,
    this.initialEnd,
    this.programPageOf = const {},
    this.programPageNotes = const {},
    this.programPageNames = const {},
    this.programs = const [],
  });

  final List<Product> products;
  final DateTime? initialStart;
  final DateTime? initialEnd;
  final Map<String, int> programPageOf;
  final Map<int, String> programPageNotes;
  final Map<int, String> programPageNames;
  final List<MagazineProgramSource> programs;

  @override
  State<_MagazineProgramsHost> createState() => _MagazineProgramsHostState();
}

class _MagazineProgramsHostState extends State<_MagazineProgramsHost> {
  late List<MagazineProgramSource> _programs = [...widget.programs];
  late MagazineProgramBundle? _bundle =
      _programs.isEmpty ? null : combineMagazinePrograms(_programs);
  final _edited = ValueNotifier<bool>(false);
  var _generation = 0;
  var _loading = false;

  @override
  void dispose() {
    _edited.dispose();
    super.dispose();
  }

  Future<bool> _confirmRebuild() async {
    if (!_edited.value) return true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تغيير البرامج'),
        content: const Text(
          'سيعاد بناء صفحات المجلة بترتيب البرامج الجديد، وتضيع تعديلات '
          'الصفحات الحالية غير المحفوظة. متابعة؟',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('متابعة'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  void _apply(List<MagazineProgramSource> next) {
    setState(() {
      _programs = next;
      _bundle = next.isEmpty ? null : combineMagazinePrograms(next);
      _generation++;
      _edited.value = false;
    });
  }

  Future<void> _add() async {
    final picked = await showDialog<List<PromoProgramFilterOption>>(
      context: context,
      builder: (_) => _MagazineProgramPickerDialog(
        selectedIds: {for (final p in _programs) p.id},
      ),
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    if (!await _confirmRebuild() || !mounted) return;
    setState(() => _loading = true);
    final loaded = <MagazineProgramSource>[];
    String? error;
    try {
      final service = PromoProgramService();
      for (final option in picked) {
        final snapshot = await service.loadSnapshot(option.id);
        if (snapshot != null) {
          loaded.add(MagazineProgramSource.fromSnapshot(snapshot));
        }
      }
    } catch (e) {
      error = '$e';
    }
    if (!mounted) return;
    setState(() => _loading = false);
    if (error != null) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          content: Text('تعذر تحميل البرامج: $error'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('موافق'),
            ),
          ],
        ),
      );
    }
    if (loaded.isNotEmpty) _apply([..._programs, ...loaded]);
  }

  Future<void> _remove(int index) async {
    if (!await _confirmRebuild() || !mounted) return;
    _apply([..._programs]..removeAt(index));
  }

  Future<void> _move(int index, int delta) async {
    final target = index + delta;
    if (target < 0 || target >= _programs.length) return;
    if (!await _confirmRebuild() || !mounted) return;
    final next = [..._programs];
    final item = next.removeAt(index);
    next.insert(target, item);
    _apply(next);
  }

  @override
  Widget build(BuildContext context) {
    final bundle = _bundle;
    final bar = _MagazineProgramBar(
      programs: _programs,
      loading: _loading,
      skippedDuplicates: bundle?.skippedDuplicates ?? 0,
      onAdd: () => unawaited(_add()),
      onRemove: (i) => unawaited(_remove(i)),
      onMove: (i, delta) => unawaited(_move(i, delta)),
    );
    if (bundle == null) {
      return _PromoMagazineDialog(
        key: ValueKey(_generation),
        products: widget.products,
        initialStart: widget.initialStart,
        initialEnd: widget.initialEnd,
        programPageOf: widget.programPageOf,
        programPageNotes: widget.programPageNotes,
        programPageNames: widget.programPageNames,
        programBar: bar,
        edited: _edited,
      );
    }
    return _PromoMagazineDialog(
      key: ValueKey(_generation),
      products: bundle.products,
      initialStart: bundle.startAt,
      initialEnd: bundle.endAt,
      programPageOf: bundle.pageOf,
      programPageNotes: bundle.pageNotes,
      programPageNames: bundle.pageNames,
      programPageOrigins: bundle.pageOrigins,
      programBar: bar,
      edited: _edited,
    );
  }
}

/// «برامج المجلة»: ordered chips «1. #1715 — عروض الجبن» with reorder /
/// remove, and «إضافة برنامج». Editor only (outside the printed pages).
class _MagazineProgramBar extends StatelessWidget {
  const _MagazineProgramBar({
    required this.programs,
    required this.loading,
    required this.skippedDuplicates,
    required this.onAdd,
    required this.onRemove,
    required this.onMove,
  });

  final List<MagazineProgramSource> programs;
  final bool loading;
  final int skippedDuplicates;
  final VoidCallback onAdd;
  final ValueChanged<int> onRemove;
  final void Function(int index, int delta) onMove;

  @override
  Widget build(BuildContext context) {
    const ink = Color(0xFF3730A3);
    return Container(
      key: const Key('magazine-program-bar'),
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFFF5F7FF),
        border: Border.all(color: const Color(0xFFC7D2FE)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          const Icon(Icons.collections_bookmark_outlined, size: 18, color: ink),
          const SizedBox(width: 6),
          const Text(
            'برامج المجلة:',
            style: TextStyle(fontWeight: FontWeight.w800, color: ink),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  if (programs.isEmpty)
                    const Text(
                      'لا يوجد — الأصناف المحددة فقط',
                      style: TextStyle(color: Color(0xFF6B7280)),
                    ),
                  for (var i = 0; i < programs.length; i++) ...[
                    if (i > 0)
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 2),
                        child: Icon(Icons.arrow_back_rounded,
                            size: 14, color: Color(0xFF9CA3AF)),
                      ),
                    _chip(i),
                  ],
                ],
              ),
            ),
          ),
          if (skippedDuplicates > 0)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Tooltip(
                message: 'الصنف يظهر مرة واحدة: في أول برنامج يحتويه',
                child: Text(
                  'تجاهل $skippedDuplicates صنف مكرر',
                  style: const TextStyle(
                      fontSize: 12, color: Color(0xFFB45309)),
                ),
              ),
            ),
          if (loading)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 8),
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          OutlinedButton.icon(
            key: const Key('magazine-program-add'),
            onPressed: loading ? null : onAdd,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('إضافة برنامج'),
            style: OutlinedButton.styleFrom(
              visualDensity: VisualDensity.compact,
            ),
          ),
        ],
      ),
    );
  }

  Widget _chip(int i) {
    final program = programs[i];
    Widget action(IconData icon, String tip, VoidCallback? onTap) => IconButton(
          tooltip: tip,
          onPressed: loading ? null : onTap,
          icon: Icon(icon, size: 16),
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
        );
    return Container(
      key: Key('magazine-program-chip-$i'),
      padding: const EdgeInsetsDirectional.only(start: 10, end: 2),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: const Color(0xFFA5B4FC)),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240),
            child: Text(
              '${i + 1}. ${program.label}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          action(Icons.chevron_right_rounded, 'تقديم',
              i > 0 ? () => onMove(i, -1) : null),
          action(Icons.chevron_left_rounded, 'تأخير',
              i < programs.length - 1 ? () => onMove(i, 1) : null),
          action(Icons.close_rounded, 'إزالة', () => onRemove(i)),
        ],
      ),
    );
  }
}

/// Multi-select of active / saved / draft programs, searchable by number or
/// description; returns them in the order they were ticked.
class _MagazineProgramPickerDialog extends StatefulWidget {
  const _MagazineProgramPickerDialog({required this.selectedIds});

  final Set<String> selectedIds;

  @override
  State<_MagazineProgramPickerDialog> createState() =>
      _MagazineProgramPickerDialogState();
}

class _MagazineProgramPickerDialogState
    extends State<_MagazineProgramPickerDialog> {
  final _query = TextEditingController();
  late final Future<List<PromoProgramFilterOption>> _future =
      PromoProgramService().listProgramsForMagazineFilter(limit: 200);
  final _picked = <PromoProgramFilterOption>[];

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  static String _statusLabel(String status) => switch (status) {
        'draft' => 'مسودة',
        'approved' || 'saved_fujitsu' => 'معتمد',
        _ => status,
      };

  bool _matches(PromoProgramFilterOption p, String q) {
    if (q.isEmpty) return true;
    final digits = latinDigits(q).replaceAll('#', '').trim();
    if (RegExp(r'^\d+$').hasMatch(digits)) {
      return '${p.fujitsuPromId ?? ''}'.contains(digits) ||
          arabicSearchContains(p.description, q);
    }
    return q
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .every((w) => arabicSearchContains(p.description, w));
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.text.trim();
    return AlertDialog(
      title: const Text('إضافة برامج للمجلة'),
      content: SizedBox(
        width: 460,
        height: 460,
        child: Column(
          children: [
            TextField(
              key: const Key('magazine-program-search'),
              controller: _query,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'بحث برقم البرنامج أو الوصف',
                isDense: true,
                prefixIcon: Icon(Icons.search, size: 18),
                border: OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: FutureBuilder<List<PromoProgramFilterOption>>(
                future: _future,
                builder: (context, snap) {
                  if (snap.connectionState != ConnectionState.done) {
                    return const Center(
                      child: CircularProgressIndicator(strokeWidth: 2),
                    );
                  }
                  if (snap.hasError) {
                    return Text('تعذر تحميل البرامج: ${snap.error}');
                  }
                  final list = [
                    for (final p in snap.data ?? const <PromoProgramFilterOption>[])
                      if (_matches(p, q)) p,
                  ];
                  if (list.isEmpty) {
                    return const Center(child: Text('لا توجد برامج مطابقة'));
                  }
                  return ListView(
                    children: [
                      for (final p in list)
                        _tile(p, already: widget.selectedIds.contains(p.id)),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          key: const Key('magazine-program-confirm'),
          onPressed: _picked.isEmpty
              ? null
              : () => Navigator.pop(context, List.of(_picked)),
          child: Text(_picked.isEmpty
              ? 'إضافة'
              : 'إضافة ${_picked.length} برنامج'),
        ),
      ],
    );
  }

  Widget _tile(PromoProgramFilterOption p, {required bool already}) {
    final order = _picked.indexWhere((x) => x.id == p.id);
    return CheckboxListTile(
      dense: true,
      value: already || order >= 0,
      onChanged: already
          ? null
          : (v) => setState(() {
                if (v == true) {
                  _picked.add(p);
                } else {
                  _picked.removeWhere((x) => x.id == p.id);
                }
              }),
      title: Text(
        p.label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        already
            ? 'مضاف بالفعل'
            : '${_statusLabel(p.status)} • ${p.itemCount} صنف'
                '${order >= 0 ? ' • ترتيب ${order + 1}' : ''}',
      ),
    );
  }
}

class _FlyerPageModel {
  const _FlyerPageModel._({
    required this.isCover,
    required this.products,
    required this.halfHero,
    required this.categoryLabel,
    this.isPromoBlank = false,
    this.programPage,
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
    int? programPage,
  }) : this._(
          isCover: false,
          products: products,
          halfHero: halfHero,
          categoryLabel: categoryLabel,
          programPage: programPage,
        );

  /// Empty custom promo / interstitial page (no product grid).
  const _FlyerPageModel.promoBlank({String? categoryLabel, int? programPage})
      : this._(
          isCover: false,
          products: const [],
          halfHero: false,
          categoryLabel: categoryLabel ?? 'صفحة ترويجية',
          isPromoBlank: true,
          programPage: programPage,
        );

  final bool isCover;
  final List<Product> products;
  final bool halfHero;
  final String? categoryLabel;
  final bool isPromoBlank;

  /// Promo-program page this magazine page mirrors (1:1), if any.
  final int? programPage;
}

/// Designer-only note for a program page. Lives outside the page's
/// RepaintBoundary, so PNG / PDF / print never include it.
class _DesignerNoteBanner extends StatelessWidget {
  const _DesignerNoteBanner({
    required this.page,
    this.name,
    this.note,
    this.origin,
  });

  final int page;

  /// «حلواني» from ترويج صنف (page name), if set.
  final String? name;
  final String? note;

  /// «برنامج #1716 • ص 1» when the magazine combines several programs.
  final String? origin;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('magazine-designer-note'),
      margin: const EdgeInsets.fromLTRB(8, 6, 8, 2),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB),
        border: Border.all(color: const Color(0xFFF59E0B)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          const Icon(Icons.sticky_note_2_outlined,
              size: 18, color: Color(0xFFB45309)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              [
                [
                  name == null ? 'صفحة $page' : 'صفحة $page • $name',
                  if (origin != null) '($origin)',
                ].join(' '),
                if (note != null) 'ملاحظة للمصمم: $note',
              ].join(' — '),
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                color: Color(0xFF92400E),
              ),
            ),
          ),
          const Tooltip(
            message: 'لا تظهر في الطباعة أو التصدير',
            child: Icon(Icons.print_disabled_outlined,
                size: 16, color: Color(0xFFB45309)),
          ),
        ],
      ),
    );
  }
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
    this.programPageOf = const {},
    this.programPageNotes = const {},
    this.programPageNames = const {},
    this.programPageOrigins = const {},
    this.programBar,
    this.edited,
    super.key,
  });

  final List<Product> products;
  final DateTime? initialStart;
  final DateTime? initialEnd;

  /// Magazine page → «برنامج #1716 • ص 2» when several programs are combined.
  final Map<int, String> programPageOrigins;

  /// «برامج المجلة» selector shown under the title (not in the viewer).
  final Widget? programBar;

  /// Set to true once the user edits the studio (undo history grows).
  final ValueNotifier<bool>? edited;

  /// Product id → promo-program page. Non-empty pins every program page to
  /// exactly one magazine page (no auto-split / category regrouping).
  final Map<String, int> programPageOf;

  /// Designer notes per program page; shown beside the canvas, never exported.
  final Map<int, String> programPageNotes;

  /// «صفحة 1 • حلواني» names from ترويج صنف; editor only, never exported.
  final Map<int, String> programPageNames;

  @override
  State<_PromoMagazineDialog> createState() => _PromoMagazineDialogState();
}

class _PromoMagazineDialogState extends State<_PromoMagazineDialog> {
  /// Logical A4 canvas (210×297 mm @ ~96 dpi) → crisp export at pixelRatio 1.5.
  static const _pageW = 794.0;
  static const _pageH = 1123.0;
  static const _capturePixelRatio = 1.5;
  static const _historyLimit = 60;

  var _theme = PromoMagazineTheme.classic;
  var _itemsPerPage = 9;
  var _page1Layout = PromoMagazinePage1Layout.standard;
  var _showDatesOnCover = true;
  var _preferDesignedCover = false;
  var _separateCategoriesByPage = true;
  final _coverTitleCtrl = TextEditingController(text: 'أقوى عروض سفير ماركت');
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

  /// Extra pages appended after auto-pagination (duplicates / blank promos).
  final _extraPages = <_FlyerPageModel>[];
  late List<Product> _orderedProducts;
  final _excludedIds = <String>{};
  final _itemOverrides = <String, PromoItemOverride>{};
  String? _selectedProductId;
  final Set<String> _selectedIds = {};
  Set<String> _savedPageKeys = {};
  var _viewerOpen = false;
  var _viewerSavedOnly = true;
  var _viewerCursor = 0;
  var _swapMode = false;
  var _flatOrder = false;

  /// Session-only groups rendered as one card. First id is the primary slot.
  final _mergeGroups = <List<String>>[];
  var _canvasZoom = _CanvasZoom.fit;
  var _inspectorCollapsed = false;
  var _style = const PromoStudioStyleSettings();
  var _themeCustom = const PromoThemeCustomization();
  Timer? _styleSaveTimer;
  Timer? _overrideSaveTimer;
  final _brandPages = <int, PromoBrandPageConfig>{};
  PromoBrandZoneId? _selectedZoneId;
  var _brandBusy = false;
  var _brandDirty = false;
  Timer? _brandSaveTimer;
  Future<void>? _brandPersist;
  final _history = <_MagazineHistorySnapshot>[];
  var _historyIndex = -1;
  var _historyLocked = false;
  Timer? _historyDebounce;
  final _studioFocusNode = FocusNode();
  final _canvasPanLock = ValueNotifier<bool>(false);
  final _activeDragPixelDelta = ValueNotifier<Offset>(Offset.zero);
  final _activeResizeScaleMultiplier = ValueNotifier<double>(1);
  final _gestureLeaderId = ValueNotifier<String?>(null);
  var _proportionsOpen = false;

  static String _categorySortKey(Product p) {
    final main = MainCategories.byProductCategory(p.category);
    if (main != null) return main.name;
    final raw = p.category?.trim();
    if (raw != null && raw.isNotEmpty) return raw;
    return 'أخرى';
  }

  static String _categoryPill(String key) => 'قسم: $key';

  bool get _programMode => widget.programPageOf.isNotEmpty;

  List<_FlyerPageModel> _programPages(List<Product> items) {
    var last = 1;
    for (final page in widget.programPageOf.values) {
      if (page > last) last = page;
    }
    for (final page in [
      ...widget.programPageNotes.keys,
      ...widget.programPageNames.keys,
    ]) {
      if (page > last) last = page;
    }
    final byPage = <int, List<Product>>{};
    for (final p in items) {
      (byPage[widget.programPageOf[p.id] ?? 1] ??= []).add(p);
    }
    return [
      for (var page = 1; page <= last; page++)
        if (byPage[page] case final list? when list.isNotEmpty)
          _FlyerPageModel.products(list, programPage: page)
        else
          _FlyerPageModel.promoBlank(
            categoryLabel: 'صفحة $page',
            programPage: page,
          ),
    ];
  }

  String? _designerNoteFor(List<_FlyerPageModel> pages, int index) {
    if (index < 0 || index >= pages.length) return null;
    final page = pages[index].programPage;
    if (page == null) return null;
    final note = widget.programPageNotes[page]?.trim();
    return note == null || note.isEmpty ? null : note;
  }

  String? _programPageNameFor(List<_FlyerPageModel> pages, int index) {
    if (index < 0 || index >= pages.length) return null;
    final page = pages[index].programPage;
    if (page == null) return null;
    final name = widget.programPageNames[page]?.trim();
    return name == null || name.isEmpty ? null : name;
  }

  String? _programOriginFor(List<_FlyerPageModel> pages, int index) {
    if (index < 0 || index >= pages.length) return null;
    final page = pages[index].programPage;
    return page == null ? null : widget.programPageOrigins[page];
  }

  List<Product> get _sortedProducts {
    final list = [...widget.products];
    if (_programMode) return list;
    list.sort((a, b) {
      final byCat = _categorySortKey(a).compareTo(_categorySortKey(b));
      if (byCat != 0) return byCat;
      return a.name.compareTo(b.name);
    });
    return list;
  }

  List<Product> get _visibleProducts => [
        for (final p in _orderedProducts)
          if (!_excludedIds.contains(p.id) && !_isMergedSecondary(p.id)) p,
      ];

  Color get _effectivePrimary => _themeCustom.primary ?? _theme.primary;
  Color get _effectiveAccent => _themeCustom.accent ?? _theme.accent;

  String get _effectiveHeadline {
    final banner = _themeCustom.bannerText?.trim();
    if (banner != null && banner.isNotEmpty) return banner;
    return _theme.headline;
  }

  int get _uniqueCategoryCount =>
      {for (final p in widget.products) _categorySortKey(p)}.length;

  List<_FlyerPageModel> _paginateGrouped(List<Product> items) {
    if (items.isEmpty) return const [];
    final per = _itemsPerPage;
    final pages = <_FlyerPageModel>[];

    if (_separateCategoriesByPage && !_flatOrder) {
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
    final items = _visibleProducts;
    if (items.isEmpty) {
      if (_page1Layout == PromoMagazinePage1Layout.fullCover) {
        return const [_FlyerPageModel.cover()];
      }
      return const [];
    }

    final pages = <_FlyerPageModel>[];
    var remaining = items;

    if (_programMode) {
      if (_page1Layout == PromoMagazinePage1Layout.fullCover) {
        pages.add(const _FlyerPageModel.cover());
      }
      pages.addAll(_programPages(items));
      pages.addAll(_extraPages);
      return pages;
    }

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
    pages.addAll(_extraPages);
    return pages;
  }

  List<Product> _productsForPage(int index, _FlyerPageModel model) {
    final override = _pageOverrides[index];
    final categoryId = override?.categoryId;
    if (categoryId == null || model.isCover) return model.products;
    final cat = MainCategories.byId(categoryId);
    if (cat == null) return model.products;
    final filtered = [
      for (final p in _visibleProducts)
        if (MainCategories.byProductCategory(p.category)?.id == categoryId) p,
    ];
    if (filtered.isEmpty) return model.products;
    final end =
        filtered.length < _itemsPerPage ? filtered.length : _itemsPerPage;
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
    _separateCategoriesByPage = !_programMode && _uniqueCategoryCount > 1;
    if (_programMode && _page1Layout == PromoMagazinePage1Layout.halfCover) {
      _page1Layout = PromoMagazinePage1Layout.standard;
    }
    _orderedProducts = _sortedProducts;
    _ensureKeys();
    unawaited(_loadBranding());
    unawaited(_loadStudioPrefs());
    unawaited(_loadBrandPages());
    if (widget.initialStart == null && widget.initialEnd == null) {
      unawaited(_loadDefaultPeriod());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _pushHistory();
      _studioFocusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _styleSaveTimer?.cancel();
    _overrideSaveTimer?.cancel();
    _brandSaveTimer?.cancel();
    _historyDebounce?.cancel();
    _studioFocusNode.dispose();
    _canvasPanLock.dispose();
    _activeDragPixelDelta.dispose();
    _activeResizeScaleMultiplier.dispose();
    _gestureLeaderId.dispose();
    if (_brandDirty) _enqueueBrandSave();
    _coverTitleCtrl.dispose();
    super.dispose();
  }

  _MagazineHistorySnapshot _captureHistory() {
    return _MagazineHistorySnapshot(
      orderedProductIds: [for (final p in _orderedProducts) p.id],
      excludedIds: Set<String>.from(_excludedIds),
      mergeGroups: [
        for (final group in _mergeGroups) List<String>.from(group),
      ],
      itemOverrides: Map<String, PromoItemOverride>.from(_itemOverrides),
      pageOverrides: Map<int, PageCustomOverride>.from(_pageOverrides),
      brandPages: Map<int, PromoBrandPageConfig>.from(_brandPages),
      extraPages: List<_FlyerPageModel>.from(_extraPages),
      theme: _theme,
      style: _style,
      themeCustom: _themeCustom,
      pageIndex: _pageIndex,
      selectedProductId: _selectedProductId,
      selectedZoneId: _selectedZoneId,
      page1Layout: _page1Layout,
      itemsPerPage: _itemsPerPage,
      flatOrder: _flatOrder,
      coverTitle: _coverTitleCtrl.text,
      start: _start,
      end: _end,
      untilStock: _untilStock,
      preferDesignedCover: _preferDesignedCover,
      showDatesOnCover: _showDatesOnCover,
      separateCategoriesByPage: _separateCategoriesByPage,
      swapMode: _swapMode,
      savedPageKeys: Set<String>.from(_savedPageKeys),
      branding: _branding,
    );
  }

  void _applyHistory(_MagazineHistorySnapshot snap) {
    final byId = <String, Product>{
      for (final product in widget.products) product.id: product,
      for (final product in _orderedProducts) product.id: product,
    };
    _orderedProducts = [
      for (final id in snap.orderedProductIds)
        if (byId[id] != null) byId[id]!,
    ];
    // Keep any products not listed (shouldn't happen) at the end.
    final seen = snap.orderedProductIds.toSet();
    for (final product in widget.products) {
      if (!seen.contains(product.id) &&
          !_orderedProducts.any((p) => p.id == product.id)) {
        _orderedProducts.add(product);
      }
    }
    _excludedIds
      ..clear()
      ..addAll(snap.excludedIds);
    _mergeGroups
      ..clear()
      ..addAll([
        for (final group in snap.mergeGroups) List<String>.from(group),
      ]);
    _itemOverrides
      ..clear()
      ..addAll(snap.itemOverrides);
    _pageOverrides
      ..clear()
      ..addAll(snap.pageOverrides);
    _brandPages
      ..clear()
      ..addAll(snap.brandPages);
    _extraPages
      ..clear()
      ..addAll(snap.extraPages);
    _theme = snap.theme;
    _style = snap.style;
    _themeCustom = snap.themeCustom;
    _pageIndex = snap.pageIndex;
    _selectedProductId = snap.selectedProductId;
    _selectedZoneId = snap.selectedZoneId;
    _page1Layout = snap.page1Layout;
    _itemsPerPage = snap.itemsPerPage;
    _flatOrder = snap.flatOrder;
    _coverTitleCtrl.text = snap.coverTitle;
    _start = snap.start;
    _end = snap.end;
    _untilStock = snap.untilStock;
    _preferDesignedCover = snap.preferDesignedCover;
    _showDatesOnCover = snap.showDatesOnCover;
    _separateCategoriesByPage = snap.separateCategoriesByPage;
    _swapMode = snap.swapMode;
    _savedPageKeys = Set<String>.from(snap.savedPageKeys);
    _branding = snap.branding;
    _ensureKeys();
    _clampPageIndex();
  }

  void _pushHistory() {
    if (_historyLocked) return;
    final snap = _captureHistory();
    if (_historyIndex >= 0 &&
        _historyIndex < _history.length &&
        identical(_history[_historyIndex], snap)) {
      return;
    }
    if (_historyIndex < _history.length - 1) {
      _history.removeRange(_historyIndex + 1, _history.length);
    }
    _history.add(snap);
    if (_history.length > 1) widget.edited?.value = true;
    if (_history.length > _historyLimit) {
      final overflow = _history.length - _historyLimit;
      _history.removeRange(0, overflow);
    }
    _historyIndex = _history.length - 1;
  }

  void _pushHistoryDebounced([Duration delay = const Duration(milliseconds: 400)]) {
    if (_historyLocked) return;
    _historyDebounce?.cancel();
    _historyDebounce = Timer(delay, () {
      if (!mounted || _historyLocked) return;
      _pushHistory();
    });
  }

  bool get _canUndo => !_historyLocked && _historyIndex > 0;
  bool get _canRedo =>
      !_historyLocked && _historyIndex >= 0 && _historyIndex < _history.length - 1;

  void _undo() {
    if (!_canUndo) return;
    _historyDebounce?.cancel();
    setState(() {
      _historyLocked = true;
      _historyIndex--;
      _applyHistory(_history[_historyIndex]);
      _historyLocked = false;
    });
    _persistMagazineDraft();
  }

  void _redo() {
    if (!_canRedo) return;
    _historyDebounce?.cancel();
    setState(() {
      _historyLocked = true;
      _historyIndex++;
      _applyHistory(_history[_historyIndex]);
      _historyLocked = false;
    });
    _persistMagazineDraft();
  }

  Future<void> _loadBranding() async {
    final branding = await PromoMagazineBrandingStore.loadAll();
    double? headerAspect;
    double? footerAspect;
    if (branding.headerBytes != null) {
      headerAspect = _clampHeaderAspect(
          (await _readImageAspect(branding.headerBytes!)).$2);
    }
    if (branding.footerBytes != null) {
      footerAspect = _clampHeaderAspect(
          (await _readImageAspect(branding.footerBytes!)).$2);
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

  Future<void> _loadStudioPrefs() async {
    final style = await PromoMagazineStudioStore.loadStyle();
    final themeId = await PromoMagazineStudioStore.loadActiveThemeId();
    var theme = _theme;
    if (themeId != null) {
      for (final candidate in PromoMagazineTheme.values) {
        if (candidate.name == themeId) {
          theme = candidate;
          break;
        }
      }
    }
    final custom = await PromoMagazineStudioStore.loadTheme(theme.name);
    final savedPages = await PromoMagazineStudioStore.loadSavedPages();
    final overrides = await PromoMagazineStudioStore.loadOverrides();
    if (!mounted) return;
    setState(() {
      _style = style;
      _itemOverrides.addAll(overrides);
      _itemsPerPage = style.layout.capacity;
      _theme = theme;
      _themeCustom = custom;
      _savedPageKeys = savedPages;
      _pageIndex = 0;
    });
    _ensureKeys();
  }

  Future<void> _loadBrandPages() async {
    final pages = await PromoBrandAdStore.loadAll();
    if (!mounted) return;
    setState(() {
      if (_brandDirty) {
        for (final entry in pages.entries) {
          _brandPages.putIfAbsent(entry.key, () => entry.value);
        }
        return;
      }
      _brandPages
        ..clear()
        ..addAll(pages);
    });
  }

  void _scheduleBrandSave() {
    _brandDirty = true;
    _brandSaveTimer?.cancel();
    _brandSaveTimer = Timer(const Duration(milliseconds: 350), () {
      _brandSaveTimer = null;
      _enqueueBrandSave();
    });
  }

  void _enqueueBrandSave() {
    final previous = _brandPersist ?? Future<void>.value();
    _brandPersist = previous.then((_) => _writeBrandPages());
  }

  Future<void> _writeBrandPages() async {
    final snapshot = Map<int, PromoBrandPageConfig>.from(_brandPages);
    try {
      await PromoBrandAdStore.saveAll(snapshot);
    } catch (e, st) {
      debugPrint('brand page save failed: $e\n$st');
    }
  }

  PromoBrandPageConfig _brandConfig(int page) =>
      _brandPages[page] ?? const PromoBrandPageConfig();

  PromoBrandZoneId? _effectiveZone(int page) {
    final ids = zonesForLayout(_brandConfig(page).layout);
    if (ids.isEmpty) return null;
    final selected = _selectedZoneId;
    if (selected != null && ids.contains(selected)) return selected;
    return ids.first;
  }

  void _setBrandLayout(int page, PromoBrandPageLayout layout) {
    _pushHistory();
    final current = _brandConfig(page);
    final zones = <PromoBrandZoneId, PromoBrandZoneConfig>{
      for (final id in zonesForLayout(layout))
        id: current.zones[id] ?? PromoBrandZoneConfig(zoneId: id),
    };
    for (final entry in current.zones.entries) {
      zones.putIfAbsent(entry.key, () => entry.value);
    }
    setState(() {
      _brandPages[page] = PromoBrandPageConfig(layout: layout, zones: zones);
      final ids = zonesForLayout(layout);
      if (_selectedZoneId == null || !ids.contains(_selectedZoneId)) {
        _selectedZoneId = ids.isEmpty ? null : ids.first;
      }
    });
    _scheduleBrandSave();
  }

  void _updateZone(
    int page,
    PromoBrandZoneId zoneId,
    PromoBrandZoneConfig Function(PromoBrandZoneConfig current) updater, {
    bool debounceHistory = true,
  }) {
    if (debounceHistory) {
      _pushHistoryDebounced();
    } else {
      _pushHistory();
    }
    final current = _brandConfig(page);
    final zones =
        Map<PromoBrandZoneId, PromoBrandZoneConfig>.from(current.zones);
    final existing = zones[zoneId] ?? PromoBrandZoneConfig(zoneId: zoneId);
    zones[zoneId] = updater(existing);
    setState(() {
      _brandPages[page] = current.copyWith(zones: zones);
    });
    _scheduleBrandSave();
  }

  PromoBrandZoneConfig _retargetZone(
    PromoBrandZoneConfig src,
    PromoBrandZoneId id,
  ) {
    return PromoBrandZoneConfig(
      zoneId: id,
      backgroundBytes: src.backgroundBytes,
      bgFit: src.bgFit,
      bgScale: src.bgScale,
      bgOffsetX: src.bgOffsetX,
      bgOffsetY: src.bgOffsetY,
      productIds: List<String>.from(src.productIds),
      placements: List<PromoZoneItemPlacement>.from(src.placements),
      overlays: List<PromoFloatingOverlay>.from(src.overlays),
      productMode: src.productMode,
      placementMode: src.placementMode,
      columns: src.columns,
      itemScale: src.itemScale,
      brandName: src.brandName,
    );
  }

  void _swapZones(int page, PromoBrandZoneId a, PromoBrandZoneId b) {
    if (a == b) return;
    final current = _brandConfig(page);
    final zones =
        Map<PromoBrandZoneId, PromoBrandZoneConfig>.from(current.zones);
    final ca = zones[a] ?? PromoBrandZoneConfig(zoneId: a);
    final cb = zones[b] ?? PromoBrandZoneConfig(zoneId: b);
    zones[a] = _retargetZone(cb, a);
    zones[b] = _retargetZone(ca, b);
    setState(() {
      _brandPages[page] = current.copyWith(zones: zones);
    });
    _scheduleBrandSave();
  }

  void _swapBrandIndices(int a, int b) {
    if (a == b) return;
    final ca = _brandPages[a];
    final cb = _brandPages[b];
    if (ca == null && cb == null) return;
    if (cb == null) {
      _brandPages.remove(a);
    } else {
      _brandPages[a] = cb;
    }
    if (ca == null) {
      _brandPages.remove(b);
    } else {
      _brandPages[b] = ca;
    }
    _scheduleBrandSave();
  }

  void _reindexBrandAfterRemove(int removed) {
    final next = <int, PromoBrandPageConfig>{};
    var changed = false;
    for (final entry in _brandPages.entries) {
      if (entry.key == removed) {
        changed = true;
        continue;
      }
      final key = entry.key > removed ? entry.key - 1 : entry.key;
      if (key != entry.key) changed = true;
      next[key] = entry.value;
    }
    if (!changed) return;
    _brandPages
      ..clear()
      ..addAll(next);
    _scheduleBrandSave();
  }

  void _addProductToZone(int page, PromoBrandZoneId zoneId, String productId) {
    _updateZone(page, zoneId, (zone) {
      if (zone.productIds.contains(productId)) return zone;
      final ids = [...zone.productIds, productId];
      final index = ids.length - 1;
      final col = zone.columns.clamp(1, 5);
      final rows = (ids.length / col).ceil().clamp(1, 99);
      return zone.copyWith(
        productIds: ids,
        placements: [
          ...zone.placements,
          PromoZoneItemPlacement(
            productId: productId,
            x: ((index % col) + 0.5) / col,
            y: ((index ~/ col) + 0.5) / rows,
            cutout: zone.productMode == PromoZoneProductMode.cutout,
          ),
        ],
      );
    });
  }

  void _applyZoneProducts(int page, PromoBrandZoneId zoneId, List<String> ids) {
    final previous = _brandConfig(page).zone(zoneId).productIds.toSet();
    _updateZone(page, zoneId, (zone) {
      final keep = [
        for (final id in zone.productIds)
          if (ids.contains(id)) id,
      ];
      final keepSet = keep.toSet();
      return zone.copyWith(
        productIds: keep,
        placements: [
          for (final placement in zone.placements)
            if (keepSet.contains(placement.productId)) placement,
        ],
      );
    });
    for (final id in ids) {
      if (!previous.contains(id)) _addProductToZone(page, zoneId, id);
    }
  }

  PromoZoneItemPlacement _placementOrGridDefault(
    PromoBrandZoneConfig zone,
    String productId,
  ) {
    for (final placement in zone.placements) {
      if (placement.productId == productId) return placement;
    }
    final index = zone.productIds.indexOf(productId);
    final slot = index < 0 ? 0 : index;
    final cols = zone.columns.clamp(1, 5);
    final rows = (zone.productIds.length / cols).ceil().clamp(1, 99);
    return PromoZoneItemPlacement(
      productId: productId,
      x: ((slot % cols) + 0.5) / cols,
      y: ((slot ~/ cols) + 0.5) / rows,
      cutout: zone.productMode == PromoZoneProductMode.cutout,
    );
  }

  /// Applies one normalized delta to the dragged card and, when it is part of
  /// a multi-selection, to every other selected card. One history snapshot.
  void _moveFreeSelection(
    int page,
    PromoBrandZoneId zoneId,
    String productId,
    double dx,
    double dy,
  ) {
    _activeDragPixelDelta.value = Offset.zero;
    _gestureLeaderId.value = null;
    if (dx.abs() < 0.0008 && dy.abs() < 0.0008) return;
    _historyDebounce?.cancel();
    final current = _brandConfig(page);
    final zone = current.zone(zoneId);
    final group = _selectedIds.contains(productId) && _selectedIds.length > 1
        ? _selectedIds.where(zone.productIds.contains).toSet()
        : <String>{};
    group.add(productId);
    final zones =
        Map<PromoBrandZoneId, PromoBrandZoneConfig>.from(current.zones);
    final existing = zones[zoneId] ?? PromoBrandZoneConfig(zoneId: zoneId);
    final next = <PromoZoneItemPlacement>[];
    final seen = <String>{};
    for (final placement in existing.placements) {
      seen.add(placement.productId);
      if (!group.contains(placement.productId)) {
        next.add(placement);
        continue;
      }
      next.add(
        placement.copyWith(
          x: (placement.x + dx).clamp(0.0, 1.0),
          y: (placement.y + dy).clamp(0.0, 1.0),
        ),
      );
    }
    for (final id in group) {
      if (seen.contains(id)) continue;
      final origin = _placementOrGridDefault(existing, id);
      next.add(
        origin.copyWith(
          x: (origin.x + dx).clamp(0.0, 1.0),
          y: (origin.y + dy).clamp(0.0, 1.0),
        ),
      );
    }
    zones[zoneId] = existing.copyWith(
      productIds: [
        ...existing.productIds,
        for (final id in group)
          if (!existing.productIds.contains(id)) id,
      ],
      placements: next,
    );
    setState(() {
      _brandPages[page] = current.copyWith(zones: zones);
    });
    _pushHistory();
    _scheduleBrandSave();
  }

  void _commitGroupCardScale(String productId, double factor) {
    _activeResizeScaleMultiplier.value = 1;
    _gestureLeaderId.value = null;
    _historyDebounce?.cancel();
    if ((factor - 1).abs() < 0.008) return;
    final ids = _selectedIds.contains(productId) && _selectedIds.length > 1
        ? _selectedIds.toList()
        : <String>[productId];
    setState(() {
      for (final id in ids) {
        final prev = _itemOverrides[id] ?? const PromoItemOverride();
        final base = (prev.cardScale ?? _style.cardScale).clamp(0.65, 1.50);
        _itemOverrides[id] = prev.copyWith(
          cardScale: (base * factor).clamp(0.65, 1.50),
        );
      }
    });
    _pushHistory();
    _rememberOverrides();
  }

  void _rememberOverrides() {
    _overrideSaveTimer?.cancel();
    _overrideSaveTimer = Timer(const Duration(milliseconds: 350), () {
      unawaited(PromoMagazineStudioStore.saveOverrides(_itemOverrides));
    });
  }

  void _persistMagazineDraft() {
    _rememberOverrides();
    _persistSavedPages();
    _scheduleBrandSave();
    _styleSaveTimer?.cancel();
    unawaited(PromoMagazineStudioStore.saveStyle(_style));
    unawaited(PromoMagazineStudioStore.saveTheme(_theme.name, _themeCustom));
    unawaited(_persistBranding());
  }

  Future<void> _persistBranding() async {
    Future<void> write(String key, Uint8List? bytes) {
      if (bytes == null || bytes.isEmpty) {
        return PromoMagazineBrandingStore.clear(key);
      }
      return PromoMagazineBrandingStore.saveBytes(key, bytes);
    }

    await write(PromoMagazineBrandingStore.headerKey, _branding.headerBytes);
    await write(PromoMagazineBrandingStore.footerKey, _branding.footerBytes);
    await write(PromoMagazineBrandingStore.coverKey, _branding.coverBytes);
  }

  void _showStudioMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 3)),
    );
  }

  Future<bool> _confirmDestructive({
    required String title,
    required String message,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFDC2626),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('موافق'),
          ),
        ],
      ),
    );
    return result == true;
  }

  void _reindexPageOverridesAfterRemove(int removed) {
    final next = <int, PageCustomOverride>{};
    for (final entry in _pageOverrides.entries) {
      if (entry.key == removed) continue;
      next[entry.key > removed ? entry.key - 1 : entry.key] = entry.value;
    }
    _pageOverrides
      ..clear()
      ..addAll(next);
  }

  void _stripProductsFromBrandZones(Set<String> ids) {
    if (ids.isEmpty || _brandPages.isEmpty) return;
    final pages = Map<int, PromoBrandPageConfig>.from(_brandPages);
    pages.updateAll((_, config) {
      final zones = <PromoBrandZoneId, PromoBrandZoneConfig>{};
      for (final entry in config.zones.entries) {
        final zone = entry.value;
        zones[entry.key] = zone.copyWith(
          productIds: [
            for (final id in zone.productIds)
              if (!ids.contains(id)) id,
          ],
          placements: [
            for (final placement in zone.placements)
              if (!ids.contains(placement.productId)) placement,
          ],
        );
      }
      return config.copyWith(zones: zones);
    });
    _brandPages
      ..clear()
      ..addAll(pages);
  }

  Future<void> _confirmDeleteCurrentPage() async {
    if (_pages.isEmpty) return;
    final confirmed = await _confirmDestructive(
      title: 'حذف الصفحة',
      message: 'هل أنت متأكد من حذف الصفحة الحالية بمنتجاتها؟',
    );
    if (!confirmed || !mounted) return;
    final latest = _pages;
    if (latest.isEmpty) return;
    final index = _pageIndex.clamp(0, latest.length - 1);
    final page = latest[index];
    final beforeCount = latest.length;
    final autoCount = beforeCount - _extraPages.length;
    final signature = _pageSignature(index);
    final productIds = <String>{for (final product in page.products) product.id};
    for (final id in productIds.toList()) {
      final group = _mergeGroupFor(id);
      if (group != null) productIds.addAll(group);
    }
    _historyDebounce?.cancel();
    _pushHistory();
    setState(() {
      if (index >= autoCount) {
        final extraIndex = index - autoCount;
        if (extraIndex >= 0 && extraIndex < _extraPages.length) {
          _extraPages.removeAt(extraIndex);
        }
      } else if (page.isCover) {
        _page1Layout = PromoMagazinePage1Layout.standard;
      } else {
        _excludedIds.addAll(productIds);
        _stripProductsFromBrandZones(productIds);
      }
      final removedSlots = (beforeCount - _pages.length).clamp(0, beforeCount);
      for (var slot = 0; slot < removedSlots; slot++) {
        _reindexBrandAfterRemove(index);
        _reindexPageOverridesAfterRemove(index);
      }
      _savedPageKeys.remove(signature);
      _selectedIds.removeWhere((id) => productIds.contains(id));
      if (_selectedProductId != null &&
          productIds.contains(_selectedProductId)) {
        _selectedProductId = null;
      }
      _swapMode = false;
      _clampPageIndex();
    });
    _pushHistory();
    _ensureKeys();
    _persistMagazineDraft();
    _showStudioMessage('تم حذف الصفحة — يمكنك التراجع عبر زر تراجع');
  }

  Future<void> _confirmDeleteMagazine() async {
    final confirmed = await _confirmDestructive(
      title: 'حذف المجلة',
      message: 'هل أنت متأكد من حذف المجلة بالكامل بجميع صفحاتها ومنتجاتها؟',
    );
    if (!confirmed || !mounted) return;
    _historyDebounce?.cancel();
    _pushHistory();
    setState(() {
      _excludedIds
        ..clear()
        ..addAll([for (final product in _orderedProducts) product.id]);
      _extraPages.clear();
      _pageOverrides.clear();
      _brandPages.clear();
      _savedPageKeys.clear();
      _mergeGroups.clear();
      _selectedIds.clear();
      _selectedProductId = null;
      _selectedZoneId = null;
      _itemOverrides.clear();
      _pageIndex = 0;
      _viewerOpen = false;
      _viewerCursor = 0;
      _swapMode = false;
      _page1Layout = PromoMagazinePage1Layout.standard;
      _style = const PromoStudioStyleSettings();
      _itemsPerPage = _style.layout.capacity;
      _themeCustom = const PromoThemeCustomization();
      _branding = const PromoMagazineBranding();
      _globalHeaderAspect = null;
      _globalFooterAspect = null;
      _clampPageIndex();
    });
    _pushHistory();
    _ensureKeys();
    _persistMagazineDraft();
    _showStudioMessage('تم حذف المجلة بالكامل');
  }

  String _pageSignature(int index) {
    final pages = _pages;
    if (index < 0 || index >= pages.length) return 'missing-$index';
    final page = pages[index];
    if (page.isCover) return 'cover';
    if (page.isPromoBlank) return 'blank-$index';
    final ids = [for (final product in page.products) product.id]..sort();
    return ids.join('|');
  }

  List<int> get _editingIndices {
    final pages = _pages;
    return [
      for (var i = 0; i < pages.length; i++)
        if (!_savedPageKeys.contains(_pageSignature(i))) i,
    ];
  }

  List<int> get _savedIndices {
    final pages = _pages;
    return [
      for (var i = 0; i < pages.length; i++)
        if (_savedPageKeys.contains(_pageSignature(i))) i,
    ];
  }

  void _persistSavedPages() {
    unawaited(PromoMagazineStudioStore.saveSavedPages(_savedPageKeys));
  }

  void _saveCurrentPage() {
    if (_pages.isEmpty) return;
    final index = _pageIndex.clamp(0, _pages.length - 1);
    setState(() {
      _savedPageKeys.add(_pageSignature(index));
      final next = _editingIndices;
      if (next.isEmpty) return;
      final later = next.where((i) => i > index);
      _pageIndex = later.isEmpty ? next.first : later.first;
    });
    _persistSavedPages();
  }

  void _returnPageToEditor(int index) {
    if (index < 0 || index >= _pages.length) return;
    setState(() {
      _savedPageKeys.remove(_pageSignature(index));
      _viewerOpen = false;
      _pageIndex = index;
    });
    _persistSavedPages();
  }

  void _stepEditing(int delta) {
    final indices = _editingIndices;
    if (indices.isEmpty) return;
    final pos = indices.indexOf(_pageIndex);
    final next = pos < 0
        ? (delta > 0 ? 0 : indices.length - 1)
        : (pos + delta).clamp(0, indices.length - 1);
    setState(() => _pageIndex = indices[next]);
  }

  void _updatePlacement(
    int page,
    PromoBrandZoneId zoneId,
    String productId,
    PromoZoneItemPlacement Function(PromoZoneItemPlacement current) updater, {
    bool debounceHistory = true,
  }) {
    _updateZone(
      page,
      zoneId,
      (zone) {
        var found = false;
        final next = <PromoZoneItemPlacement>[];
        for (final placement in zone.placements) {
          if (placement.productId == productId) {
            found = true;
            next.add(updater(placement));
          } else {
            next.add(placement);
          }
        }
        if (!found) {
          next.add(updater(PromoZoneItemPlacement(
            productId: productId,
            cutout: zone.productMode == PromoZoneProductMode.cutout,
          )));
        }
        final ids = zone.productIds.contains(productId)
            ? zone.productIds
            : [...zone.productIds, productId];
        return zone.copyWith(productIds: ids, placements: next);
      },
      debounceHistory: debounceHistory,
    );
  }

  void _moveOverlay(
    int page,
    PromoBrandZoneId zoneId,
    String overlayId,
    double x,
    double y,
  ) {
    _updateZone(
      page,
      zoneId,
      (zone) {
        return zone.copyWith(
          overlays: [
            for (final overlay in zone.overlays)
              if (overlay.id == overlayId)
                overlay.copyWith(x: x, y: y)
              else
                overlay,
          ],
        );
      },
      debounceHistory: true,
    );
  }

  void _updateOverlay(
    int page,
    PromoBrandZoneId zoneId,
    String overlayId,
    PromoFloatingOverlay Function(PromoFloatingOverlay current) updater,
  ) {
    _updateZone(page, zoneId, (zone) {
      return zone.copyWith(
        overlays: [
          for (final overlay in zone.overlays)
            if (overlay.id == overlayId) updater(overlay) else overlay,
        ],
      );
    });
  }

  Future<void> _pickZoneBackground(int page, PromoBrandZoneId zoneId) async {
    // Zone artwork is stored only on PromoBrandZoneConfig.backgroundBytes —
    // never on page/header branding slots.
    final bytes = await _pickImageBytes();
    if (bytes == null || !mounted) return;
    final shrunk = _shrinkRaster(bytes, maxSide: 1400);
    _updateZone(
      page,
      zoneId,
      (zone) => zone.copyWith(
        backgroundBytes: shrunk,
        bgFit: PromoZoneBgFit.fill,
      ),
      debounceHistory: false,
    );
    if (!mounted) return;
    setState(() => _selectedZoneId = zoneId);
  }

  Future<void> _clearZoneBackground(int page, PromoBrandZoneId zoneId) async {
    _updateZone(
      page,
      zoneId,
      (zone) => zone.copyWith(clearBackground: true),
      debounceHistory: false,
    );
  }

  Uint8List _shrinkRaster(Uint8List bytes, {int maxSide = 1080}) {
    try {
      final decoded = img.decodeImage(bytes);
      if (decoded == null) return bytes;
      final largest =
          decoded.width > decoded.height ? decoded.width : decoded.height;
      img.Image image = decoded;
      if (largest > maxSide) {
        final scale = maxSide / largest;
        image = img.copyResize(
          decoded,
          width: (decoded.width * scale).round().clamp(1, maxSide).toInt(),
          height: (decoded.height * scale).round().clamp(1, maxSide).toInt(),
        );
      }
      if (_imageHasTransparency(image)) {
        return Uint8List.fromList(img.encodePng(image));
      }
      return Uint8List.fromList(img.encodeJpg(image, quality: 82));
    } catch (e, st) {
      debugPrint('shrink raster failed: $e\n$st');
      return bytes;
    }
  }

  bool _imageHasTransparency(img.Image image) {
    if (image.numChannels < 4) return false;
    final stepX = (image.width / 32).ceil().clamp(1, image.width);
    final stepY = (image.height / 32).ceil().clamp(1, image.height);
    for (var y = 0; y < image.height; y += stepY) {
      for (var x = 0; x < image.width; x += stepX) {
        if (image.getPixel(x, y).a.toInt() < 250) return true;
      }
    }
    return false;
  }

  Future<Uint8List?> _loadProductImageBytes(Product product) async {
    final custom = _itemOverrides[product.id]?.customImageBytes;
    if (custom != null && custom.isNotEmpty) return custom;
    final url = product.imageUrl?.trim();
    if (!product.hasValidImageUrl || url == null || url.isEmpty) return null;
    final response = await http.get(Uri.parse(url));
    if (response.statusCode < 200 || response.statusCode >= 300) return null;
    if (response.bodyBytes.isEmpty) return null;
    return response.bodyBytes;
  }

  Future<bool> _runAutoCutout(
    int page,
    PromoBrandZoneId zoneId,
    String productId,
  ) async {
    final product = _productById(productId);
    if (product == null) return false;
    try {
      final raw = await _loadProductImageBytes(product);
      if (raw == null || raw.isEmpty || !mounted) return false;
      final prepared = _shrinkRaster(raw, maxSide: 900);
      final cutout = await removeWhiteBackgroundAsync(prepared);
      if (cutout == null || !mounted) return false;
      _updatePlacement(
        page,
        zoneId,
        productId,
        (placement) => placement.copyWith(
          cutoutBytes: cutout,
          cutout: true,
          autoCutout: true,
        ),
      );
      return true;
    } catch (e, st) {
      debugPrint('auto cutout failed: $e\n$st');
      return false;
    }
  }

  Future<void> _cutoutZone(int page, PromoBrandZoneId zoneId) async {
    if (_brandBusy) return;
    final zone = _brandConfig(page).zone(zoneId);
    final selected = _selectedProductId;
    final ids = selected != null && zone.productIds.contains(selected)
        ? <String>[selected]
        : List<String>.from(zone.productIds);
    if (ids.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('أضف أصنافاً للمنطقة أولاً'),
      ));
      return;
    }
    setState(() => _brandBusy = true);
    var ok = 0;
    try {
      for (final id in ids) {
        if (await _runAutoCutout(page, zoneId, id)) ok++;
      }
    } finally {
      if (mounted) setState(() => _brandBusy = false);
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      backgroundColor: ok == 0 ? AppColors.secondary : AppColors.success,
      content: Text(
        ok == 0 ? 'تعذّر تفريغ الخلفية البيضاء' : 'تم تفريغ خلفية $ok صنف',
      ),
    ));
  }

  Future<void> _selectTheme(PromoMagazineTheme theme) async {
    final custom = await PromoMagazineStudioStore.loadTheme(theme.name);
    if (!mounted) return;
    _pushHistory();
    setState(() {
      _theme = theme;
      _themeCustom = custom;
    });
    unawaited(PromoMagazineStudioStore.saveActiveThemeId(theme.name));
  }

  void _setStyle(PromoStudioStyleSettings next) {
    _pushHistoryDebounced();
    setState(() {
      final layoutChanged = next.layout != _style.layout;
      _style = next;
      _itemsPerPage = next.layout.capacity;
      if (layoutChanged) _pageIndex = 0;
    });
    _ensureKeys();
    _styleSaveTimer?.cancel();
    _styleSaveTimer = Timer(const Duration(milliseconds: 350), () {
      unawaited(PromoMagazineStudioStore.saveStyle(_style));
    });
  }

  Future<Uint8List?> _pickImageBytes() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp'],
    );
    if (file == null) return null;
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) return null;
    return bytes;
  }

  void _commitVisibleOrder(List<Product> visibleOrder) {
    final excluded = [
      for (final p in _orderedProducts)
        if (_excludedIds.contains(p.id)) p,
    ];
    _orderedProducts = [...visibleOrder, ...excluded];
    _flatOrder = true;
  }

  void _swapById(String aId, String bId) {
    final ia = _orderedProducts.indexWhere((p) => p.id == aId);
    final ib = _orderedProducts.indexWhere((p) => p.id == bId);
    if (ia < 0 || ib < 0 || ia == ib) return;
    final tmp = _orderedProducts[ia];
    _orderedProducts[ia] = _orderedProducts[ib];
    _orderedProducts[ib] = tmp;
    _flatOrder = true;
  }

  Set<String> get _selection {
    if (_selectedIds.isNotEmpty) return _selectedIds;
    final id = _selectedProductId;
    return id == null ? const {} : {id};
  }

  void _clearSelection() {
    setState(() {
      _selectedIds.clear();
      _selectedProductId = null;
      _swapMode = false;
    });
  }

  void _selectAllOnPage() {
    final slots = _currentPageSlotProducts();
    setState(() {
      _selectedIds
        ..clear()
        ..addAll(slots.map((product) => product.id));
      _selectedProductId =
          _selectedIds.isEmpty ? null : _selectedIds.first;
      _swapMode = false;
    });
  }

  void _patchSelection(
    PromoItemOverride Function(PromoItemOverride prev) patch,
  ) {
    final ids = _selection.toList();
    if (ids.isEmpty) return;
    _pushHistory();
    setState(() {
      for (final id in ids) {
        final prev = _itemOverrides[id] ?? const PromoItemOverride();
        _itemOverrides[id] = patch(prev);
      }
    });
    _rememberOverrides();
  }

  bool get _textFieldFocused {
    final node = FocusManager.instance.primaryFocus;
    final ctx = node?.context;
    if (ctx == null) return false;
    final widget = ctx.widget;
    if (widget is EditableText || widget is TextField) return true;
    return ctx.findAncestorStateOfType<EditableTextState>() != null;
  }

  void _onProductTap(Product product) {
    _studioFocusNode.requestFocus();
    final multi = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (!multi &&
        _swapMode &&
        _selectedProductId != null &&
        _selectedProductId != product.id &&
        _selectedIds.length < 2) {
      setState(() {
        _swapById(_selectedProductId!, product.id);
        _swapMode = false;
        _selectedIds
          ..clear()
          ..add(product.id);
        _selectedProductId = product.id;
      });
      return;
    }
    setState(() {
      if (multi) {
        if (_selectedIds.isEmpty && _selectedProductId != null) {
          _selectedIds.add(_selectedProductId!);
        }
        if (_selectedIds.contains(product.id)) {
          _selectedIds.remove(product.id);
        } else {
          _selectedIds.add(product.id);
        }
        _selectedProductId =
            _selectedIds.isEmpty ? null : _selectedIds.last;
      } else {
        _selectedIds
          ..clear()
          ..add(product.id);
        _selectedProductId = product.id;
      }
      _swapMode = false;
    });
  }

  void _nudgeSelected(int delta) {
    final id = _selectedProductId;
    if (id == null) return;
    final visibleIdx = <int>[];
    for (var i = 0; i < _orderedProducts.length; i++) {
      if (!_excludedIds.contains(_orderedProducts[i].id)) visibleIdx.add(i);
    }
    final pos = visibleIdx.indexWhere((i) => _orderedProducts[i].id == id);
    final next = pos + delta;
    if (pos < 0 || next < 0 || next >= visibleIdx.length) return;
    setState(() {
      final a = visibleIdx[pos];
      final b = visibleIdx[next];
      final tmp = _orderedProducts[a];
      _orderedProducts[a] = _orderedProducts[b];
      _orderedProducts[b] = tmp;
      _flatOrder = true;
    });
  }

  List<Product> _visualContentOrder() {
    final pages = _pages;
    final out = <Product>[];
    final seen = <String>{};
    for (final page in pages) {
      if (page.isCover) continue;
      for (final p in page.products) {
        if (seen.add(p.id)) out.add(p);
      }
    }
    for (final p in _visibleProducts) {
      if (seen.add(p.id)) out.add(p);
    }
    return out;
  }

  void _moveProductToPage(String id, int pageIndex) {
    final pages = _pages;
    if (pageIndex < 0 || pageIndex >= pages.length) return;
    if (pages[pageIndex].isCover) return;
    final order = _visualContentOrder();
    final from = order.indexWhere((p) => p.id == id);
    if (from < 0) return;
    final product = order.removeAt(from);
    var insertAt = 0;
    var cursor = 0;
    for (var i = 0; i < pages.length; i++) {
      if (pages[i].isCover) continue;
      if (i == pageIndex) {
        insertAt = cursor;
        break;
      }
      cursor += pages[i].products.length;
    }
    if (from < insertAt) insertAt -= 1;
    if (insertAt < 0) insertAt = 0;
    if (insertAt > order.length) insertAt = order.length;
    order.insert(insertAt, product);
    setState(() {
      _commitVisibleOrder(order);
      _selectedProductId = id;
      _swapMode = false;
    });
  }

  bool _canShiftPage(int page, int delta) {
    final pages = _pages;
    final j = page + delta;
    if (page < 0 || j < 0 || page >= pages.length || j >= pages.length) {
      return false;
    }
    if (pages[page].isCover || pages[j].isCover) return false;
    return true;
  }

  void _shiftPage(int delta) {
    final pages = _pages;
    final i = _pageIndex;
    final j = i + delta;
    if (!_canShiftPage(i, delta)) return;
    // Extra (duplicate/blank) pages: swap within _extraPages when both sides are extras.
    final autoCount = pages.length - _extraPages.length;
    if (i >= autoCount && j >= autoCount) {
      final ei = i - autoCount;
      final ej = j - autoCount;
      setState(() {
        final tmp = _extraPages[ei];
        _extraPages[ei] = _extraPages[ej];
        _extraPages[ej] = tmp;
        _swapBrandIndices(i, j);
        _pageIndex = j;
      });
      _ensureKeys();
      return;
    }
    if (pages[i].isPromoBlank || pages[j].isPromoBlank) return;
    final chunks = <int, List<Product>>{};
    for (var pi = 0; pi < pages.length; pi++) {
      if (!pages[pi].isCover && !pages[pi].isPromoBlank) {
        chunks[pi] = [...pages[pi].products];
      }
    }
    final newOrder = <Product>[];
    final seen = <String>{};
    for (var pi = 0; pi < pages.length; pi++) {
      if (pages[pi].isCover || pages[pi].isPromoBlank) continue;
      final source = pi == i ? j : (pi == j ? i : pi);
      final chunk = chunks[source];
      if (chunk == null) continue;
      for (final p in chunk) {
        if (seen.add(p.id)) newOrder.add(p);
      }
    }
    for (final p in _visibleProducts) {
      if (seen.add(p.id)) newOrder.add(p);
    }
    setState(() {
      _commitVisibleOrder(newOrder);
      _swapBrandIndices(i, j);
      _pageIndex = j;
    });
    _ensureKeys();
  }

  void _duplicateCurrentPage() {
    final pages = _pages;
    if (pages.isEmpty) return;
    final srcIndex = _pageIndex.clamp(0, pages.length - 1);
    final page = pages[srcIndex];
    if (page.isCover) return;
    final newIndex = pages.length;
    setState(() {
      if (page.isPromoBlank || page.products.isEmpty) {
        _extraPages.add(const _FlyerPageModel.promoBlank());
      } else {
        _extraPages.add(_FlyerPageModel.products(
          [...page.products],
          categoryLabel: page.categoryLabel,
        ));
      }
      final src = _brandPages[srcIndex];
      if (src != null) _brandPages[newIndex] = src;
      _pageIndex = newIndex;
    });
    _ensureKeys();
    if (_brandPages.containsKey(newIndex)) _scheduleBrandSave();
  }

  void _insertBlankPromoPage() {
    final pages = _pages;
    setState(() {
      _extraPages.add(const _FlyerPageModel.promoBlank(
        categoryLabel: 'صفحة ترويجية مخصصة',
      ));
      _pageIndex = pages.length;
    });
    _ensureKeys();
  }

  void _deleteCurrentEmptyPage() {
    final pages = _pages;
    if (pages.isEmpty) return;
    final i = _pageIndex.clamp(0, pages.length - 1);
    final page = pages[i];
    final autoCount = pages.length - _extraPages.length;
    if (i < autoCount) {
      // Auto pages: only clear if empty of products.
      if (page.products.isNotEmpty || page.isCover) return;
      return;
    }
    final ei = i - autoCount;
    if (ei < 0 || ei >= _extraPages.length) return;
    final extra = _extraPages[ei];
    if (!extra.isPromoBlank && extra.products.isNotEmpty) return;
    setState(() {
      _extraPages.removeAt(ei);
      _pageOverrides.remove(i);
      _reindexBrandAfterRemove(i);
      _pageIndex = (i - 1).clamp(0, (pages.length - 2).clamp(0, 9999));
    });
    _ensureKeys();
  }

  void _toggleSelectedHero() {
    final id = _selectedProductId;
    if (id == null) return;
    final current = _itemOverrides[id] ?? const PromoItemOverride();
    setState(() {
      _itemOverrides[id] = current.copyWith(hero: !current.hero);
    });
  }

  void _deleteSelectedByKeyboard() {
    if (_textFieldFocused) return;
    _excludeSelected();
  }

  void _excludeSelected() {
    final ids = <String>{..._selectedIds};
    if (_selectedProductId != null) ids.add(_selectedProductId!);
    if (ids.isEmpty) return;
    _historyDebounce?.cancel();
    setState(() {
      for (final id in ids) {
        _mergeGroups.removeWhere((group) => group.contains(id));
        _excludedIds.add(id);
      }
      final pages = Map<int, PromoBrandPageConfig>.from(_brandPages);
      pages.updateAll((_, config) {
        final zones = <PromoBrandZoneId, PromoBrandZoneConfig>{};
        for (final entry in config.zones.entries) {
          final zone = entry.value;
          zones[entry.key] = zone.copyWith(
            productIds: [
              for (final id in zone.productIds)
                if (!ids.contains(id)) id,
            ],
            placements: [
              for (final placement in zone.placements)
                if (!ids.contains(placement.productId)) placement,
            ],
          );
        }
        return config.copyWith(zones: zones);
      });
      _brandPages
        ..clear()
        ..addAll(pages);
      _selectedIds.clear();
      _selectedProductId = null;
      _swapMode = false;
      _clampPageIndex();
    });
    _pushHistory();
    _ensureKeys();
    _scheduleBrandSave();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('تم حذف ${ids.length} صنف من المجلة'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _clampPageIndex() {
    final count = _pages.length;
    if (count == 0) {
      _pageIndex = 0;
      return;
    }
    if (_pageIndex >= count) _pageIndex = count - 1;
    if (_pageIndex < 0) _pageIndex = 0;
  }

  List<String>? _mergeGroupFor(String id) {
    for (final group in _mergeGroups) {
      if (group.contains(id)) return group;
    }
    return null;
  }

  bool _isMergedSecondary(String id) {
    final group = _mergeGroupFor(id);
    if (group == null || group.isEmpty) return false;
    return group.first != id;
  }

  Product? _productById(String id) {
    for (final product in _orderedProducts) {
      if (product.id == id) return product;
    }
    return null;
  }

  Map<String, List<Product>> get _mergedByPrimary {
    final map = <String, List<Product>>{};
    for (final group in _mergeGroups) {
      if (group.length < 2) continue;
      final products = <Product>[];
      for (final id in group) {
        final product = _productById(id);
        if (product != null && !_excludedIds.contains(id))
          products.add(product);
      }
      if (products.length >= 2) map[products.first.id] = products;
    }
    return map;
  }

  List<Product> _slotsForPage(int index, _FlyerPageModel model) => [
        for (final product in _productsForPage(index, model))
          if (!_isMergedSecondary(product.id)) product,
      ];

  void _applyMerge(List<String> ids) {
    final clean = <String>[];
    for (final id in ids) {
      if (id.isEmpty || clean.contains(id) || _excludedIds.contains(id)) {
        continue;
      }
      if (_productById(id) == null) continue;
      clean.add(id);
      if (clean.length >= 12) break;
    }
    if (clean.length < 2) return;
    for (final id in clean) {
      for (final group in _mergeGroups) {
        group.remove(id);
      }
    }
    _mergeGroups.removeWhere((group) => group.length < 2);
    _mergeGroups.add(List<String>.from(clean));
    final selected = _selectedProductId;
    if (selected != null &&
        clean.contains(selected) &&
        selected != clean.first) {
      _selectedProductId = clean.first;
    }
  }

  void _mergeProducts(List<String> ids) {
    _pushHistory();
    setState(() {
      _applyMerge(ids);
      _clampPageIndex();
    });
    _ensureKeys();
    unawaited(_autoCutoutMergedIds(ids));
  }

  void _unmerge(String id) {
    _pushHistory();
    setState(() {
      _mergeGroups.removeWhere((group) => group.contains(id));
      _clampPageIndex();
    });
    _ensureKeys();
  }

  Future<void> _autoCutoutMergedIds(List<String> ids) async {
    for (final id in ids) {
      final product = _productById(id);
      if (product == null) continue;
      final existing = _itemOverrides[id]?.cutoutBytes;
      if (existing != null && existing.isNotEmpty) continue;
      try {
        final raw = await _loadProductImageBytes(product);
        if (raw == null || raw.isEmpty || !mounted) continue;
        final prepared = _shrinkRaster(raw, maxSide: 900);
        final cutout = await removeWhiteBackgroundAsync(prepared);
        if (cutout == null || !mounted) continue;
        setState(() {
          final prev = _itemOverrides[id] ?? const PromoItemOverride();
          _itemOverrides[id] = prev.copyWith(cutoutBytes: cutout);
        });
      } catch (e, st) {
        debugPrint('merged cutout failed for $id: $e\n$st');
      }
    }
    if (mounted) _pushHistoryDebounced();
  }

  bool _samePriceAndPrefix(Product a, Product b) {
    if (_roundedMagazinePrice(a) != _roundedMagazinePrice(b)) return false;
    final prefixA = _magazineNamePrefix(a.name);
    final prefixB = _magazineNamePrefix(b.name);
    return prefixA.isNotEmpty && prefixA == prefixB;
  }

  int _mergeAffinity(Product a, Product b) {
    var score = 0;
    if (_categorySortKey(a) == _categorySortKey(b)) score += 4;
    if (_samePriceAndPrefix(a, b)) score += 3;
    return score;
  }

  List<List<String>> _suggestMergeIdGroups() {
    final free = [
      for (final product in _visibleProducts)
        if (_mergeGroupFor(product.id) == null) product,
    ];
    final sorted = [...free]..sort((a, b) {
        final byCategory = _categorySortKey(a).compareTo(_categorySortKey(b));
        if (byCategory != 0) return byCategory;
        final byPrefix =
            _magazineNamePrefix(a.name).compareTo(_magazineNamePrefix(b.name));
        if (byPrefix != 0) return byPrefix;
        final byPrice =
            _roundedMagazinePrice(a).compareTo(_roundedMagazinePrice(b));
        if (byPrice != 0) return byPrice;
        return a.name.compareTo(b.name);
      });
    final groups = <List<Product>>[];
    final used = <String>{};

    void collect({required bool sameCategory}) {
      for (final seed in sorted) {
        if (used.contains(seed.id)) continue;
        final cluster = <Product>[seed];
        for (final other in sorted) {
          if (cluster.length >= 12) break;
          if (other.id == seed.id || used.contains(other.id)) continue;
          if (sameCategory &&
              _categorySortKey(other) != _categorySortKey(seed)) {
            continue;
          }
          if (!_samePriceAndPrefix(seed, other)) continue;
          cluster.add(other);
        }
        if (cluster.length >= 2) {
          groups.add(cluster);
          used.addAll(cluster.map((product) => product.id));
        }
      }
    }

    collect(sameCategory: true);
    collect(sameCategory: false);
    return [
      for (final group in groups) [for (final product in group) product.id],
    ];
  }

  List<Product> _currentPageSlotProducts() {
    final pages = _pages;
    if (pages.isEmpty) return const [];
    final index = _pageIndex.clamp(0, pages.length - 1);
    return _slotsForPage(index, pages[index]);
  }

  Future<void> _promptManualMerge() async {
    final selected = _selection.toList();
    if (selected.length >= 2) {
      _mergeProducts(selected);
      return;
    }
    final id = _selectedProductId;
    if (id == null) return;
    final existing = _mergeGroupFor(id);
    final base = existing == null ? <String>[id] : List<String>.from(existing);
    final room = 12 - base.length;
    final primary = _productById(base.first);
    final others = [
      for (final product in _currentPageSlotProducts())
        if (!base.contains(product.id)) product,
    ]..sort((a, b) {
        final scoreA = primary == null ? 0 : _mergeAffinity(primary, a);
        final scoreB = primary == null ? 0 : _mergeAffinity(primary, b);
        final byScore = scoreB.compareTo(scoreA);
        if (byScore != 0) return byScore;
        return a.name.compareTo(b.name);
      });
    if (room <= 0) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('دمج في كارت واحد'),
          content: const Text('الكارت وصل للحد الأقصى: 12 صنفاً.'),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('حسناً'),
            ),
          ],
        ),
      );
      return;
    }
    final chosen = <String>{};
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            final atMax = chosen.length >= room;
            return AlertDialog(
              title: const Text('دمج مع أصناف أخرى'),
              content: SizedBox(
                width: 460,
                child: others.isEmpty
                    ? const Text('لا توجد أصناف أخرى ظاهرة في هذه الصفحة.')
                    : SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              'يمكن دمج حتى 12 نوعاً في كارت واحد (متبقي $room).',
                              style:
                                  const TextStyle(fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 8),
                            for (final product in others)
                              CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                value: chosen.contains(product.id),
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                onChanged: !chosen.contains(product.id) && atMax
                                    ? null
                                    : (checked) => setLocal(() {
                                          if (checked == true) {
                                            chosen.add(product.id);
                                          } else {
                                            chosen.remove(product.id);
                                          }
                                        }),
                                title: Text(
                                  product.name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  '${_categorySortKey(product)} · ${_magazineOfferPrice(product).toStringAsFixed(2)}'
                                  '${primary != null && _mergeAffinity(primary, product) >= 3 ? ' · مشابه' : ''}',
                                ),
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
                  onPressed:
                      chosen.isEmpty ? null : () => Navigator.pop(ctx, true),
                  child: const Text('دمج في كارت واحد'),
                ),
              ],
            );
          },
        );
      },
    );
    if (saved != true || !mounted || chosen.isEmpty) return;
    _mergeProducts([...base, ...chosen]);
  }

  Future<void> _promptAutoMerge() async {
    final groups = _suggestMergeIdGroups();
    if (!mounted) return;
    if (groups.isEmpty) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('اقتراح دمج المتشابه تلقائياً'),
          content: const Text(
            'لا توجد مجموعات من 2 إلى 4 أصناف بنفس السعر التقريبي وبداية الاسم.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('حسناً'),
            ),
          ],
        ),
      );
      return;
    }
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('اقتراح دمج المتشابه تلقائياً'),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${groups.length} مجموعات جاهزة للدمج في كروت واحدة.',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 10),
                for (final ids in groups) ...[
                  Text(
                    [
                      for (final id in ids) _productById(id)?.name ?? id,
                    ].join(' / '),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 8),
                ],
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
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('دمج الكل'),
          ),
        ],
      ),
    );
    if (saved != true || !mounted) return;
    _pushHistory();
    final allIds = <String>[];
    setState(() {
      for (final ids in groups) {
        _applyMerge(ids);
        allIds.addAll(ids);
      }
      _clampPageIndex();
    });
    _ensureKeys();
    unawaited(_autoCutoutMergedIds(allIds));
  }

  Future<void> _promptMoveToPage() async {
    final id = _selectedProductId ??
        (_selectedIds.isEmpty ? null : _selectedIds.first);
    if (id == null) return;
    final pages = _pages;
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('نقل إلى صفحة أخرى'),
        children: [
          for (var i = 0; i < pages.length; i++)
            if (!pages[i].isCover)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, i),
                child: Text(
                  _programPageNameFor(pages, i) == null
                      ? 'صفحة ${i + 1}'
                      : 'صفحة ${i + 1} • ${_programPageNameFor(pages, i)}',
                ),
              ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    final ids = _selection.toList();
    if (ids.length <= 1) {
      _moveProductToPage(id, picked);
      return;
    }
    for (final itemId in ids) {
      _moveProductToPage(itemId, picked);
    }
  }

  Future<void> _openThemeMenu() async {
    final picked = await showDialog<PromoMagazineTheme>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('الثيم'),
        children: [
          for (final theme in PromoMagazineTheme.values)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, theme),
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
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                  if (theme == _theme)
                    const Icon(Icons.check_rounded, size: 18),
                ],
              ),
            ),
        ],
      ),
    );
    if (picked == null) return;
    await _selectTheme(picked);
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
    // Standard Safeer pages only — never used for brand-ad zone artwork.
    if (_brandConfig(_pageIndex).layout.isBrandAd) return;
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp'],
    );
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) return;
    final aspect = _clampHeaderAspect((await _readImageAspect(bytes)).$2);
    final page = _pageIndex;
    _pushHistory();
    setState(() {
      final current = _pageOverrides[page] ?? const PageCustomOverride();
      _pageOverrides[page] = current.copyWith(
        headerBytes: bytes,
        headerAspect: aspect,
      );
    });
  }

  Future<void> _pickPageFooter() async {
    if (_brandConfig(_pageIndex).layout.isBrandAd) return;
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp'],
    );
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) return;
    final aspect = _clampHeaderAspect((await _readImageAspect(bytes)).$2);
    final page = _pageIndex;
    _pushHistory();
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

  Future<List<Uint8List>> _captureAllPages({
    required bool forPdf,
    List<int>? indices,
  }) async {
    final out = <Uint8List>[];
    final list = indices ?? List<int>.generate(_keys.length, (i) => i);
    final total = list.length;
    final restoreViewer = _viewerOpen;
    if (restoreViewer) setState(() => _viewerOpen = false);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    try {
    for (var n = 0; n < total; n++) {
      final i = list[n];
      if (i < 0 || i >= _keys.length) continue;
      await _setProgress('جاري تجهيز صفحة ${n + 1} من $total...');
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
    } finally {
      if (restoreViewer && mounted) setState(() => _viewerOpen = true);
    }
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

  Future<void> _downloadPdf({List<int>? indices}) async {
    if (_keys.isEmpty) return;
    setState(() => _busy = true);
    try {
      final pages = await _captureAllPages(forPdf: true, indices: indices);
      await _setProgress('جاري تجميع ملف PDF...');
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final doc = pw.Document();
      final pageFormat = PdfPageFormat.a4;
      for (final bytes in pages) {
        final image = pw.MemoryImage(bytes);
        doc.addPage(
          pw.Page(
            pageFormat: pageFormat,
            margin: pw.EdgeInsets.zero,
            build: (_) => pw.SizedBox(
              width: pageFormat.width,
              height: pageFormat.height,
              child: pw.Image(image, fit: pw.BoxFit.fill),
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

  Future<pw.Document> _buildA4Document(List<Uint8List> pages) async {
    final doc = pw.Document();
    final pageFormat = PdfPageFormat.a4;
    for (final bytes in pages) {
      final image = pw.MemoryImage(bytes);
      doc.addPage(
        pw.Page(
          pageFormat: pageFormat,
          margin: pw.EdgeInsets.zero,
          build: (_) => pw.SizedBox(
            width: pageFormat.width,
            height: pageFormat.height,
            child: pw.Image(image, fit: pw.BoxFit.fill),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 16));
    }
    return doc;
  }

  Future<void> _printMagazine({List<int>? indices}) async {
    if (_keys.isEmpty) return;
    setState(() => _busy = true);
    try {
      await _setProgress('جاري تجهيز الصفحات للطباعة...');
      final pages = await _captureAllPages(forPdf: true, indices: indices);
      await _setProgress('جاري تجهيز الصفحات للطباعة...');
      final doc = await _buildA4Document(pages);
      final pdfBytes = await doc.save();
      if (!mounted) return;
      await Printing.layoutPdf(
        name: 'safeer-offers-magazine',
        onLayout: (_) async => Uint8List.fromList(pdfBytes),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          backgroundColor: AppColors.secondary,
          content: Text('تعذّر تجهيز الطباعة'),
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

  Future<void> _openThemeCustomizer() async {
    var draft = _themeCustom;
    final bannerCtrl = TextEditingController(
      text: draft.bannerText?.trim().isNotEmpty == true
          ? draft.bannerText!
          : _theme.headline,
    );
    final primaryHex = TextEditingController(
      text: _hexColor(draft.primary ?? _theme.primary),
    );
    final accentHex = TextEditingController(
      text: _hexColor(draft.accent ?? _theme.accent),
    );
    final result = await showDialog<Object>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            Widget imageSlot({
              required String label,
              required Uint8List? bytes,
              required VoidCallback onPick,
              required VoidCallback onRemove,
            }) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (bytes != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.memory(
                          bytes,
                          height: 72,
                          fit: BoxFit.contain,
                        ),
                      ),
                    ),
                  OutlinedButton.icon(
                    onPressed: onPick,
                    icon: const Icon(Icons.upload_rounded, size: 18),
                    label: Text(bytes == null ? label : 'تغيير $label'),
                  ),
                  if (bytes != null)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton(
                        onPressed: onRemove,
                        child: Text('إزالة $label'),
                      ),
                    ),
                ],
              );
            }

            Widget colorBlock({
              required String label,
              required Color? selected,
              required TextEditingController hexCtrl,
              required ValueChanged<Color> onPick,
            }) {
              final shown = selected ??
                  (label.contains('أساسي') ? _theme.primary : _theme.accent);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(label,
                      style: const TextStyle(fontWeight: FontWeight.w800)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final c in _studioSwatches)
                        GestureDetector(
                          onTap: () => onPick(c),
                          child: Container(
                            width: 26,
                            height: 26,
                            decoration: BoxDecoration(
                              color: c,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: shown.toARGB32() == c.toARGB32()
                                    ? Colors.black
                                    : const Color(0xFFE5E7EB),
                                width: 2,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    controller: hexCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Hex',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ],
              );
            }

            return AlertDialog(
              title: Text('تخصيص الثيم · ${_theme.label}'),
              content: SizedBox(
                width: 460,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      imageSlot(
                        label: 'صورة الهيدر',
                        bytes: draft.headerBytes,
                        onPick: () async {
                          final bytes = await _pickImageBytes();
                          if (bytes == null) return;
                          setLocal(
                              () => draft = draft.copyWith(headerBytes: bytes));
                        },
                        onRemove: () => setLocal(
                          () => draft = draft.copyWith(clearHeader: true),
                        ),
                      ),
                      const SizedBox(height: 8),
                      imageSlot(
                        label: 'صورة الفوتر',
                        bytes: draft.footerBytes,
                        onPick: () async {
                          final bytes = await _pickImageBytes();
                          if (bytes == null) return;
                          setLocal(
                              () => draft = draft.copyWith(footerBytes: bytes));
                        },
                        onRemove: () => setLocal(
                          () => draft = draft.copyWith(clearFooter: true),
                        ),
                      ),
                      const SizedBox(height: 12),
                      colorBlock(
                        label: 'اللون الأساسي',
                        selected: draft.primary,
                        hexCtrl: primaryHex,
                        onPick: (c) => setLocal(() {
                          draft = draft.copyWith(primary: c);
                          primaryHex.text = _hexColor(c);
                        }),
                      ),
                      const SizedBox(height: 12),
                      colorBlock(
                        label: 'لون التمييز',
                        selected: draft.accent,
                        hexCtrl: accentHex,
                        onPick: (c) => setLocal(() {
                          draft = draft.copyWith(accent: c);
                          accentHex.text = _hexColor(c);
                        }),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<PromoPageBackgroundStyle>(
                        value: draft.backgroundStyle,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'خلفية الصفحة',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: [
                          for (final style in PromoPageBackgroundStyle.values)
                            DropdownMenuItem(
                              value: style,
                              child: Text(style.label),
                            ),
                        ],
                        onChanged: (v) {
                          if (v == null) return;
                          setLocal(
                              () => draft = draft.copyWith(backgroundStyle: v));
                        },
                      ),
                      if (draft.backgroundStyle ==
                          PromoPageBackgroundStyle.customImage) ...[
                        const SizedBox(height: 8),
                        imageSlot(
                          label: 'صورة الخلفية',
                          bytes: draft.backgroundBytes,
                          onPick: () async {
                            final bytes = await _pickImageBytes();
                            if (bytes == null) return;
                            setLocal(() =>
                                draft = draft.copyWith(backgroundBytes: bytes));
                          },
                          onRemove: () => setLocal(
                            () => draft = draft.copyWith(clearBackground: true),
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      TextField(
                        controller: bannerCtrl,
                        decoration: const InputDecoration(
                          labelText: 'نص الشريط الافتراضي',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, 'reset'),
                  child: const Text('استعادة الافتراضي لهذا الثيم'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('إلغاء'),
                ),
                FilledButton(
                  onPressed: () {
                    final parsedPrimary =
                        _parseHexColor(primaryHex.text) ?? draft.primary;
                    final parsedAccent =
                        _parseHexColor(accentHex.text) ?? draft.accent;
                    final banner = bannerCtrl.text.trim();
                    final next = draft.copyWith(
                      primary: parsedPrimary,
                      clearPrimary: parsedPrimary == null ||
                          parsedPrimary.toARGB32() == _theme.primary.toARGB32(),
                      accent: parsedAccent,
                      clearAccent: parsedAccent == null ||
                          parsedAccent.toARGB32() == _theme.accent.toARGB32(),
                      bannerText: banner.isEmpty ? null : banner,
                      clearBanner: banner.isEmpty || banner == _theme.headline,
                    );
                    Navigator.pop(ctx, next);
                  },
                  child: const Text('حفظ'),
                ),
              ],
            );
          },
        );
      },
    );
    bannerCtrl.dispose();
    primaryHex.dispose();
    accentHex.dispose();
    if (!mounted || result == null) return;
    if (result == 'reset') {
      await PromoMagazineStudioStore.resetTheme(_theme.name);
      if (!mounted) return;
      setState(() => _themeCustom = const PromoThemeCustomization());
      return;
    }
    if (result is PromoThemeCustomization) {
      await PromoMagazineStudioStore.saveTheme(_theme.name, result);
      if (!mounted) return;
      setState(() => _themeCustom = result);
    }
  }

  Future<void> _editSelectedItem() async {
    final id = _selectedProductId;
    if (id == null) return;
    Product? product;
    for (final candidate in _orderedProducts) {
      if (candidate.id == id) {
        product = candidate;
        break;
      }
    }
    if (product == null) return;
    var draft = _itemOverrides[id] ?? const PromoItemOverride();
    final nameCtrl = TextEditingController(
      text: draft.displayName ?? product.name,
    );
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            return AlertDialog(
              title: const Text('تعديل بيانات الصنف في المجلة'),
              content: SizedBox(
                width: 440,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextField(
                        controller: nameCtrl,
                        decoration: const InputDecoration(
                          labelText: 'اسم العرض',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String?>(
                        value: promoItemRibbonPresets.contains(draft.ribbon)
                            ? draft.ribbon
                            : null,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'شريط الصنف',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: [
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text('بدون شريط'),
                          ),
                          for (final ribbon in promoItemRibbonPresets)
                            DropdownMenuItem<String?>(
                              value: ribbon,
                              child: Text(ribbon),
                            ),
                        ],
                        onChanged: (v) => setLocal(() {
                          draft = draft.copyWith(
                            ribbon: v,
                            clearRibbon: v == null,
                          );
                        }),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('إخفاء السعر القديم'),
                        value: draft.hideOldPrice,
                        onChanged: (v) => setLocal(
                          () => draft = draft.copyWith(hideOldPrice: v),
                        ),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('إخفاء شارة الخصم'),
                        value: draft.hideDiscountBadge,
                        onChanged: (v) => setLocal(
                          () => draft = draft.copyWith(hideDiscountBadge: v),
                        ),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('إخفاء وزن / العبوة'),
                        value: draft.hideWeightPill,
                        onChanged: (v) => setLocal(
                          () => draft = draft.copyWith(hideWeightPill: v),
                        ),
                      ),
                      if (draft.customImageBytes != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Image.memory(
                            draft.customImageBytes!,
                            height: 72,
                            fit: BoxFit.contain,
                          ),
                        ),
                      OutlinedButton.icon(
                        onPressed: () async {
                          final bytes = await _pickImageBytes();
                          if (bytes == null) return;
                          setLocal(() =>
                              draft = draft.copyWith(customImageBytes: bytes));
                        },
                        icon: const Icon(Icons.image_rounded, size: 18),
                        label: Text(
                          draft.customImageBytes == null
                              ? 'صورة مخصصة للصنف'
                              : 'تغيير الصورة المخصصة',
                        ),
                      ),
                      if (draft.customImageBytes != null)
                        TextButton(
                          onPressed: () => setLocal(
                            () => draft = draft.copyWith(clearImage: true),
                          ),
                          child: const Text('إزالة الصورة المخصصة'),
                        ),
                      Text(
                        'تكبير الصورة ${(draft.imageZoom).toStringAsFixed(2)}',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      Slider(
                        value: draft.imageZoom.clamp(0.75, 1.60),
                        min: 0.75,
                        max: 1.60,
                        divisions: 17,
                        onChanged: (v) => setLocal(
                          () => draft = draft.copyWith(imageZoom: v),
                        ),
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
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('حفظ'),
                ),
              ],
            );
          },
        );
      },
    );
    final name = nameCtrl.text.trim();
    nameCtrl.dispose();
    if (saved != true || !mounted) return;
    setState(() {
      _itemOverrides[id] = draft.copyWith(
        displayName: name.isEmpty ? null : name,
        clearName: name.isEmpty || name == product!.name,
      );
    });
  }

  void _setSelectedCardBg(Color? color, {bool clear = false}) {
    _patchSelection(
      (prev) => prev.copyWith(cardBgColor: color, clearCardBg: clear),
    );
  }

  void _applyCardBgToPage(Color color) {
    final slots = _currentPageSlotProducts();
    if (slots.isEmpty) return;
    _pushHistory();
    setState(() {
      for (final product in slots) {
        final prev = _itemOverrides[product.id] ?? const PromoItemOverride();
        _itemOverrides[product.id] = prev.copyWith(cardBgColor: color);
      }
    });
  }

  void _toggleSelectedPopOut() {
    final id = _selectedProductId;
    if (id == null && _selectedIds.isEmpty) return;
    final current = _itemOverrides[id ?? _selectedIds.first]?.isPoppedOut == true;
    _patchSelection((prev) => prev.copyWith(isPoppedOut: !current));
  }

  void _applyAlternatingPopOut() {
    final slots = _currentPageSlotProducts();
    if (slots.isEmpty) return;
    _pushHistory();
    setState(() {
      for (var i = 0; i < slots.length; i++) {
        final id = slots[i].id;
        final prev = _itemOverrides[id] ?? const PromoItemOverride();
        _itemOverrides[id] = prev.copyWith(isPoppedOut: i.isEven);
      }
    });
  }

  Future<void> _openCardColorPicker() async {
    final id = _selectedProductId;
    if (id == null) return;
    final initial =
        _itemOverrides[id]?.cardBgColor ?? const Color(0xFFFFFFFF);
    final picked = await showDialog<Color>(
      context: context,
      builder: (ctx) => _HsvColorPickerDialog(initial: initial),
    );
    if (picked == null || !mounted) return;
    _setSelectedCardBg(picked);
  }

  void _nudgeBrandPlacement(double dx, double dy) {
    final page = _pageIndex;
    final zoneId = _effectiveZone(page);
    final productId = _selectedProductId;
    if (zoneId == null || productId == null) return;
    final zone = _brandConfig(page).zone(zoneId);
    if (!zone.productIds.contains(productId)) return;
    PromoZoneItemPlacement? current;
    for (final placement in zone.placements) {
      if (placement.productId == productId) {
        current = placement;
        break;
      }
    }
    current ??= PromoZoneItemPlacement(productId: productId);
    _updatePlacement(
      page,
      zoneId,
      productId,
      (placement) => placement.copyWith(
        x: (placement.x + dx).clamp(0.0, 1.0),
        y: (placement.y + dy).clamp(0.0, 1.0),
      ),
      debounceHistory: false,
    );
  }

  void _nudgeBrandOverlay(String overlayId, double dx, double dy) {
    final page = _pageIndex;
    final zoneId = _effectiveZone(page);
    if (zoneId == null) return;
    _updateOverlay(
      page,
      zoneId,
      overlayId,
      (current) => current.copyWith(
        x: (current.x + dx).clamp(0.0, 1.0),
        y: (current.y + dy).clamp(0.0, 1.0),
      ),
    );
  }

  Widget _nudgePad({
    required VoidCallback onUp,
    required VoidCallback onDown,
    required VoidCallback onLeft,
    required VoidCallback onRight,
    VoidCallback? onUpFine,
    VoidCallback? onDownFine,
    VoidCallback? onLeftFine,
    VoidCallback? onRightFine,
  }) {
    Widget btn(IconData icon, VoidCallback? coarse, VoidCallback? fine) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: '5px',
            visualDensity: VisualDensity.compact,
            onPressed: coarse,
            icon: Icon(icon, size: 18),
          ),
          if (fine != null)
            TextButton(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                minimumSize: const Size(28, 22),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: fine,
              child: const Text('1', style: TextStyle(fontSize: 10)),
            ),
        ],
      );
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        btn(Icons.arrow_back, onLeft, onLeftFine),
        Column(
          children: [
            btn(Icons.arrow_upward, onUp, onUpFine),
            btn(Icons.arrow_downward, onDown, onDownFine),
          ],
        ),
        btn(Icons.arrow_forward, onRight, onRightFine),
      ],
    );
  }

  Widget _proportionsControls() {
    void apply(PromoStudioStyleSettings next) => _setStyle(next);

    Widget slider(String label, Widget control) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label,
              style:
                  const TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
          control,
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        slider(
          'حجم الكارت ${_style.cardScale.toStringAsFixed(2)}',
          Slider(
            value: _style.cardScale.clamp(0.65, 1.50),
            min: 0.65,
            max: 1.50,
            divisions: 17,
            onChanged: (v) => apply(_style.copyWith(cardScale: v)),
          ),
        ),
        slider(
          'حجم الصورة ${_style.imageScale.toStringAsFixed(2)}',
          Slider(
            value: _style.imageScale.clamp(0.75, 1.30),
            min: 0.75,
            max: 1.30,
            divisions: 11,
            onChanged: (v) => apply(_style.copyWith(imageScale: v)),
          ),
        ),
        slider(
          'حجم الاسم ${_style.nameFontSize.toStringAsFixed(0)}',
          Slider(
            value: _style.nameFontSize.clamp(11, 20),
            min: 11,
            max: 20,
            divisions: 9,
            onChanged: (v) => apply(_style.copyWith(nameFontSize: v)),
          ),
        ),
        slider(
          'حجم شارة السعر ${_style.priceBadgeScale.toStringAsFixed(2)}',
          Slider(
            value: _style.priceBadgeScale.clamp(0.80, 1.30),
            min: 0.80,
            max: 1.30,
            divisions: 10,
            onChanged: (v) => apply(_style.copyWith(priceBadgeScale: v)),
          ),
        ),
        const SizedBox(height: 8),
        const Text('تصميم شارة السعر',
            style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final badge in PromoPriceBadgeStyle.values)
              ChoiceChip(
                label: Text(badge.label, style: const TextStyle(fontSize: 11)),
                selected: _style.priceBadgeStyle == badge,
                onSelected: (_) => apply(
                  _style.copyWith(priceBadgeStyle: badge),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        const Text('زينة موسمية على شارة السعر',
            style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final decor in PromoSeasonalBadgeDecor.values)
              ChoiceChip(
                label: Text(decor.label, style: const TextStyle(fontSize: 11)),
                selected: _style.seasonalDecor == decor,
                onSelected: (_) => apply(
                  _style.copyWith(seasonalDecor: decor),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        const Text('موضع شارة السعر',
            style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final position in PromoPriceBadgePosition.values)
              ChoiceChip(
                label: Text(position.label),
                selected: _style.priceBadgePosition == position,
                onSelected: (_) => apply(
                  _style.copyWith(priceBadgePosition: position),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildItemTools() {
    final id = _selectedProductId ??
        (_selectedIds.isEmpty ? null : _selectedIds.first);
    if (id == null) return const SizedBox.shrink();
    final count = _selection.length;
    final override = _itemOverrides[id];
    final hero = override?.hero ?? false;
    final mergedCount = _mergeGroupFor(id)?.length ?? 0;
    final merged = mergedCount > 1;
    final cardBg = override?.cardBgColor;
    final popped = override?.isPoppedOut == true;
    final page = _pageIndex;
    final zoneId = _effectiveZone(page);
    final zone = zoneId == null ? null : _brandConfig(page).zone(zoneId);
    final inFreeZone = zone != null &&
        zone.placementMode == PromoZonePlacementMode.freeDrag &&
        zone.productIds.contains(id);
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 4, 2, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  count >= 2 ? 'أدوات الأصناف المحددة ($count)' : 'أدوات الصنف',
                  style: const TextStyle(fontWeight: FontWeight.w900),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: _clearSelection,
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            ],
          ),
          Wrap(
            spacing: 4,
            children: [
              TextButton(
                onPressed: _selectAllOnPage,
                child: const Text('تحديد الكل في الصفحة'),
              ),
              TextButton(
                onPressed: _clearSelection,
                child: const Text('إلغاء التحديد'),
              ),
            ],
          ),
          Text(
            'حجم الكارت ${(override?.cardScale ?? _style.cardScale).toStringAsFixed(2)}',
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
          ),
          Slider(
            value: (override?.cardScale ?? _style.cardScale).clamp(0.65, 1.50),
            min: 0.65,
            max: 1.50,
            divisions: 17,
            onChanged: (v) => _patchSelection(
              (prev) => prev.copyWith(cardScale: v),
            ),
          ),
          Text(
            'حجم الصورة ${(override?.imageZoom ?? 1).toStringAsFixed(2)}',
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
          ),
          Slider(
            value: (override?.imageZoom ?? 1).clamp(0.6, 1.8),
            min: 0.6,
            max: 1.8,
            divisions: 12,
            onChanged: (v) => _patchSelection(
              (prev) => prev.copyWith(imageZoom: v),
            ),
          ),
          const Text('تصميم شارة السعر',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final badge in PromoPriceBadgeStyle.values)
                ChoiceChip(
                  label: Text(badge.label, style: const TextStyle(fontSize: 11)),
                  selected: (override?.priceBadgeStyle ?? _style.priceBadgeStyle) ==
                      badge,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => _patchSelection(
                    (prev) => prev.copyWith(priceBadgeStyle: badge),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              const Expanded(
                child: Text(
                  'زينة موسمية على شارة السعر',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
                ),
              ),
              if (override?.seasonalDecor != null)
                TextButton(
                  onPressed: () => _patchSelection(
                    (prev) => prev.copyWith(clearSeasonalDecor: true),
                  ),
                  child: const Text('افتراضي'),
                ),
            ],
          ),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final decor in PromoSeasonalBadgeDecor.values)
                ChoiceChip(
                  label: Text(decor.label, style: const TextStyle(fontSize: 11)),
                  selected: (override?.seasonalDecor ?? _style.seasonalDecor) ==
                      decor,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => _patchSelection(
                    (prev) => prev.copyWith(seasonalDecor: decor),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          const Text('موضع شارة السعر',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final position in PromoPriceBadgePosition.values)
                ChoiceChip(
                  label: Text(position.label,
                      style: const TextStyle(fontSize: 11)),
                  selected: (override?.priceBadgePosition ??
                          _style.priceBadgePosition) ==
                      position,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) => _patchSelection(
                    (prev) => prev.copyWith(priceBadgePosition: position),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          const Text('HOT PRICE',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12)),
          Wrap(
            spacing: 4,
            children: [
              ChoiceChip(
                label: const Text('تلقائي'),
                selected: override?.hotPrice == null,
                onSelected: (_) => _patchSelection(
                  (prev) => prev.copyWith(clearHotPrice: true),
                ),
              ),
              ChoiceChip(
                label: const Text('إظهار'),
                selected: override?.hotPrice == true,
                onSelected: (_) => _patchSelection(
                  (prev) => prev.copyWith(hotPrice: true),
                ),
              ),
              ChoiceChip(
                label: const Text('إخفاء'),
                selected: override?.hotPrice == false,
                onSelected: (_) => _patchSelection(
                  (prev) => prev.copyWith(hotPrice: false),
                ),
              ),
            ],
          ),
          if (count >= 2)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'التعديل يطبَّق على $count أصناف معاً',
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 12,
                  color: Color(0xFF1D4ED8),
                ),
              ),
            ),
          if (merged)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                'كارت مدمج · $mergedCount أنواع',
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 12,
                ),
              ),
            ),
          if (_swapMode)
            const Padding(
              padding: EdgeInsets.only(bottom: 4),
              child: Text(
                'اضغط على صنف آخر لتبديل الأماكن',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: Color(0xFFB45309),
                ),
              ),
            ),
          Text(
            'لون خلفية الكارت',
            style: TextStyle(
              fontWeight: FontWeight.w900,
              color: context.palette.muted,
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final swatch in promoCardColorSwatches)
                Tooltip(
                  message: swatch.$1,
                  child: InkWell(
                    onTap: () => _setSelectedCardBg(Color(swatch.$2)),
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: Color(swatch.$2),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: cardBg?.toARGB32() == swatch.$2
                              ? const Color(0xFF2563EB)
                              : Colors.black26,
                          width: cardBg?.toARGB32() == swatch.$2 ? 2.5 : 1,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              OutlinedButton.icon(
                onPressed: () => unawaited(_openCardColorPicker()),
                icon: const Icon(Icons.gradient_rounded, size: 16),
                label: const Text('مربع الألوان المتدرج'),
              ),
              if (cardBg != null) ...[
                TextButton(
                  onPressed: () => _setSelectedCardBg(null, clear: true),
                  child: const Text('إعادة أبيض'),
                ),
                TextButton(
                  onPressed: () => _applyCardBgToPage(cardBg),
                  child: const Text('تطبيق اللون على كل كروت الصفحة'),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text(
              'تضخيم وبروز الكارت (3D Pop-Out)',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
            ),
            value: popped,
            onChanged: (_) => _toggleSelectedPopOut(),
          ),
          OutlinedButton.icon(
            onPressed: _applyAlternatingPopOut,
            icon: const Icon(Icons.view_week_rounded, size: 16),
            label: const Text('نمط تبادلي 3D (كارت بارز / كارت عادي)'),
          ),
          if (inFreeZone) ...[
            const SizedBox(height: 8),
            const Text(
              'تحريك دقيق',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
            ),
            _nudgePad(
              onUp: () => _nudgeBrandPlacement(0, -5 / _pageH),
              onDown: () => _nudgeBrandPlacement(0, 5 / _pageH),
              onLeft: () => _nudgeBrandPlacement(-5 / _pageW, 0),
              onRight: () => _nudgeBrandPlacement(5 / _pageW, 0),
              onUpFine: () => _nudgeBrandPlacement(0, -1 / _pageH),
              onDownFine: () => _nudgeBrandPlacement(0, 1 / _pageH),
              onLeftFine: () => _nudgeBrandPlacement(-1 / _pageW, 0),
              onRightFine: () => _nudgeBrandPlacement(1 / _pageW, 0),
            ),
          ],
          Wrap(
            spacing: 4,
            runSpacing: 0,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton.icon(
                onPressed: () => setState(() => _swapMode = true),
                icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                label: const Text('تبديل مكان الصنف'),
              ),
              TextButton(
                onPressed: () => _nudgeSelected(-1),
                child: const Text('تقديم ◀'),
              ),
              TextButton(
                onPressed: () => _nudgeSelected(1),
                child: const Text('تأخير ▶'),
              ),
              TextButton(
                onPressed: () => unawaited(_promptMoveToPage()),
                child: Text(count >= 2
                    ? 'نقل الأصناف المحددة إلى صفحة أخرى'
                    : 'نقل إلى صفحة أخرى'),
              ),
              TextButton(
                onPressed: _toggleSelectedHero,
                child: Text(hero ? 'تصغير الصنف' : 'تكبير الصنف'),
              ),
              TextButton(
                onPressed: () => unawaited(_editSelectedItem()),
                child: const Text('تعديل بيانات الصنف في المجلة'),
              ),
              TextButton.icon(
                onPressed: () => unawaited(_promptManualMerge()),
                icon: const Icon(Icons.call_merge_rounded, size: 18),
                label: Text(count >= 2
                    ? 'دمج الأصناف المحددة في كارت واحد'
                    : 'دمج مع أصناف أخرى'),
              ),
              TextButton.icon(
                onPressed: () => unawaited(_promptAutoMerge()),
                icon: const Icon(Icons.auto_awesome_rounded, size: 18),
                label: const Text('اقتراح دمج المتشابه تلقائياً'),
              ),
              if (merged)
                TextButton.icon(
                  onPressed: () => _unmerge(id),
                  icon: const Icon(Icons.call_split_rounded, size: 18),
                  label: const Text('فك الدمج'),
                ),
              TextButton(
                onPressed: _excludeSelected,
                child: const Text('استبعاد من المجلة'),
              ),
            ],
          ),
        ],
      ),
    );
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
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: _canShiftPage(page, -1)
                                  ? () {
                                      Navigator.pop(ctx, false);
                                      _shiftPage(-1);
                                    }
                                  : null,
                              child: const Text('تقديم الصفحة'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton(
                              onPressed: _canShiftPage(page, 1)
                                  ? () {
                                      Navigator.pop(ctx, false);
                                      _shiftPage(1);
                                    }
                                  : null,
                              child: const Text('تأخير الصفحة'),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            onPressed: () {
                              Navigator.pop(ctx, false);
                              _duplicateCurrentPage();
                            },
                            icon: const Icon(Icons.copy_all_rounded, size: 18),
                            label: const Text('تكرار الصفحة'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () {
                              Navigator.pop(ctx, false);
                              _insertBlankPromoPage();
                            },
                            icon: const Icon(Icons.note_add_rounded, size: 18),
                            label: const Text('إدراج صفحة ترويجية'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () {
                              final pagesNow = _pages;
                              final cur = pagesNow.isEmpty
                                  ? null
                                  : pagesNow[
                                      page.clamp(0, pagesNow.length - 1)];
                              final canDelete = cur != null &&
                                  (cur.isPromoBlank || cur.products.isEmpty) &&
                                  !cur.isCover;
                              if (!canDelete) return;
                              Navigator.pop(ctx, false);
                              _deleteCurrentEmptyPage();
                            },
                            icon: const Icon(Icons.delete_outline_rounded,
                                size: 18),
                            label: const Text('حذف الصفحة الفارغة'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<PromoFlyerLayout?>(
                        value: draft.layout,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'تخطيط هذه الصفحة',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: [
                          const DropdownMenuItem<PromoFlyerLayout?>(
                            value: null,
                            child: Text('نفس التخطيط العام'),
                          ),
                          for (final layout in PromoFlyerLayout.values)
                            DropdownMenuItem<PromoFlyerLayout?>(
                              value: layout,
                              child: Text(
                                layout.label,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (v) => setLocal(() {
                          draft = draft.copyWith(
                            layout: v,
                            clearLayout: v == null,
                          );
                        }),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<PromoPageSticker>(
                        value: draft.sticker,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'ملصق الصفحة',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: [
                          for (final sticker in PromoPageSticker.values)
                            DropdownMenuItem(
                              value: sticker,
                              child: Text(
                                sticker.label,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (v) {
                          if (v == null) return;
                          setLocal(() => draft = draft.copyWith(sticker: v));
                        },
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'لون شارة القسم',
                        style: TextStyle(fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final c in _studioSwatches)
                            GestureDetector(
                              onTap: () => setLocal(() {
                                draft = draft.copyWith(sectionPillColor: c);
                              }),
                              child: Container(
                                width: 24,
                                height: 24,
                                decoration: BoxDecoration(
                                  color: c,
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: draft.sectionPillColor?.toARGB32() ==
                                            c.toARGB32()
                                        ? Colors.black
                                        : const Color(0xFFE5E7EB),
                                    width: 2,
                                  ),
                                ),
                              ),
                            ),
                          TextButton(
                            onPressed: () => setLocal(() {
                              draft = draft.copyWith(clearPillColor: true);
                            }),
                            child: const Text('الافتراضي'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<PromoGridGap?>(
                        value: draft.gridGap,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'تباعد الشبكة',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: [
                          const DropdownMenuItem<PromoGridGap?>(
                            value: null,
                            child: Text('التباعد العام'),
                          ),
                          for (final gap in PromoGridGap.values)
                            DropdownMenuItem<PromoGridGap?>(
                              value: gap,
                              child: Text(gap.label),
                            ),
                        ],
                        onChanged: (v) => setLocal(() {
                          draft = draft.copyWith(
                            gridGap: v,
                            clearGridGap: v == null,
                          );
                        }),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<PromoPriceBadgeStyle?>(
                        value: draft.priceBadgeStyle,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'شكل شارة السعر',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: [
                          const DropdownMenuItem<PromoPriceBadgeStyle?>(
                            value: null,
                            child: Text('الشارة العامة'),
                          ),
                          for (final badge in PromoPriceBadgeStyle.values)
                            DropdownMenuItem<PromoPriceBadgeStyle?>(
                              value: badge,
                              child: Text(badge.label),
                            ),
                        ],
                        onChanged: (v) => setLocal(() {
                          draft = draft.copyWith(
                            priceBadgeStyle: v,
                            clearPriceBadgeStyle: v == null,
                          );
                        }),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'حجم الصورة ${((draft.imageScale ?? _style.imageScale)).toStringAsFixed(2)}',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      Slider(
                        value: (draft.imageScale ?? _style.imageScale)
                            .clamp(0.75, 1.30),
                        min: 0.75,
                        max: 1.30,
                        divisions: 11,
                        onChanged: (v) => setLocal(
                          () => draft = draft.copyWith(imageScale: v),
                        ),
                      ),
                      Text(
                        'حجم الاسم ${((draft.nameFontSize ?? _style.nameFontSize)).toStringAsFixed(0)}',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      Slider(
                        value: (draft.nameFontSize ?? _style.nameFontSize)
                            .clamp(11, 20),
                        min: 11,
                        max: 20,
                        divisions: 9,
                        onChanged: (v) => setLocal(
                          () => draft = draft.copyWith(nameFontSize: v),
                        ),
                      ),
                      Text(
                        'حجم شارة السعر ${((draft.priceBadgeScale ?? _style.priceBadgeScale)).toStringAsFixed(2)}',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      Slider(
                        value: (draft.priceBadgeScale ?? _style.priceBadgeScale)
                            .clamp(0.80, 1.30),
                        min: 0.80,
                        max: 1.30,
                        divisions: 10,
                        onChanged: (v) => setLocal(
                          () => draft = draft.copyWith(priceBadgeScale: v),
                        ),
                      ),
                      TextButton(
                        onPressed: () => setLocal(() {
                          draft = draft.copyWith(
                            clearImageScale: true,
                            clearNameFontSize: true,
                            clearPriceBadgeScale: true,
                            clearGridGap: true,
                            clearPriceBadgeStyle: true,
                          );
                        }),
                        child: const Text('استخدام الأحجام العامة'),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: () async {
                          Navigator.pop(ctx, false);
                          await _pickPageHeader();
                          if (mounted)
                            unawaited(_openPageCustomizeDialog(page));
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
                          if (mounted)
                            unawaited(_openPageCustomizeDialog(page));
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
      if (o.isBlank) _pageOverrides.remove(page);
    });
  }

  Widget _wrapCanvas(Widget canvas) {
    if (_canvasZoom == _CanvasZoom.fit) {
      return Center(
        child: AspectRatio(
          aspectRatio: _pageW / _pageH,
          child: FittedBox(
            fit: BoxFit.contain,
            child: canvas,
          ),
        ),
      );
    }
    final scale = _canvasZoom.scale;
    return ValueListenableBuilder<bool>(
      valueListenable: _canvasPanLock,
      builder: (context, locked, _) {
        return InteractiveViewer(
          constrained: false,
          scaleEnabled: false,
          panEnabled: !locked,
          alignment: Alignment.center,
          boundaryMargin: const EdgeInsets.all(120),
          minScale: 1,
          maxScale: 1,
          child: SizedBox(
            width: _pageW * scale,
            height: _pageH * scale,
            child: FittedBox(
              fit: BoxFit.fill,
              child: canvas,
            ),
          ),
        );
      },
    );
  }

  Widget _pageToolTile({
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
    Key? tileKey,
  }) {
    final enabled = onPressed != null;
    return Opacity(
      opacity: enabled ? 1 : 0.38,
      child: Material(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          key: tileKey,
          borderRadius: BorderRadius.circular(12),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 22),
                const SizedBox(height: 4),
                Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    height: 1.15,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  bool _canDeleteCurrentPage() {
    final pages = _pages;
    if (pages.isEmpty) return false;
    final index = _pageIndex.clamp(0, pages.length - 1);
    final autoCount = pages.length - _extraPages.length;
    if (index < autoCount) return false;
    final extraIndex = index - autoCount;
    if (extraIndex < 0 || extraIndex >= _extraPages.length) return false;
    final extra = _extraPages[extraIndex];
    return extra.isPromoBlank || extra.products.isEmpty;
  }

  List<Widget> _brandLayoutPicker(int page) {
    final current = _brandConfig(page).layout;
    return [
      DropdownButtonFormField<PromoBrandPageLayout>(
        value: current,
        isExpanded: true,
        decoration: const InputDecoration(
          labelText: 'نوع وتقسيم الصفحة',
          border: OutlineInputBorder(),
          isDense: true,
          contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        ),
        items: [
          for (final layout in PromoBrandPageLayout.values)
            DropdownMenuItem(
              value: layout,
              child: Row(
                children: [
                  _BrandLayoutThumb(
                    layout: layout,
                    selected: layout == current,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      layout.label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        height: 1.2,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
        onChanged: (layout) {
          if (layout == null) return;
          _setBrandLayout(page, layout);
        },
      ),
      const SizedBox(height: 10),
      Text(
        'ملاءمة الهيدر/الفوتر',
        style: TextStyle(
          fontWeight: FontWeight.w800,
          color: context.palette.muted,
          fontSize: 12,
        ),
      ),
      const SizedBox(height: 6),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final fit in PromoBleedFit.values)
            ChoiceChip(
              label: Text(fit.label, style: const TextStyle(fontSize: 11)),
              selected: _style.bleedFit == fit,
              visualDensity: VisualDensity.compact,
              onSelected: (_) => _setStyle(_style.copyWith(bleedFit: fit)),
            ),
        ],
      ),
      const SizedBox(height: 8),
    ];
  }

  List<Widget> _brandZoneControls(int page) {
    final palette = context.palette;
    final config = _brandConfig(page);
    final ids = zonesForLayout(config.layout);
    final zoneId = _effectiveZone(page);
    if (zoneId == null || ids.isEmpty) return const [];
    final zone = config.zone(zoneId);
    final selectedId = _selectedProductId;
    final selectedInZone =
        selectedId != null && zone.productIds.contains(selectedId);
    PromoZoneItemPlacement? selectedPlacement;
    if (selectedInZone) {
      for (final placement in zone.placements) {
        if (placement.productId == selectedId) {
          selectedPlacement = placement;
          break;
        }
      }
      selectedPlacement ??= PromoZoneItemPlacement(productId: selectedId);
    }
    return [
      if (_brandBusy) const LinearProgressIndicator(),
      Text(
        'مناطق الصفحة',
        style: TextStyle(
          fontWeight: FontWeight.w900,
          color: palette.muted,
          fontSize: 12,
        ),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final id in ids)
            ChoiceChip(
              label: Text(id.labelAr, style: const TextStyle(fontSize: 11)),
              selected: zoneId == id,
              visualDensity: VisualDensity.compact,
              onSelected: (_) => setState(() => _selectedZoneId = id),
            ),
        ],
      ),
      const SizedBox(height: 10),
      Text(
        '${zoneId.labelAr} · ${zone.productIds.length} صنف',
        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
      ),
      const SizedBox(height: 8),
      _ZoneTextField(
        key: ValueKey('brand-name-$page-${zoneId.name}'),
        value: zone.brandName,
        label: 'اسم الشركة',
        onChanged: (value) => _updateZone(
          page,
          zoneId,
          (current) => current.copyWith(brandName: value),
        ),
      ),
      const SizedBox(height: 8),
      if (zone.backgroundBytes != null) ...[
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            height: 72,
            width: double.infinity,
            child: Image.memory(
              zone.backgroundBytes!,
              fit: BoxFit.cover,
              gaplessPlayback: true,
            ),
          ),
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: () => _updateZone(
              page,
              zoneId,
              (current) => current.copyWith(clearBackground: true),
            ),
            icon: const Icon(Icons.delete_outline, size: 16),
            label: const Text('إزالة التصميم'),
          ),
        ),
      ],
      SizedBox(
        width: double.infinity,
        child: FilledButton.tonalIcon(
          onPressed: () => unawaited(_pickZoneBackground(page, zoneId)),
          icon: const Icon(Icons.landscape_outlined, size: 18),
          label: const Text('رفع تصميم الشركة'),
        ),
      ),
      const SizedBox(height: 8),
      Text(
        'ملاءمة الخلفية',
        style: TextStyle(
          fontWeight: FontWeight.w800,
          color: palette.muted,
          fontSize: 12,
        ),
      ),
      const SizedBox(height: 6),
      Wrap(
        spacing: 6,
        children: [
          for (final fit in PromoZoneBgFit.values)
            ChoiceChip(
              label: Text(fit.label),
              selected: zone.bgFit == fit,
              visualDensity: VisualDensity.compact,
              onSelected: (_) => _updateZone(
                page,
                zoneId,
                (current) => current.copyWith(bgFit: fit),
              ),
            ),
        ],
      ),
      Text(
        'تكبير الخلفية ${(zone.bgScale * 100).round()}%',
        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
      ),
      Slider(
        value: zone.bgScale.clamp(0.8, 1.6),
        min: 0.8,
        max: 1.6,
        divisions: 16,
        onChanged: (value) => _updateZone(
          page,
          zoneId,
          (current) => current.copyWith(bgScale: value),
        ),
      ),
      const Text(
        'إزاحة أفقية',
        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
      ),
      Slider(
        value: zone.bgOffsetX.clamp(-0.4, 0.4),
        min: -0.4,
        max: 0.4,
        divisions: 16,
        onChanged: (value) => _updateZone(
          page,
          zoneId,
          (current) => current.copyWith(bgOffsetX: value),
        ),
      ),
      const Text(
        'إزاحة رأسية',
        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
      ),
      Slider(
        value: zone.bgOffsetY.clamp(-0.4, 0.4),
        min: -0.4,
        max: 0.4,
        divisions: 16,
        onChanged: (value) => _updateZone(
          page,
          zoneId,
          (current) => current.copyWith(bgOffsetY: value),
        ),
      ),
      Text(
        'طريقة عرض الصنف',
        style: TextStyle(
          fontWeight: FontWeight.w800,
          color: palette.muted,
          fontSize: 12,
        ),
      ),
      const SizedBox(height: 6),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final mode in PromoZoneProductMode.values)
            ChoiceChip(
              label: Text(mode.label, style: const TextStyle(fontSize: 11)),
              selected: zone.productMode == mode,
              visualDensity: VisualDensity.compact,
              onSelected: (_) => _updateZone(page, zoneId, (current) {
                return current.copyWith(
                  productMode: mode,
                  placements: [
                    for (final placement in current.placements)
                      placement.copyWith(
                        cutout: mode == PromoZoneProductMode.cutout,
                      ),
                  ],
                );
              }),
            ),
        ],
      ),
      const SizedBox(height: 8),
      Text(
        'ترتيب الأصناف',
        style: TextStyle(
          fontWeight: FontWeight.w800,
          color: palette.muted,
          fontSize: 12,
        ),
      ),
      const SizedBox(height: 6),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final mode in PromoZonePlacementMode.values)
            ChoiceChip(
              label: Text(mode.label, style: const TextStyle(fontSize: 11)),
              selected: zone.placementMode == mode,
              visualDensity: VisualDensity.compact,
              onSelected: (_) => _updateZone(page, zoneId, (current) {
                return current.copyWith(
                  placementMode: mode,
                  placements: _placementsForIds(current),
                );
              }),
            ),
        ],
      ),
      Text(
        'أعمدة الشبكة ${zone.columns}',
        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
      ),
      Slider(
        value: zone.columns.clamp(1, 5).toDouble(),
        min: 1,
        max: 5,
        divisions: 4,
        label: '${zone.columns}',
        onChanged: (value) => _updateZone(
          page,
          zoneId,
          (current) => current.copyWith(columns: value.round()),
        ),
      ),
      Text(
        'حجم الأصناف ${(zone.itemScale * 100).round()}%',
        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
      ),
      Slider(
        value: zone.itemScale.clamp(0.6, 1.5),
        min: 0.6,
        max: 1.5,
        divisions: 18,
        onChanged: (value) => _updateZone(
          page,
          zoneId,
          (current) => current.copyWith(itemScale: value),
        ),
      ),
      SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: () => unawaited(_pickZoneProducts(page, zoneId)),
          icon: const Icon(Icons.playlist_add_rounded, size: 18),
          label: const Text('إضافة أصناف للمنطقة'),
        ),
      ),
      const SizedBox(height: 6),
      SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: ids.length < 2
              ? null
              : () => unawaited(_promptSwapZone(page, zoneId)),
          icon: const Icon(Icons.swap_horiz_rounded, size: 18),
          label: const Text('تبديل مع منطقة أخرى'),
        ),
      ),
      const SizedBox(height: 6),
      SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed:
              _brandBusy ? null : () => unawaited(_cutoutZone(page, zoneId)),
          icon: _brandBusy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.auto_fix_high_rounded, size: 18),
          label: const Text(
            'تفريغ الخلفية البيضاء تلقائياً',
            textAlign: TextAlign.center,
          ),
        ),
      ),
      const SizedBox(height: 4),
      Text(
        selectedInZone
            ? 'سيتم تفريغ الصنف المحدد فقط'
            : 'سيتم تفريغ كل أصناف المنطقة',
        style: TextStyle(
            color: palette.muted, fontSize: 11, fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 6),
      SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: () => _addZoneOverlay(page, zoneId),
          icon: const Icon(Icons.sell_outlined, size: 18),
          label: const Text('إضافة سعر أو نص حر'),
        ),
      ),
      if (zone.overlays.isNotEmpty) ...[
        const SizedBox(height: 8),
        for (final overlay in zone.overlays) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  'نص حر',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: palette.muted,
                    fontSize: 12,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'حذف',
                visualDensity: VisualDensity.compact,
                onPressed: () => _updateZone(page, zoneId, (current) {
                  return current.copyWith(
                    overlays: [
                      for (final item in current.overlays)
                        if (item.id != overlay.id) item,
                    ],
                  );
                }),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            ],
          ),
          _ZoneTextField(
            key: ValueKey('ov-title-$page-${zoneId.name}-${overlay.id}'),
            value: overlay.title,
            label: 'النص',
            onChanged: (value) => _updateOverlay(
              page,
              zoneId,
              overlay.id,
              (current) => current.copyWith(title: value),
            ),
          ),
          const SizedBox(height: 6),
          _ZoneTextField(
            key: ValueKey('ov-price-$page-${zoneId.name}-${overlay.id}'),
            value: overlay.priceText,
            label: 'السعر',
            onChanged: (value) => _updateOverlay(
              page,
              zoneId,
              overlay.id,
              (current) => current.copyWith(priceText: value),
            ),
          ),
          const SizedBox(height: 6),
          _ZoneTextField(
            key: ValueKey('ov-old-$page-${zoneId.name}-${overlay.id}'),
            value: overlay.oldPriceText,
            label: 'السعر قبل الخصم',
            onChanged: (value) => _updateOverlay(
              page,
              zoneId,
              overlay.id,
              (current) => current.copyWith(oldPriceText: value),
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'تحريك الشارة',
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
          ),
          _nudgePad(
            onUp: () =>
                _nudgeBrandOverlay(overlay.id, 0, -5 / _pageH),
            onDown: () =>
                _nudgeBrandOverlay(overlay.id, 0, 5 / _pageH),
            onLeft: () =>
                _nudgeBrandOverlay(overlay.id, -5 / _pageW, 0),
            onRight: () =>
                _nudgeBrandOverlay(overlay.id, 5 / _pageW, 0),
            onUpFine: () =>
                _nudgeBrandOverlay(overlay.id, 0, -1 / _pageH),
            onDownFine: () =>
                _nudgeBrandOverlay(overlay.id, 0, 1 / _pageH),
            onLeftFine: () =>
                _nudgeBrandOverlay(overlay.id, -1 / _pageW, 0),
            onRightFine: () =>
                _nudgeBrandOverlay(overlay.id, 1 / _pageW, 0),
          ),
          const SizedBox(height: 8),
        ],
      ],
      if (selectedPlacement != null &&
          zone.productMode == PromoZoneProductMode.cutout) ...[
        const SizedBox(height: 4),
        Text(
          'شارة الصنف المحدد',
          style: TextStyle(
            fontWeight: FontWeight.w800,
            color: palette.muted,
            fontSize: 12,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final shape in PromoFloatingBadgeShape.values)
              ChoiceChip(
                label: Text(shape.label, style: const TextStyle(fontSize: 11)),
                selected: selectedPlacement.badgeShape == shape,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => _updatePlacement(
                  page,
                  zoneId,
                  selectedId!,
                  (current) => current.copyWith(badgeShape: shape),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final side in PromoFloatingBadgeSide.values)
              ChoiceChip(
                label: Text(side.label, style: const TextStyle(fontSize: 11)),
                selected: selectedPlacement.badgeSide == side,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => _updatePlacement(
                  page,
                  zoneId,
                  selectedId!,
                  (current) => current.copyWith(badgeSide: side),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        const Text(
          'لون الشارة',
          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
        ),
        const SizedBox(height: 4),
        _brandColorDots(
          selected: selectedPlacement.badgeColor,
          onPick: (color) => _updatePlacement(
            page,
            zoneId,
            selectedId!,
            (current) => current.copyWith(badgeColor: color),
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          'لون النص',
          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
        ),
        const SizedBox(height: 4),
        _brandColorDots(
          selected: selectedPlacement.textColor,
          onPick: (color) => _updatePlacement(
            page,
            zoneId,
            selectedId!,
            (current) => current.copyWith(textColor: color),
          ),
        ),
      ],
      const SizedBox(height: 8),
    ];
  }

  Widget _brandColorDots({
    required Color? selected,
    required ValueChanged<Color> onPick,
  }) {
    const colors = <Color>[
      Color(0xFFD32F2F),
      Color(0xFF0B3D6E),
      Color(0xFFF59E0B),
      Color(0xFF111827),
      Colors.white,
    ];
    return Wrap(
      spacing: 6,
      children: [
        for (final color in colors)
          GestureDetector(
            onTap: () => onPick(color),
            child: Container(
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected?.toARGB32() == color.toARGB32()
                      ? AppColors.primary
                      : const Color(0xFFCBD5E1),
                  width: selected?.toARGB32() == color.toARGB32() ? 2 : 1,
                ),
              ),
            ),
          ),
      ],
    );
  }

  List<PromoZoneItemPlacement> _placementsForIds(PromoBrandZoneConfig zone) {
    final byId = {
      for (final placement in zone.placements) placement.productId: placement
    };
    final cols = zone.columns.clamp(1, 5);
    final rows = (zone.productIds.length / cols).ceil().clamp(1, 99);
    return [
      for (var i = 0; i < zone.productIds.length; i++)
        byId[zone.productIds[i]] ??
            PromoZoneItemPlacement(
              productId: zone.productIds[i],
              x: ((i % cols) + 0.5) / cols,
              y: ((i ~/ cols) + 0.5) / rows,
              cutout: zone.productMode == PromoZoneProductMode.cutout,
            ),
    ];
  }

  void _addZoneOverlay(int page, PromoBrandZoneId zoneId) {
    _updateZone(page, zoneId, (zone) {
      final overlay = PromoFloatingOverlay(
        id: 'ov-${DateTime.now().microsecondsSinceEpoch}-${zone.overlays.length}',
        x: 0.5,
        y: 0.72,
        title: 'عرض خاص',
      );
      return zone.copyWith(overlays: [...zone.overlays, overlay]);
    });
  }

  Future<void> _promptSwapZone(int page, PromoBrandZoneId zoneId) async {
    final others = [
      for (final id in zonesForLayout(_brandConfig(page).layout))
        if (id != zoneId) id,
    ];
    if (others.isEmpty || !mounted) return;
    final picked = await showDialog<PromoBrandZoneId>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('تبديل مع منطقة أخرى'),
        children: [
          for (final id in others)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, id),
              child: Text(id.labelAr),
            ),
        ],
      ),
    );
    if (picked == null) return;
    _swapZones(page, zoneId, picked);
  }

  Future<void> _pickZoneProducts(int page, PromoBrandZoneId zoneId) async {
    final zone = _brandConfig(page).zone(zoneId);
    final magazineItems = <Product>[..._visibleProducts];
    final magazineSeen = magazineItems.map((p) => p.id).toSet();
    for (final id in zone.productIds) {
      if (magazineSeen.add(id)) {
        final product = _productById(id);
        if (product != null) magazineItems.add(product);
      }
    }
    final catalogItems = <Product>[];
    final catalogSeen = <String>{};
    for (final product in _orderedProducts) {
      if (catalogSeen.add(product.id)) catalogItems.add(product);
    }
    for (final product in widget.products) {
      if (catalogSeen.add(product.id)) catalogItems.add(product);
    }
    if (!mounted) return;
    final result = await showDialog<List<String>>(
      context: context,
      builder: (ctx) => _ZoneProductPickerDialog(
        magazineItems: magazineItems,
        catalogItems: catalogItems,
        initialSelected: zone.productIds.toSet(),
        priceOf: _magazineOfferPrice,
        categoryOf: _categorySortKey,
      ),
    );
    if (!mounted || result == null) return;
    _applyZoneProducts(page, zoneId, result);
  }

  Widget _buildInspector() {
    final palette = context.palette;
    if (_inspectorCollapsed) {
      return SizedBox(
        width: 48,
        child: ColoredBox(
          color: Colors.white,
          child: Column(
            children: [
              const SizedBox(height: 8),
              IconButton(
                tooltip: 'إظهار الأدوات',
                onPressed: () => setState(() => _inspectorCollapsed = false),
                icon: const Icon(Icons.chevron_right_rounded),
              ),
              const Icon(Icons.dashboard_customize_outlined, size: 20),
            ],
          ),
        ),
      );
    }

    final pages = _pages;
    final safeIndex = pages.isEmpty ? 0 : _pageIndex.clamp(0, pages.length - 1);
    final page = pages.isEmpty ? null : pages[safeIndex];
    final isCover = page?.isCover ?? true;
    final canEditPage = page != null && !isCover;
    final brandLayout = page == null
        ? PromoBrandPageLayout.standardSafeer
        : _brandConfig(safeIndex).layout;

    return SizedBox(
      width: 320,
      child: ColoredBox(
        color: Colors.white,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'أدوات الصفحة والصنف',
                    style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15),
                  ),
                ),
                IconButton(
                  tooltip: 'طي اللوحة',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => setState(() => _inspectorCollapsed = true),
                  icon: const Icon(Icons.chevron_left_rounded),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'أدوات الصفحة',
              style: TextStyle(
                fontWeight: FontWeight.w900,
                color: palette.muted,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 8),
            if (page != null) ..._brandLayoutPicker(safeIndex),
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 1.45,
              children: [
                if (!brandLayout.isBrandAd) ...[
                  _pageToolTile(
                    icon: Icons.vertical_align_top_rounded,
                    label: 'هيدر الصفحة',
                    onPressed:
                        canEditPage ? () => unawaited(_pickPageHeader()) : null,
                  ),
                  _pageToolTile(
                    icon: Icons.vertical_align_bottom_rounded,
                    label: 'فوتر الصفحة',
                    onPressed:
                        canEditPage ? () => unawaited(_pickPageFooter()) : null,
                  ),
                ],
                _pageToolTile(
                  tileKey: const Key('promo-page-customize'),
                  icon: Icons.tune_rounded,
                  label: 'تخصيص الصفحة',
                  onPressed: canEditPage
                      ? () => unawaited(_openPageCustomizeDialog(safeIndex))
                      : null,
                ),
                _pageToolTile(
                  icon: Icons.keyboard_double_arrow_up_rounded,
                  label: 'تقديم الصفحة',
                  onPressed: _canShiftPage(safeIndex, -1)
                      ? () => _shiftPage(-1)
                      : null,
                ),
                _pageToolTile(
                  icon: Icons.keyboard_double_arrow_down_rounded,
                  label: 'تأخير الصفحة',
                  onPressed:
                      _canShiftPage(safeIndex, 1) ? () => _shiftPage(1) : null,
                ),
                _pageToolTile(
                  icon: Icons.copy_all_rounded,
                  label: 'تكرار الصفحة',
                  onPressed: canEditPage ? _duplicateCurrentPage : null,
                ),
                _pageToolTile(
                  icon: Icons.note_add_outlined,
                  label: 'صفحة فارغة',
                  onPressed: _insertBlankPromoPage,
                ),
                _pageToolTile(
                  icon: Icons.delete_outline_rounded,
                  label: 'حذف الفارغة',
                  onPressed:
                      _canDeleteCurrentPage() ? _deleteCurrentEmptyPage : null,
                ),
              ],
            ),
            if (page != null && brandLayout.isBrandAd)
              ..._brandZoneControls(safeIndex),
            const SizedBox(height: 16),
            Text(
              'أدوات الصنف',
              style: TextStyle(
                fontWeight: FontWeight.w900,
                color: palette.muted,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 4),
            if (_selectedProductId == null) ...[
              Text(
                'اختر صنفاً من الصفحة لتعديل الكارت أو دمجه.',
                style: TextStyle(
                    color: palette.muted, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => unawaited(_promptAutoMerge()),
                icon: const Icon(Icons.auto_awesome_rounded, size: 18),
                label: const Text('اقتراح دمج المتشابه تلقائياً'),
              ),
            ] else
              _buildItemTools(),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final pages = _pages;
    final mergedByPrimary = _mergedByPrimary;
    final productsById = <String, Product>{
      for (final product in _orderedProducts) product.id: product,
    };
    _ensureKeys();
    final pageCount = pages.length;
    final editingIndices = _editingIndices;
    final savedIndices = _savedIndices;
    final viewIndices = _viewerSavedOnly
        ? savedIndices
        : List<int>.generate(pageCount, (i) => i);
    final viewerCursor = viewIndices.isEmpty
        ? 0
        : _viewerCursor.clamp(0, viewIndices.length - 1);
    final safeIndex = pageCount == 0
        ? 0
        : (_viewerOpen && viewIndices.isNotEmpty
            ? viewIndices[viewerCursor]
            : _pageIndex.clamp(0, pageCount - 1));
    final deckEmpty = pageCount > 0 && editingIndices.isEmpty && !_viewerOpen;
    if (!_viewerOpen &&
        !_busy &&
        editingIndices.isNotEmpty &&
        !editingIndices.contains(safeIndex)) {
      final target = editingIndices.first;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _viewerOpen || _busy) return;
        if (_editingIndices.contains(_pageIndex)) return;
        setState(() => _pageIndex = target);
      });
    }
    final viewport = MediaQuery.sizeOf(context);

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undo,
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): _redo,
        const SingleActivator(LogicalKeyboardKey.keyZ,
            control: true, shift: true): _redo,
        const SingleActivator(LogicalKeyboardKey.delete):
            _deleteSelectedByKeyboard,
        const SingleActivator(LogicalKeyboardKey.backspace):
            _deleteSelectedByKeyboard,
      },
      child: Focus(
        focusNode: _studioFocusNode,
        autofocus: true,
        child: Dialog(
          insetPadding: _viewerOpen
              ? EdgeInsets.zero
              : EdgeInsets.symmetric(
                  horizontal: viewport.width * 0.015,
                  vertical: viewport.height * 0.025,
                ),
          child: SizedBox.expand(
            child: Stack(
              children: [
                Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              _viewerOpen ? 'عرض المجلة' : 'إنشاء مجلة عروض',
                              style: const TextStyle(
                                  fontWeight: FontWeight.w900, fontSize: 18),
                            ),
                          ),
                          if (_viewerOpen) ...[
                            TextButton(
                              onPressed: () => setState(() {
                                _viewerSavedOnly = !_viewerSavedOnly;
                                _viewerCursor = 0;
                              }),
                              child: Text(_viewerSavedOnly
                                  ? 'المحفوظ فقط'
                                  : 'كل الصفحات'),
                            ),
                            const SizedBox(width: 6),
                            FilledButton.icon(
                              onPressed: _busy
                                  ? null
                                  : () => unawaited(_printMagazine(
                                        indices: viewIndices,
                                      )),
                              icon: const Icon(Icons.print_rounded, size: 18),
                              label: const Text('طباعة المجلة'),
                            ),
                            const SizedBox(width: 6),
                            OutlinedButton.icon(
                              onPressed: _busy
                                  ? null
                                  : () => unawaited(_downloadPdf(
                                        indices: viewIndices,
                                      )),
                              icon: const Icon(Icons.picture_as_pdf_rounded,
                                  size: 18),
                              label: const Text('تحميل PDF'),
                            ),
                            IconButton(
                              tooltip: 'إغلاق العرض',
                              onPressed: () =>
                                  setState(() => _viewerOpen = false),
                              icon: const Icon(Icons.close_fullscreen_rounded),
                            ),
                          ] else ...[
                            Flexible(
                              child: Text(
                                '${_visibleProducts.length} صنف · قيد التعديل: ${editingIndices.length} صفحة • محفوظ: ${savedIndices.length} صفحة',
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    color: palette.muted,
                                    fontWeight: FontWeight.w700),
                              ),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton.icon(
                              onPressed: _busy || pageCount == 0
                                  ? null
                                  : () => unawaited(_confirmDeleteCurrentPage()),
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                size: 18,
                              ),
                              label: const Text('حذف الصفحة'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: const Color(0xFFDC2626),
                                side: const BorderSide(
                                  color: Color(0xFFDC2626),
                                ),
                                visualDensity: VisualDensity.compact,
                              ),
                            ),
                          ],
                          IconButton(
                            onPressed: _busy
                                ? null
                                : () => Navigator.of(context).pop(),
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ),
                    ),
                    if (!_viewerOpen && widget.programBar != null)
                      widget.programBar!,
                    const Divider(height: 1),
                    Expanded(
                      child: Directionality(
                        textDirection: TextDirection.rtl,
                    child: Row(
                      children: [
                        if (!_viewerOpen)
                        SizedBox(
                          width: 300,
                          child: ListView(
                            padding: const EdgeInsets.all(12),
                            children: [
                              const Text(
                                'إعدادات المجلة العامة',
                                style: TextStyle(
                                  fontWeight: FontWeight.w900,
                                  fontSize: 15,
                                ),
                              ),
                              const SizedBox(height: 12),
                              SizedBox(
                                width: double.infinity,
                                child: FilledButton.icon(
                                  onPressed: _busy ? null : _saveCurrentPage,
                                  icon: const Icon(
                                      Icons.check_circle_outline, size: 18),
                                  label: const Text('حفظ الصفحة'),
                                ),
                              ),
                              const SizedBox(height: 8),
                              SizedBox(
                                width: double.infinity,
                                child: FilledButton.tonalIcon(
                                  onPressed: pageCount == 0
                                      ? null
                                      : () => setState(() {
                                            _viewerSavedOnly =
                                                savedIndices.isNotEmpty;
                                            _viewerCursor = 0;
                                            _viewerOpen = true;
                                          }),
                                  icon: const Icon(Icons.auto_stories_rounded,
                                      size: 18),
                                  label: Text(
                                      'عرض المجلة (${savedIndices.length})'),
                                ),
                              ),
                              if (_selectedIds.length >= 2) ...[
                                const SizedBox(height: 8),
                                Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: Chip(
                                    visualDensity: VisualDensity.compact,
                                    label: Text(
                                        'تم تحديد ${_selectedIds.length} أصناف'),
                                  ),
                                ),
                              ],
                              const SizedBox(height: 14),
                              Text(
                                'الثيم',
                                style: TextStyle(
                                  fontWeight: FontWeight.w900,
                                  color: palette.muted,
                                ),
                              ),
                              const SizedBox(height: 8),
                              InkWell(
                                borderRadius: BorderRadius.circular(10),
                                onTap: () => unawaited(_openThemeMenu()),
                                child: Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: palette.border),
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 28,
                                        height: 28,
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            colors: [
                                              _effectivePrimary,
                                              _theme.secondary,
                                            ],
                                          ),
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          _theme.label,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w800,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ),
                                      const Icon(Icons.expand_more_rounded),
                                    ],
                                  ),
                                ),
                              ),
                              Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: TextButton.icon(
                                  onPressed: () =>
                                      unawaited(_openThemeCustomizer()),
                                  icon:
                                      const Icon(Icons.tune_rounded, size: 18),
                                  label: const Text('تخصيص الثيم'),
                                ),
                              ),
                              Text(
                                'تخطيط الشبكة',
                                style: TextStyle(
                                  fontWeight: FontWeight.w900,
                                  color: palette.muted,
                                ),
                              ),
                              const SizedBox(height: 8),
                              for (final layout in PromoFlyerLayout.values)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 6),
                                  child: FilterChip(
                                    label: Text(layout.label),
                                    selected: _style.layout == layout,
                                    onSelected: (_) => _setStyle(
                                      _style.copyWith(layout: layout),
                                    ),
                                  ),
                                ),
                              const SizedBox(height: 8),
                              SizedBox(
                                width: double.infinity,
                                child: OutlinedButton.icon(
                                  onPressed: () => setState(
                                      () => _proportionsOpen = !_proportionsOpen),
                                  icon: Icon(
                                    _proportionsOpen
                                        ? Icons.expand_less_rounded
                                        : Icons.tune_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('نسب وأحجام'),
                                ),
                              ),
                              AnimatedSize(
                                duration: const Duration(milliseconds: 200),
                                curve: Curves.easeOutCubic,
                                alignment: Alignment.topCenter,
                                child: _proportionsOpen
                                    ? Container(
                                        width: double.infinity,
                                        margin: const EdgeInsets.only(top: 8),
                                        padding: const EdgeInsets.fromLTRB(
                                            8, 8, 8, 4),
                                        decoration: BoxDecoration(
                                          color: palette.surface,
                                          borderRadius:
                                              BorderRadius.circular(10),
                                          border: Border.all(
                                              color: palette.border),
                                        ),
                                        child: _proportionsControls(),
                                      )
                                    : const SizedBox(
                                        width: double.infinity, height: 0),
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  for (final gap in PromoGridGap.values)
                                    ChoiceChip(
                                      label: Text(gap.label),
                                      selected: _style.gridGap == gap,
                                      onSelected: (_) => _setStyle(
                                        _style.copyWith(gridGap: gap),
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              FilterChip(
                                label: const Text('فصل كل قسم في صفحات مستقلة'),
                                selected:
                                    _separateCategoriesByPage && !_flatOrder,
                                onSelected: (selected) => setState(() {
                                  _separateCategoriesByPage = selected;
                                  if (selected) _flatOrder = false;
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
                              for (final mode
                                  in PromoMagazinePage1Layout.values)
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
                                    _preferDesignedCover =
                                        !_preferDesignedCover;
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
                                onPressed: _busy || pageCount == 0
                                    ? null
                                    : _copyCurrent,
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
                              const SizedBox(height: 8),
                              FilledButton.icon(
                                onPressed: _busy || pageCount == 0
                                    ? null
                                    : () async {
                                        await _printMagazine();
                                        await _persistDefaultPeriod();
                                      },
                                icon: const Icon(Icons.print_rounded),
                                label: const Text('طباعة المجلة'),
                              ),
                              const SizedBox(height: 8),
                              OutlinedButton.icon(
                                onPressed: _busy
                                    ? null
                                    : () => unawaited(_confirmDeleteMagazine()),
                                icon: const Icon(Icons.delete_forever_rounded),
                                label: const Text('حذف المجلة'),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: const Color(0xFFDC2626),
                                  side: const BorderSide(
                                    color: Color(0xFFDC2626),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (!_viewerOpen)
                          VerticalDivider(width: 1, color: palette.border),
                        Expanded(
                          child: pageCount == 0
                              ? Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(24),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          'لا توجد صفحات في المجلة',
                                          style: TextStyle(
                                            color: palette.muted,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                        const SizedBox(height: 12),
                                        FilledButton.icon(
                                          onPressed: _busy
                                              ? null
                                              : _insertBlankPromoPage,
                                          icon: const Icon(
                                            Icons.note_add_outlined,
                                          ),
                                          label: const Text(
                                            'إضافة صفحة فارغة',
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                )
                              : (deckEmpty && !_busy)
                                  ? Center(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Text(
                                            'كل الصفحات محفوظة',
                                            style: TextStyle(
                                              fontWeight: FontWeight.w900,
                                              fontSize: 18,
                                            ),
                                          ),
                                          const SizedBox(height: 12),
                                          FilledButton.icon(
                                            onPressed: () => setState(() {
                                              _viewerSavedOnly = true;
                                              _viewerCursor = 0;
                                              _viewerOpen = true;
                                            }),
                                            icon: const Icon(
                                                Icons.auto_stories_rounded),
                                            label: const Text('عرض المجلة'),
                                          ),
                                        ],
                                      ),
                                    )
                              : Column(
                                  children: [
                                    if (_viewerOpen)
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                            8, 6, 8, 4),
                                        child: Align(
                                          alignment: AlignmentDirectional
                                              .centerStart,
                                          child: FilledButton.icon(
                                            onPressed: viewIndices.isEmpty
                                                ? null
                                                : () => _returnPageToEditor(
                                                    safeIndex),
                                            icon: const Icon(
                                                Icons.edit_note_rounded,
                                                size: 18),
                                            label: const Text(
                                                'إرجاع الصفحة للتعديل'),
                                          ),
                                        ),
                                      ),
                                    if (_designerNoteFor(pages, safeIndex) !=
                                            null ||
                                        _programPageNameFor(pages, safeIndex) !=
                                            null ||
                                        _programOriginFor(pages, safeIndex) !=
                                            null)
                                      _DesignerNoteBanner(
                                        page: pages[safeIndex].programPage!,
                                        name: _programPageNameFor(
                                            pages, safeIndex),
                                        note:
                                            _designerNoteFor(pages, safeIndex),
                                        origin: _programOriginFor(
                                            pages, safeIndex),
                                      ),
                                    Expanded(
                                      child: ClipRect(
                                        child: ColoredBox(
                                          color: const Color(0xFFE5E7EB),
                                          child: _wrapCanvas(
                                            SizedBox(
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
                                                      child: _brandConfig(i)
                                                              .layout
                                                              .isBrandAd
                                                          ? _BrandAdPage(
                                                              config:
                                                                  _brandConfig(
                                                                      i),
                                                              productsById:
                                                                  productsById,
                                                              itemOverrides:
                                                                  _itemOverrides,
                                                              mergedByPrimary:
                                                                  mergedByPrimary,
                                                              selectedZoneId: i ==
                                                                      safeIndex
                                                                  ? _effectiveZone(
                                                                      i)
                                                                  : null,
                                                              selectedProductId:
                                                                  _selectedProductId,
                                                              selectedIds:
                                                                  _selectedIds,
                                                              showSelection:
                                                                  !_busy && !_viewerOpen,
                                                              interactive:
                                                                  !_busy && !_viewerOpen,
                                                              swapMode:
                                                                  _swapMode,
                                                              style: _style,
                                                              effectivePrimary:
                                                                  _effectivePrimary,
                                                              effectiveAccent:
                                                                  _effectiveAccent,
                                                              dragPixels:
                                                                  _activeDragPixelDelta,
                                                              resizeFactor:
                                                                  _activeResizeScaleMultiplier,
                                                              gestureLeader:
                                                                  _gestureLeaderId,
                                                              canvasZoom:
                                                                  _canvasZoom
                                                                      .scale,
                                                              onZoneTap:
                                                                  (zoneId) {
                                                                if (_selectedZoneId ==
                                                                    zoneId) {
                                                                  return;
                                                                }
                                                                setState(() =>
                                                                    _selectedZoneId =
                                                                        zoneId);
                                                              },
                                                              onZoneUpload:
                                                                  (zoneId) {
                                                                setState(() =>
                                                                    _selectedZoneId =
                                                                        zoneId);
                                                                unawaited(
                                                                    _pickZoneBackground(
                                                                        i,
                                                                        zoneId));
                                                              },
                                                              onZoneClearBg:
                                                                  (zoneId) {
                                                                setState(() =>
                                                                    _selectedZoneId =
                                                                        zoneId);
                                                                unawaited(
                                                                    _clearZoneBackground(
                                                                        i,
                                                                        zoneId));
                                                              },
                                                              onZoneAddProducts:
                                                                  (zoneId) {
                                                                setState(() =>
                                                                    _selectedZoneId =
                                                                        zoneId);
                                                                unawaited(
                                                                    _pickZoneProducts(
                                                                        i,
                                                                        zoneId));
                                                              },
                                                              onZoneAddOverlay:
                                                                  (zoneId) {
                                                                setState(() =>
                                                                    _selectedZoneId =
                                                                        zoneId);
                                                                _addZoneOverlay(
                                                                    i, zoneId);
                                                              },
                                                              onProductTap:
                                                                  (zoneId,
                                                                      product) {
                                                                _selectedZoneId =
                                                                    zoneId;
                                                                _onProductTap(
                                                                    product);
                                                              },
                                                              onPlacementMoved:
                                                                  (zoneId,
                                                                      productId,
                                                                      x,
                                                                      y) {
                                                                _moveFreeSelection(
                                                                  i,
                                                                  zoneId,
                                                                  productId,
                                                                  x,
                                                                  y,
                                                                );
                                                              },
                                                              onPlacementScaled:
                                                                  (_,
                                                                      productId,
                                                                      factor) {
                                                                _commitGroupCardScale(
                                                                    productId,
                                                                    factor);
                                                              },
                                                              onOverlayMoved:
                                                                  (zoneId,
                                                                      overlayId,
                                                                      x,
                                                                      y) {
                                                                _moveOverlay(
                                                                  i,
                                                                  zoneId,
                                                                  overlayId,
                                                                  x,
                                                                  y,
                                                                );
                                                              },
                                                              onDragActiveChanged:
                                                                  (active) {
                                                                _canvasPanLock
                                                                    .value = active;
                                                              },
                                                            )
                                                          : _FlyerPage(
                                                              theme: _theme,
                                                              model: pages[i],
                                                              products:
                                                                  _slotsForPage(
                                                                i,
                                                                pages[i],
                                                              ),
                                                              branding:
                                                                  _branding,
                                                              pageOverride:
                                                                  _pageOverrides[
                                                                      i],
                                                              sectionLabel:
                                                                  _labelForPage(
                                                                      i,
                                                                      pages[i]),
                                                              globalHeaderAspect:
                                                                  _globalHeaderAspect,
                                                              globalFooterAspect:
                                                                  _globalFooterAspect,
                                                              showDatesOnCover:
                                                                  _showDatesOnCover,
                                                              preferDesignedCover:
                                                                  _preferDesignedCover,
                                                              coverTitle: _coverTitleCtrl
                                                                      .text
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
                                                              style: _style,
                                                              themeCustom:
                                                                  _themeCustom,
                                                              itemOverrides:
                                                                  _itemOverrides,
                                                              mergedByPrimary:
                                                                  mergedByPrimary,
                                                              selectedProductId:
                                                                  _selectedProductId,
                                                              selectedIds:
                                                                  _selectedIds,
                                                              swapMode:
                                                                  _swapMode,
                                                              showSelection:
                                                                  !_busy && !_viewerOpen,
                                                              onProductTap: _viewerOpen
                                                                  ? (_) {}
                                                                  : _onProductTap,
                                                              effectivePrimary:
                                                                  _effectivePrimary,
                                                              effectiveAccent:
                                                                  _effectiveAccent,
                                                              effectiveHeadline:
                                                                  _effectiveHeadline,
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
                                      padding:
                                          const EdgeInsets.fromLTRB(8, 4, 8, 8),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (_viewerOpen &&
                                              viewIndices.isNotEmpty)
                                            SizedBox(
                                              height: 40,
                                              child: ListView.separated(
                                                scrollDirection:
                                                    Axis.horizontal,
                                                itemCount: viewIndices.length,
                                                separatorBuilder: (_, __) =>
                                                    const SizedBox(width: 6),
                                                itemBuilder: (context, index) {
                                                  return ChoiceChip(
                                                    label: Text('${index + 1}'),
                                                    selected: index ==
                                                        viewerCursor,
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                    onSelected: (_) =>
                                                        setState(() =>
                                                            _viewerCursor =
                                                                index),
                                                  );
                                                },
                                              ),
                                            ),
                                          Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          IconButton(
                                            tooltip: 'تراجع',
                                            visualDensity:
                                                VisualDensity.compact,
                                            onPressed:
                                                _canUndo ? _undo : null,
                                            icon: const Icon(
                                                Icons.undo_rounded),
                                          ),
                                          IconButton(
                                            tooltip: 'تقدم',
                                            visualDensity:
                                                VisualDensity.compact,
                                            onPressed:
                                                _canRedo ? _redo : null,
                                            icon: const Icon(
                                                Icons.redo_rounded),
                                          ),
                                          const SizedBox(width: 4),
                                          IconButton(
                                            visualDensity:
                                                VisualDensity.compact,
                                            onPressed: (_viewerOpen
                                                    ? viewerCursor <= 0
                                                    : editingIndices
                                                            .indexOf(
                                                                safeIndex) <=
                                                        0)
                                                ? null
                                                : () {
                                                    if (_viewerOpen) {
                                                      setState(() =>
                                                          _viewerCursor =
                                                              viewerCursor -
                                                                  1);
                                                    } else {
                                                      _stepEditing(-1);
                                                    }
                                                  },
                                            icon:
                                                const Icon(Icons.chevron_right),
                                          ),
                                          Text(
                                            _viewerOpen
                                                ? '${viewIndices.isEmpty ? 0 : viewerCursor + 1} / ${viewIndices.length}'
                                                : '${editingIndices.isEmpty ? 0 : editingIndices.indexOf(safeIndex) + 1} / ${editingIndices.length}',
                                            style: const TextStyle(
                                              fontWeight: FontWeight.w900,
                                            ),
                                          ),
                                          IconButton(
                                            visualDensity:
                                                VisualDensity.compact,
                                            onPressed: (_viewerOpen
                                                    ? viewerCursor >=
                                                        viewIndices.length - 1
                                                    : editingIndices.indexOf(
                                                            safeIndex) >=
                                                        editingIndices.length -
                                                            1)
                                                ? null
                                                : () {
                                                    if (_viewerOpen) {
                                                      setState(() =>
                                                          _viewerCursor =
                                                              viewerCursor +
                                                                  1);
                                                    } else {
                                                      _stepEditing(1);
                                                    }
                                                  },
                                            icon:
                                                const Icon(Icons.chevron_left),
                                          ),
                                          const SizedBox(width: 8),
                                          for (final zoom
                                              in _CanvasZoom.values) ...[
                                            const SizedBox(width: 4),
                                            ChoiceChip(
                                              label: Text(zoom.label),
                                              selected: _canvasZoom == zoom,
                                              visualDensity:
                                                  VisualDensity.compact,
                                              materialTapTargetSize:
                                                  MaterialTapTargetSize
                                                      .shrinkWrap,
                                              onSelected: (_) => setState(
                                                () => _canvasZoom = zoom,
                                              ),
                                            ),
                                          ],
                                        ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                        if (!_viewerOpen) ...[
                          VerticalDivider(width: 1, color: palette.border),
                          _buildInspector(),
                        ],
                      ],
                    ),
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
    required this.style,
    required this.themeCustom,
    required this.itemOverrides,
    required this.mergedByPrimary,
    required this.selectedProductId,
    this.selectedIds = const {},
    required this.swapMode,
    required this.showSelection,
    required this.onProductTap,
    required this.effectivePrimary,
    required this.effectiveAccent,
    required this.effectiveHeadline,
  });

  final PromoMagazineTheme theme;
  final _FlyerPageModel model;
  final List<Product> products;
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
  final PromoStudioStyleSettings style;
  final PromoThemeCustomization themeCustom;
  final Map<String, PromoItemOverride> itemOverrides;
  final Map<String, List<Product>> mergedByPrimary;
  final String? selectedProductId;
  final Set<String> selectedIds;
  final bool swapMode;
  final bool showSelection;
  final ValueChanged<Product> onProductTap;
  final Color effectivePrimary;
  final Color effectiveAccent;
  final String effectiveHeadline;

  static const _defaultHeaderH = 179.0; // ~16% of A4 1123
  static const _halfHeroH = 538.0; // ~48% of A4 1123
  static const _defaultFooterH = 90.0; // ~8% of A4 1123

  BoxFit get _bleedBoxFit =>
      style.bleedFit == PromoBleedFit.contain ? BoxFit.contain : BoxFit.fill;

  PromoFlyerLayout get _layout => pageOverride?.layout ?? style.layout;

  double get _gap => (pageOverride?.gridGap ?? style.gridGap).px;

  double get _imageScale => pageOverride?.imageScale ?? style.imageScale;

  double get _nameFontSize => pageOverride?.nameFontSize ?? style.nameFontSize;

  double get _badgeScale =>
      pageOverride?.priceBadgeScale ?? style.priceBadgeScale;

  PromoPriceBadgeStyle get _badgeStyle =>
      pageOverride?.priceBadgeStyle ?? style.priceBadgeStyle;

  PromoPageSticker get _sticker =>
      pageOverride?.sticker ?? PromoPageSticker.none;

  Color get _pillColor => pageOverride?.sectionPillColor ?? effectivePrimary;

  @override
  Widget build(BuildContext context) {
    if (model.isCover) return _buildFullCover();

    final sectionTitle = sectionLabel;
    final headerBytes = pageOverride?.headerBytes ??
        themeCustom.headerBytes ??
        branding.headerBytes;
    final headerAspect = pageOverride?.headerBytes != null
        ? pageOverride?.headerAspect
        : (themeCustom.headerBytes != null ? null : globalHeaderAspect);
    final footerBytes = pageOverride?.footerBytes ??
        themeCustom.footerBytes ??
        branding.footerBytes;
    final footerAspect = pageOverride?.footerBytes != null
        ? pageOverride?.footerAspect
        : (themeCustom.footerBytes != null ? null : globalFooterAspect);

    return Directionality(
      textDirection: TextDirection.rtl,
        child: SizedBox(
        width: _PromoMagazineDialogState._pageW,
        height: _PromoMagazineDialogState._pageH,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(child: _backgroundLayer()),
            Column(
              children: [
                _buildHeaderBand(
                  large: model.halfHero,
                  customBytes: model.halfHero
                      ? (branding.coverBytes ?? headerBytes)
                      : headerBytes,
                  customAspect: model.halfHero ? null : headerAspect,
                ),
                if (sectionTitle != null && sectionTitle.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 7),
                        decoration: BoxDecoration(
                          color: _pillColor,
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
                Expanded(child: _buildProductGrid()),
                _buildFooterBand(
                  customBytes: footerBytes,
                  customAspect: footerAspect,
                ),
              ],
            ),
            if (_sticker != PromoPageSticker.none)
              Positioned(
                top: 16,
                left: 12,
                child: _PageSticker(
                  label: _sticker.label,
                  color: effectiveAccent,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _backgroundLayer() {
    final mode = themeCustom.backgroundStyle;
    if (mode == PromoPageBackgroundStyle.customImage &&
        themeCustom.backgroundBytes != null) {
      return Image.memory(
        themeCustom.backgroundBytes!,
        fit: _bleedBoxFit,
        width: _PromoMagazineDialogState._pageW,
        height: _PromoMagazineDialogState._pageH,
      );
    }
    if (mode == PromoPageBackgroundStyle.seasonalTint) {
      return ColoredBox(color: effectivePrimary.withValues(alpha: 0.10));
    }
    return const ColoredBox(color: Colors.white);
  }

  Widget _buildProductGrid() {
    if (model.halfHero) {
      return _uniformGrid(
        products,
        cols: 3,
        rows: 2,
        compact: true,
        allowHeroSpan: false,
      );
    }
    if (_layout.isProHero) return _heroPlus6();
    if (_layout.isProDual) return _dualPlus6();
    return _uniformGrid(
      products,
      cols: _layout.cols,
      rows: _layout.rowsHint,
      compact: _layout == PromoFlyerLayout.dense12,
      allowHeroSpan: true,
    );
  }

  Widget _uniformGrid(
    List<Product> items, {
    required int cols,
    required int rows,
    required bool compact,
    required bool allowHeroSpan,
  }) {
    final packed = _packRows(items, cols, allowHeroSpan: allowHeroSpan);
    final rowCount = packed.length > rows ? packed.length : rows;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        children: [
          for (var r = 0; r < rowCount; r++) ...[
            if (r > 0) SizedBox(height: _gap),
            Expanded(
              child: _buildCellsRow(
                r < packed.length ? packed[r] : const [],
                cols: cols,
                compact: compact,
                enlarged: false,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _heroPlus6() {
    if (products.isEmpty) return const SizedBox.shrink();
    var heroIndex =
        products.indexWhere((p) => itemOverrides[p.id]?.hero == true);
    if (heroIndex < 0) heroIndex = 0;
    final hero = products[heroIndex];
    final tail = <Product>[
      for (var i = 0; i < products.length; i++)
        if (i != heroIndex) products[i],
    ].take(6).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        children: [
          Expanded(
            flex: 5,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Expanded(flex: 1, child: SizedBox.shrink()),
                Expanded(
                  flex: 4,
                  child: _productCard(hero, compact: false, enlarged: true),
                ),
                const Expanded(flex: 1, child: SizedBox.shrink()),
              ],
            ),
          ),
          SizedBox(height: _gap),
          for (var row = 0; row < 2; row++) ...[
            if (row > 0) SizedBox(height: _gap),
            Expanded(
              flex: 3,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var col = 0; col < 3; col++) ...[
                    if (col > 0) SizedBox(width: _gap),
                    Expanded(child: _tailCard(tail, row * 3 + col)),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _dualPlus6() {
    final top = products.take(2).toList();
    final tail = products.skip(2).take(6).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        children: [
          Expanded(
            flex: 5,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < 2; i++) ...[
                  if (i > 0) SizedBox(width: _gap),
                  Expanded(
                    child: i < top.length
                        ? _productCard(top[i], compact: false, enlarged: true)
                        : const SizedBox.shrink(),
                  ),
                ],
              ],
            ),
          ),
          SizedBox(height: _gap),
          for (var row = 0; row < 2; row++) ...[
            if (row > 0) SizedBox(height: _gap),
            Expanded(
              flex: 3,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var col = 0; col < 3; col++) ...[
                    if (col > 0) SizedBox(width: _gap),
                    Expanded(child: _tailCard(tail, row * 3 + col)),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _tailCard(List<Product> tail, int index) {
    if (index >= tail.length) return const SizedBox.shrink();
    return _productCard(tail[index], compact: true, enlarged: false);
  }

  List<List<({Product product, int flex})>> _packRows(
    List<Product> items,
    int cols, {
    required bool allowHeroSpan,
  }) {
    final rows = <List<({Product product, int flex})>>[];
    var current = <({Product product, int flex})>[];
    var used = 0;
    for (final product in items) {
      final wantHero =
          allowHeroSpan && (itemOverrides[product.id]?.hero ?? false);
      var span = wantHero ? 2 : 1;
      if (span > cols) span = cols;
      if (used > 0 && used + span > cols) {
        rows.add(current);
        current = [];
        used = 0;
      }
      current.add((product: product, flex: span));
      used += span;
      if (used >= cols) {
        rows.add(current);
        current = [];
        used = 0;
      }
    }
    if (current.isNotEmpty) rows.add(current);
    return rows;
  }

  Widget _buildCellsRow(
    List<({Product product, int flex})> cells, {
    required int cols,
    required bool compact,
    required bool enlarged,
  }) {
    final used = cells.fold<int>(0, (sum, cell) => sum + cell.flex);
    final missing = cols - used;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < cells.length; i++) ...[
          if (i > 0) SizedBox(width: _gap),
          Expanded(
            flex: cells[i].flex,
            child: _productCard(
              cells[i].product,
              compact: compact && cells[i].flex == 1,
              enlarged: enlarged || cells[i].flex > 1,
            ),
          ),
        ],
        if (missing > 0) ...[
          if (cells.isNotEmpty) SizedBox(width: _gap),
          Expanded(flex: missing, child: const SizedBox.shrink()),
        ],
      ],
    );
  }

  Widget _productCard(
    Product product, {
    required bool compact,
    required bool enlarged,
  }) {
    final merged = mergedByPrimary[product.id];
    final item = itemOverrides[product.id];
    final selected = showSelection &&
        (selectedIds.contains(product.id) ||
            selectedProductId == product.id ||
            (merged?.any((entry) =>
                    selectedIds.contains(entry.id) ||
                    entry.id == selectedProductId) ??
                false));
    return _FlyerProductCard(
      product: product,
      compact: compact && !enlarged,
      itemOverride: item,
      mergedProducts: merged ?? const [],
      variantOverrides: itemOverrides,
      imageScale: _imageScale,
      nameFontSize: enlarged ? _nameFontSize + 2 : _nameFontSize,
      priceBadgeScale: _badgeScale,
      priceBadgeStyle: item?.priceBadgeStyle ?? _badgeStyle,
      priceBadgePosition:
          item?.priceBadgePosition ?? style.priceBadgePosition,
      cardScale: item?.cardScale ?? style.cardScale,
      seasonalDecor: style.seasonalDecor,
      multiSelected: selectedIds.length > 1 && selected,
      selected: selected,
      swapMode: swapMode && selected,
      pillColor: effectivePrimary,
      ribbonColor: effectiveAccent,
      onTap: () => onProductTap(product),
    );
  }

  Widget _buildFullCover() {
    final useDesigned = preferDesignedCover || branding.coverBytes == null;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: SizedBox(
        width: _PromoMagazineDialogState._pageW,
        height: _PromoMagazineDialogState._pageH,
        child: ColoredBox(
          color: Colors.white,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (!useDesigned && branding.coverBytes != null)
                Image.memory(
                  branding.coverBytes!,
                  fit: _bleedBoxFit,
                  width: double.infinity,
                  height: double.infinity,
                )
              else
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topRight,
                      end: Alignment.bottomLeft,
                      colors: [
                        effectivePrimary,
                        theme.secondary,
                        effectivePrimary,
                      ],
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
                          effectiveHeadline,
                          style: TextStyle(
                            color: effectiveAccent,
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
      final height = (_PromoMagazineDialogState._pageW / aspect)
          .clamp(_defaultHeaderH * 0.7, _defaultHeaderH * 1.35);
      return SizedBox(
        height: height,
        width: double.infinity,
        child: ColoredBox(
          color: Colors.white,
          child: Image.memory(
            customBytes,
            fit: _bleedBoxFit,
            width: double.infinity,
            height: height,
            gaplessPlayback: true,
          ),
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
            Image.memory(
              customBytes,
              fit: _bleedBoxFit,
              width: double.infinity,
              height: _halfHeroH,
              gaplessPlayback: true,
            ),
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
            colors: [effectivePrimary, theme.secondary],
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
                            color: effectiveAccent,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            effectiveHeadline,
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
      final height = (_PromoMagazineDialogState._pageW / aspect)
          .clamp(_defaultFooterH * 0.8, _defaultFooterH * 1.6);
      return SizedBox(
        height: height,
        width: double.infinity,
        child: Stack(
          fit: StackFit.expand,
          alignment: Alignment.bottomCenter,
          children: [
            ColoredBox(
              color: Colors.white,
              child: Image.memory(
                customBytes,
                fit: _bleedBoxFit,
                width: double.infinity,
                height: height,
                gaplessPlayback: true,
              ),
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

class _PageSticker extends StatelessWidget {
  const _PageSticker({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Transform.rotate(
      angle: -0.16,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 190),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: Colors.white, width: 2),
          boxShadow: const [
            BoxShadow(
              color: Colors.black26,
              blurRadius: 6,
              offset: Offset(0, 2),
            ),
          ],
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w900,
            fontSize: 12,
            height: 1.2,
          ),
        ),
      ),
    );
  }
}

Widget _positionedPriceBadge(
  Widget badge,
  PromoPriceBadgePosition position, {
  required double maxW,
  required double maxH,
  required double? frameW,
  required double? frameH,
}) {
  if (!maxW.isFinite || !maxH.isFinite || frameW == null || frameH == null) {
    return Positioned(left: 8, top: 8, child: badge);
  }
  final left = (maxW - frameW) / 2;
  final top = (maxH - frameH) / 2;
  const inset = 6.0;
  switch (position) {
    case PromoPriceBadgePosition.topLeft:
      return Positioned(left: left + inset, top: top + inset, child: badge);
    case PromoPriceBadgePosition.topRight:
      return Positioned(right: left + inset, top: top + inset, child: badge);
    case PromoPriceBadgePosition.middleLeft:
      return Positioned(
        left: left + inset,
        top: top + frameH / 2 - 28,
        child: badge,
      );
    case PromoPriceBadgePosition.bottomLeft:
      return Positioned(
        left: left + inset,
        bottom: top + inset,
        child: badge,
      );
    case PromoPriceBadgePosition.bottomBar:
      final inset = frameW < 16 ? 0.0 : 4.0;
      return Positioned(
        left: left + inset,
        width: frameW - inset * 2,
        bottom: top + 4,
        child: Align(alignment: Alignment.bottomCenter, child: badge),
      );
  }
}

Widget _positionedHotPrice(
  PromoPriceBadgePosition pricePosition, {
  required double maxW,
  required double maxH,
  required double? frameW,
  required double? frameH,
}) {
  final badge = const IgnorePointer(child: _HotPriceBadge());
  if (!maxW.isFinite || !maxH.isFinite || frameW == null || frameH == null) {
    return Positioned(right: 8, top: 8, child: badge);
  }
  final left = (maxW - frameW) / 2;
  final top = (maxH - frameH) / 2;
  final priceOnRight = pricePosition == PromoPriceBadgePosition.topRight;
  if (priceOnRight) {
    return Positioned(left: left + 6, top: top + 6, child: badge);
  }
  return Positioned(right: left + 6, top: top + 6, child: badge);
}

class _HotPriceBadge extends StatelessWidget {
  const _HotPriceBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFFEA580C), Color(0xFFDC2626)],
        ),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: const Color(0xFFFACC15), width: 1.4),
        boxShadow: const [
          BoxShadow(color: Colors.black26, blurRadius: 4, offset: Offset(0, 1)),
        ],
      ),
      child: const Text(
        'HOT PRICE 🔥',
        style: TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w900,
          fontSize: 9,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

class _MergedVariantArt extends StatelessWidget {
  const _MergedVariantArt({
    required this.products,
    required this.overrides,
  });

  final List<Product> products;
  final Map<String, PromoItemOverride> overrides;

  @override
  Widget build(BuildContext context) {
    final count = products.length.clamp(2, 12);
    final shown = products.take(count).toList();
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
          return const SizedBox.shrink();
        }
        // Dynamic overlap: more bottles → tighter step so the lineup fits.
        final overlap = count <= 3
            ? 0.58
            : count <= 5
                ? 0.48
                : count <= 7
                    ? 0.40
                    : 0.34;
        final tileW =
            (width / (1 + (count - 1) * overlap)).clamp(22.0, width);
        final tileH = height * 0.92;
        final step = tileW * overlap;
        final total = tileW + step * (count - 1);
        final start = ((width - total) / 2).clamp(0.0, width);
        final paintOrder = <int>[
          for (var i = count - 1; i >= 1; i--) i,
          0,
        ];
        return Stack(
          clipBehavior: Clip.none,
          children: [
            for (final index in paintOrder)
              Positioned(
                left: start + index * step,
                top: ((height - tileH) / 2) + (index.isEven ? 0 : 2),
                width: tileW,
                height: tileH,
                child: _variantTile(shown[index]),
              ),
          ],
        );
      },
    );
  }

  Widget _variantTile(Product product) {
    final cutout = overrides[product.id]?.cutoutBytes;
    final custom = overrides[product.id]?.customImageBytes;
    final hasCutout = cutout != null && cutout.isNotEmpty;
    final image = hasCutout
        ? Image.memory(
            cutout,
            fit: BoxFit.contain,
            gaplessPlayback: true,
            filterQuality: FilterQuality.high,
          )
        : custom != null
            ? Image.memory(
                custom,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.high,
              )
            : ProductImage(
                imageUrl: product.hasValidImageUrl ? product.imageUrl : null,
                fit: BoxFit.contain,
                placeholderBackground: false,
              );
    return DecoratedBox(
      decoration: BoxDecoration(
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: hasCutout ? 0.24 : 0.08),
            blurRadius: hasCutout ? 12 : 4,
            offset: const Offset(1.5, 3),
          ),
        ],
      ),
      child: image,
    );
  }
}
