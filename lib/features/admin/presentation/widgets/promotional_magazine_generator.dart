import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show compute, kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show ProviderScope;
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
import '../../../../core/utils/keyboard_layout_converter.dart';
import '../../../../core/web/web_file_download.dart';
import '../../../../core/web/web_eye_dropper.dart';
import '../../../../core/web/web_image_clipboard.dart';
import '../../../../core/web/web_image_paste.dart';
import '../../../../core/web/web_unload_guard.dart';
import '../../../../core/widgets/app_logo.dart';
import '../../../catalog/domain/main_categories.dart';
import '../../../home/domain/entities/product.dart';
import '../../../home/presentation/widgets/product_image.dart';
import '../../data/magazine_project_store.dart';
import '../../data/promo_brand_ad_models.dart';
import '../../data/promo_free_layers.dart';
import '../../data/promo_magazine_branding_store.dart';
import '../../data/promo_magazine_studio_models.dart';
import '../../data/promo_page_frame_models.dart';
import '../../data/promo_program_service.dart';
import '../../data/promo_white_bg_cutout.dart';
import '../../domain/product_search_filter.dart';
import '../providers/staff_session_providers.dart';
import 'magazine_program_sources.dart';
import 'magazine_program_sync.dart';
import '../screens/shelf_labels_screen.dart';

part 'promo_brand_zone_widgets.dart';
part 'promo_color_picker.dart';
part 'promo_price_tag_studio.dart';
part 'promo_card_geometry.dart';
part 'promo_flyer_badges.dart';
part 'promo_image_lightbox.dart';
part 'promo_magazine_history.dart';
part 'promo_magazine_launcher.dart';
part 'promo_magazine_program_sync.dart';
part 'promo_magazine_project_state.dart';
part 'promo_magazine_pickers.dart';
part 'promo_design_layers.dart';
part 'promo_page_frame_tools.dart';
part 'promo_page_frame_widgets.dart';
part 'promo_studio_layers.dart';
part 'promo_studio_bento.dart';
part 'promo_manual_card.dart';

/// Safeer Market branch line printed on every flyer page.
const _branchAddress =
    '77 شارع المهدي بن بركة متفرع من امتداد عباس العقاد - الحي السابع - مدينة نصر';

const _offerPriceRed = Color(0xFFD32F2F);
const _cardBorder = Color(0xFFE5E7EB);
const _titleNavy = Color(0xFF0F172A);

/// Preview scale for the center stage. Fit fills the pane; the other modes
/// keep the logical A4 canvas and let it scroll instead of shrinking.
enum _CanvasZoom {
  fit,

  /// Logical A4 canvas at `_zoomValue` (100% / 125% / 150% / slider /
  /// Ctrl+wheel), panned by dragging the background, Space or middle-click.
  manual,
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

double? _magazineListPrice(Product product) {
  final discount = product.discountPrice;
  if (discount != null && discount > 0 && discount < product.price) {
    return product.price;
  }
  return product.oldPrice;
}

/// Printed prices. With a weight unit, the 1 KG base is divided by it.
({double offer, double? list}) _cardPrices(
  Product product,
  PromoItemOverride? o,
) {
  final offer = _magazineOfferPrice(product);
  final list = _magazineListPrice(product);
  final unit = o?.weightDisplayUnit;
  if (o == null || unit == null) return (offer: offer, list: list);
  final baseList = o.baseOriginalPrice ?? list;
  return (
    offer: promoWeightPrice(
      o.baseOfferPrice ?? offer,
      unit,
      o.weightPriceRounding,
    ),
    list: baseList == null
        ? null
        : promoWeightPrice(baseList, unit, o.weightPriceRounding),
  );
}

final _scaleBarcode = RegExp(r'^2\d{12}$');

/// Sold by weight: flagged, scale barcode, kg unit, or «وزن» in the name.
bool _isWeightedItem(Product product, [PromoItemOverride? o]) {
  if (o?.weightDisplayUnit != null || product.isWeightBased) return true;
  final unit = product.unit.toLowerCase();
  if (unit.contains('كيلو') ||
      unit.contains('كجم') ||
      unit.contains('kg') ||
      unit.contains('وزن')) {
    return true;
  }
  if (product.name.contains('وزن')) return true;
  final barcode = product.barcode?.trim() ?? '';
  return _scaleBarcode.hasMatch(barcode);
}

/// Page defaults for the weight badge; cards override field by field.
class _WeightBadgeDefaults {
  const _WeightBadgeDefaults({
    this.visible = true,
    this.shape = PromoWeightBadgeShape.circle,
    this.corner,
    this.scale = 1,
    this.color = const Color(0xFFE31E24),
  });

  final bool visible;
  final PromoWeightBadgeShape shape;

  /// Null = across from the price tag.
  final PromoWeightBadgeCorner? corner;
  final double scale;
  final Color color;
}

_WeightBadgeDefaults _weightDefaultsFor(PageCustomOverride? page) {
  if (page == null) return const _WeightBadgeDefaults();
  return _WeightBadgeDefaults(
    visible: page.showWeights ?? true,
    shape: page.weightShape ?? PromoWeightBadgeShape.circle,
    corner: page.weightCorner,
    scale: page.weightScale ?? 1,
    color: page.weightColor ?? const Color(0xFFE31E24),
  );
}

typedef _OverridePatch = void Function(
  PromoItemOverride Function(PromoItemOverride) f, {
  bool live,
});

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
    this.bentoCols,
    this.centerHero = false,
    this.freeform = false,
    this.showWeights,
    this.weightShape,
    this.weightCorner,
    this.weightScale,
    this.weightColor,
    this.frame,
  });

  /// Company background, safe area and brand zones of this page.
  final PromoPageFrame? frame;

  /// «إظهار شارات الأوزان»; null = shown. Cards may override.
  final bool? showWeights;
  final PromoWeightBadgeShape? weightShape;
  final PromoWeightBadgeCorner? weightCorner;
  final double? weightScale;
  final Color? weightColor;

  /// Bento base columns (2–4) when the page layout is bento.
  final int? bentoCols;

  /// Bento: pin the first card centred at the top.
  final bool centerHero;

  /// «تحريك حر بالكامل»: cards keep x/y/w/h instead of the grid.
  final bool freeform;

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
      priceBadgeStyle == null &&
      bentoCols == null &&
      !centerHero &&
      !freeform &&
      showWeights == null &&
      weightShape == null &&
      weightCorner == null &&
      weightScale == null &&
      weightColor == null &&
      (frame == null || frame!.isEmpty);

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
    int? bentoCols,
    bool? centerHero,
    bool? freeform,
    bool? showWeights,
    PromoWeightBadgeShape? weightShape,
    PromoWeightBadgeCorner? weightCorner,
    double? weightScale,
    Color? weightColor,
    bool clearWeightStyle = false,
    bool clearWeightCorner = false,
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
    PromoPageFrame? frame,
    bool clearFrame = false,
  }) {
    return PageCustomOverride(
      frame: clearFrame ? null : (frame ?? this.frame),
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
      bentoCols: bentoCols ?? this.bentoCols,
      centerHero: centerHero ?? this.centerHero,
      freeform: freeform ?? this.freeform,
      showWeights: showWeights ?? this.showWeights,
      weightShape:
          clearWeightStyle ? null : (weightShape ?? this.weightShape),
      weightCorner: clearWeightStyle || clearWeightCorner
          ? null
          : (weightCorner ?? this.weightCorner),
      weightScale:
          clearWeightStyle ? null : (weightScale ?? this.weightScale),
      weightColor:
          clearWeightStyle ? null : (weightColor ?? this.weightColor),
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

/// Same HSV picker the magazine studio uses, for other admin print screens.
Future<Color?> showAdminHsvColorPicker(
  BuildContext context, {
  required Color initial,
  String title = 'تخصيص درجة اللون',
}) =>
    showPromoColorPicker(context, initial: initial, title: title);

/// Opens «إنشاء مجلة عروض». With [programs], pages come from those promo
/// programs in that order (program 1's pages, then program 2's, …) and more
/// programs can be added, removed or reordered inside the studio; otherwise
/// [products] are paginated as before until programs are picked.
///
/// With [chooseProject], saved projects are offered first («مشاريع مجلة
/// العروض»); opened for specific [programs], only drafts containing one of
/// them are offered.
Future<void> showPromotionalMagazineGenerator(
  BuildContext context, {
  required List<Product> products,
  DateTime? initialStart,
  DateTime? initialEnd,
  Map<String, int>? programPageOf,
  Map<int, String> programPageNotes = const {},
  Map<int, String> programPageNames = const {},
  List<MagazineProgramSource> programs = const [],
  bool chooseProject = true,
}) async {
  if (chooseProject) {
    final choice = await pickMagazineProject(
      context,
      programIds: [for (final p in programs) p.id],
    );
    if (choice == null || !context.mounted) return;
    final resumeId = choice.resumeProjectId;
    if (resumeId != null) return openMagazineProject(context, resumeId);
  }
  if (!context.mounted) return;
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _studioScaffold(_MagazineProgramsHost(
        products: products,
        initialStart: initialStart,
        initialEnd: initialEnd,
        programPageOf: programPageOf ?? const {},
        programPageNotes: programPageNotes,
        programPageNames: programPageNames,
        programs: programs,
      )),
    ),
  );
}

/// The studio route's own messenger, so its toasts show above the editor
/// instead of on the screen underneath.
Widget _studioScaffold(Widget host) =>
    ScaffoldMessenger(child: Scaffold(body: host));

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
    this.resumeProjectId,
  });

  final List<Product> products;
  final DateTime? initialStart;
  final DateTime? initialEnd;
  final Map<String, int> programPageOf;
  final Map<int, String> programPageNotes;
  final Map<int, String> programPageNames;
  final List<MagazineProgramSource> programs;

  /// Saved project to reopen exactly as it was (no page regeneration).
  final String? resumeProjectId;

  @override
  State<_MagazineProgramsHost> createState() => _MagazineProgramsHostState();
}

/// The open magazine project (survives program changes in the studio).
class _MagazineProjectSession {
  _MagazineProjectSession({
    required this.id,
    required this.title,
    this.persisted = false,
  });

  final String id;
  String title;

  /// Bumped when the host rebuilds the studio (program change), so the old
  /// studio does not save over the new one while it is disposed.
  int generation = 0;

  /// False until the first save creates the row.
  bool persisted;
  DateTime? savedAt;
  int? savedPageIndex;
}

/// Tests: serves program snapshots instead of Supabase (read-only).
@visibleForTesting
Future<MagazineProgramSource?> Function(String id)? debugMagazineProgramLoader;

Future<MagazineProgramSource?> _loadMagazineProgram(String id) async {
  final loader = debugMagazineProgramLoader;
  if (loader != null) return loader(id);
  final snapshot = await PromoProgramService().loadSnapshot(id);
  return snapshot == null ? null : MagazineProgramSource.fromSnapshot(snapshot);
}

String _defaultProjectTitle() =>
    'مجلة عروض ${DateFormat('yyyy/MM/dd').format(DateTime.now())}';

class _MagazineProgramsHostState extends State<_MagazineProgramsHost> {
  late List<MagazineProgramSource> _programs = [...widget.programs];
  MagazineProgramBundle? _bundle;
  final _edited = ValueNotifier<bool>(false);
  var _generation = 0;
  var _loading = false;

  /// The open studio; replaced only when the magazine is rebuilt.
  var _studioKey = GlobalKey<_PromoMagazineDialogState>();
  int? _skippedDuplicates;

  /// Barcode → product photo, fetched once per barcode for all programs.
  final _imageUrls = <String, String>{};
  final _imagesTried = <String>{};
  var _imagesReady = false;

  /// Magazine opened from loose products (no programs).
  late List<Product> _looseProducts = widget.products;
  late DateTime? _looseStart = widget.initialStart;
  late DateTime? _looseEnd = widget.initialEnd;
  late Map<String, int> _loosePageOf = widget.programPageOf;
  late Map<int, String> _looseNotes = widget.programPageNotes;
  late Map<int, String> _looseNames = widget.programPageNames;

  late final _codec = MagazineAssetCodec(MagazineProjectRepository.active);
  late final _MagazineProjectSession _session;

  /// Saved `studio` block for the first studio build after a resume.
  Map<String, dynamic>? _restoreStudio;
  String? _resumeError;
  String? _actor;

  @override
  void initState() {
    super.initState();
    final resumeId = widget.resumeProjectId;
    if (resumeId != null) {
      _session = _MagazineProjectSession(
        id: resumeId,
        title: _defaultProjectTitle(),
        persisted: true,
      );
      unawaited(_resume(resumeId));
    } else {
      _session = _MagazineProjectSession(
        id: newMagazineProjectId(),
        title: _defaultProjectTitle(),
      );
      unawaited(_hydrate(_programs));
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _actor ??= _activeStaffName(context);
  }

  @override
  void dispose() {
    _edited.dispose();
    super.dispose();
  }

  /// Opens a saved project straight from `state_json`: programs, photo urls
  /// and the studio come back as saved (images downloaded once).
  Future<void> _resume(String id) async {
    try {
      final project = await _codec.repository.load(id);
      if (project == null) {
        throw StateError('المشروع غير موجود أو تم حذفه');
      }
      final state = await _codec.hydrate(project.state);
      final host = _MagazineHostState.fromJson(_jsonMap(state['host']));
      final studio = _jsonMap(state['studio']);
      final last = _jsonInt(state['last_active_page_index']);
      if (last != null) studio['pageIndex'] = last;
      if (!mounted) return;
      setState(() {
        _session
          ..title = project.summary.title
          ..savedAt = project.summary.updatedAt
          ..savedPageIndex = last;
        _programs = host.programs;
        _imageUrls.addAll(host.imageUrls);
        _imagesTried.addAll(host.imageUrls.keys);
        if (host.programs.isEmpty) {
          _looseProducts = host.products;
          _looseStart = host.initialStart;
          _looseEnd = host.initialEnd;
          _loosePageOf = host.programPageOf;
          _looseNotes = host.programPageNotes;
          _looseNames = host.programPageNames;
        }
        _bundle = _programs.isEmpty
            ? null
            : combineMagazinePrograms(_programs, imageUrls: _imageUrls);
        _restoreStudio = studio;
        _imagesReady = true;
      });
    } catch (e) {
      debugPrint('magazine resume $id: $e');
      if (mounted) setState(() => _resumeError = '$e');
    }
  }

  Map<String, dynamic> _hostStateJson() {
    final barcodes = {
      for (final p in _programs)
        for (final l in p.lines) l.barcode.trim(),
    };
    return _MagazineHostState(
      programs: _programs,
      imageUrls: {
        for (final e in _imageUrls.entries)
          if (barcodes.contains(e.key)) e.key: e.value,
      },
      products: _looseProducts,
      initialStart: _programs.isEmpty ? _looseStart : null,
      initialEnd: _programs.isEmpty ? _looseEnd : null,
      programPageOf: _programs.isEmpty ? _loosePageOf : const {},
      programPageNotes: _programs.isEmpty ? _looseNotes : const {},
      programPageNames: _programs.isEmpty ? _looseNames : const {},
    ).toJson();
  }

  /// Magazine page → program id it comes from (programs laid out in order).
  Map<int, String> get _pageSources {
    final out = <int, String>{};
    var offset = 0;
    for (final program in _programs) {
      for (var page = 1; page <= program.pageSpan; page++) {
        out[offset + page] = program.id;
      }
      offset += program.pageSpan;
    }
    return out;
  }

  /// «تحديث الأسعار فقط»: latest retail / offer price per magazine product
  /// from the saved programs. Program lines are updated in place so the next
  /// save keeps them; nothing is rebuilt.
  Future<Map<String, ({double price, double? offer})>>
      _refreshProgramPrices() async {
    final out = <String, ({double price, double? offer})>{};
    final service = PromoProgramService();
    for (final program in _programs) {
      if (program.id == 'current') continue;
      final snapshot = await service.loadSnapshot(program.id);
      if (snapshot == null) continue;
      final fresh = {
        for (final line in snapshot.lines) line.productId ?? line.barcode: line,
      };
      for (final line in program.lines) {
        final id = line.productId ?? line.barcode;
        final latest = fresh[id];
        if (latest == null) continue;
        line
          ..retailPrice = latest.retailPrice
          ..offerPrice = latest.offerPrice;
        out[id] = (price: latest.retailPrice, offer: latest.offerPrice);
      }
    }
    return out;
  }

  /// «تحديث برامج العروض»: the open programs as saved now, plus photos for
  /// barcodes not fetched yet. Read-only.
  Future<({List<MagazineProgramSource> programs, Map<String, String> images})>
      _loadLatestPrograms() async {
    final latest = <MagazineProgramSource>[];
    for (final program in _programs) {
      if (program.id == 'current') continue;
      if (await _loadMagazineProgram(program.id) case final fresh?) {
        latest.add(fresh);
      }
    }
    await _fetchImages(latest);
    return (programs: latest, images: Map<String, String>.of(_imageUrls));
  }

  /// The studio re-laid its programs out (sync / add / remove / undo).
  void _programsChanged(List<MagazineProgramSource> next) {
    if (!mounted || identical(next, _programs)) return;
    setState(() {
      _programs = next;
      _skippedDuplicates = combineMagazinePrograms(next).skippedDuplicates;
    });
  }

  /// Fetches `image_url` for barcodes of [programs] not tried yet.
  Future<void> _fetchImages(
    List<MagazineProgramSource> programs, {
    bool showLoading = false,
  }) async {
    final eans = <String, String>{};
    for (final program in programs) {
      for (final line in program.lines) {
        final barcode = line.barcode.trim();
        if (barcode.isEmpty || _imagesTried.contains(barcode)) continue;
        eans[barcode] = line.itemEan?.trim() ?? '';
      }
    }
    if (eans.isEmpty) return;
    if (showLoading && mounted) setState(() => _imagesReady = false);
    try {
      final urls = await PromoProgramService()
          .fetchImageUrls(eans.keys, itemEans: eans)
          .timeout(const Duration(seconds: 12));
      _imageUrls.addAll(urls);
      _imagesTried.addAll(eans.keys);
    } catch (e) {
      debugPrint('magazine images: $e');
    }
  }

  /// Program lines have no photo; fetch `image_url` by barcode before the
  /// studio is built so cards never flash placeholders or reset mid-edit.
  Future<void> _hydrate(List<MagazineProgramSource> programs) async {
    await _fetchImages(programs, showLoading: true);
    if (!mounted) return;
    setState(() {
      _bundle = programs.isEmpty
          ? null
          : combineMagazinePrograms(programs, imageUrls: _imageUrls);
      _imagesReady = true;
    });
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
    _session.generation++;
    setState(() {
      _studioKey = GlobalKey<_PromoMagazineDialogState>();
      _skippedDuplicates = null;
      _restoreStudio = null;
      _programs = next;
      _bundle = next.isEmpty
          ? null
          : combineMagazinePrograms(next, imageUrls: _imageUrls);
      _generation++;
      _edited.value = false;
    });
    unawaited(_hydrate(next));
  }

  /// «اختيار برامج العروض»: the dialog returns the full ordered selection.
  Future<void> _add() async {
    final picked = await showDialog<List<String>>(
      context: context,
      builder: (_) => _MagazineProgramPickerDialog(
        selectedIds: [for (final p in _programs) p.id],
      ),
    );
    if (picked == null || !mounted) return;
    final current = [for (final p in _programs) p.id];
    if (picked.length == current.length &&
        Iterable<int>.generate(picked.length)
            .every((i) => picked[i] == current[i])) {
      return;
    }
    setState(() => _loading = true);
    final byId = {for (final p in _programs) p.id: p};
    final next = <MagazineProgramSource>[];
    String? error;
    try {
      for (final id in picked) {
        final existing = byId[id];
        if (existing != null) {
          next.add(existing);
          continue;
        }
        if (await _loadMagazineProgram(id) case final program?) {
          next.add(program);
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
    if (error == null) await _change(next);
  }

  Future<void> _remove(int index) =>
      _change([..._programs]..removeAt(index));

  Future<void> _move(int index, int delta) async {
    final target = index + delta;
    if (target < 0 || target >= _programs.length) return;
    final next = [..._programs];
    final item = next.removeAt(index);
    next.insert(target, item);
    await _change(next);
  }

  /// The open program-mode studio (programs change in place there).
  _PromoMagazineDialogState? get _liveStudio {
    final studio = _studioKey.currentState;
    if (studio == null || !studio.mounted || _programs.isEmpty) return null;
    return studio._programMode ? studio : null;
  }

  /// Applies the program list [next]: in the open studio only the pages of
  /// added / removed programs change (one undo step); without a studio, or
  /// when nothing would remain, the magazine is rebuilt as before.
  Future<void> _change(List<MagazineProgramSource> next) async {
    final studio = _liveStudio;
    if (studio == null || next.isEmpty) {
      if (!await _confirmRebuild() || !mounted) return;
      _apply(next);
      return;
    }
    final removed = [
      for (final p in _programs)
        if (!next.any((n) => n.id == p.id)) p,
    ];
    if (removed.isNotEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          key: const Key('confirm-remove-program'),
          title: const Text('إزالة برنامج من المجلة'),
          content: Text(
            'سيتم حذف صفحات ${removed.map((p) => p.shortLabel).join('، ')} '
            'فقط. باقي الصفحات وتصميمها لا يتغير (Ctrl+Z للتراجع). متابعة؟',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('confirm-remove-program-ok'),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حذف صفحاته'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    setState(() => _loading = true);
    await _fetchImages(next);
    if (!mounted) return;
    setState(() => _loading = false);
    final live = _liveStudio;
    if (live == null) return;
    final added = live._reshapePrograms(next, Map<String, String>.of(_imageUrls));
    live._showStudioMessage([
      if (added > 0) 'تمت إضافة $added صنف في صفحات جديدة بعد الصفحات الحالية',
      if (removed.isNotEmpty) 'تم حذف صفحات ${removed.length} برنامج فقط',
      if (added == 0 && removed.isEmpty) 'تم تحديث ترتيب البرامج',
    ].join(' • ') +
        ' — بدون المساس بباقي التصميم. اضغط حفظ المشروع لتثبيت التعديلات');
  }

  @override
  Widget build(BuildContext context) {
    final bundle = _bundle;
    final bar = _MagazineProgramBar(
      programs: _programs,
      loading: _loading,
      skippedDuplicates:
          _skippedDuplicates ?? bundle?.skippedDuplicates ?? 0,
      onAdd: () => unawaited(_add()),
      onRemove: (i) => unawaited(_remove(i)),
      onMove: (i, delta) => unawaited(_move(i, delta)),
    );
    final resumeError = _resumeError;
    if (resumeError != null) {
      return Material(
        color: const Color(0xFFF3F4F6),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 40, color: Colors.red),
              const SizedBox(height: 10),
              Text(
                'تعذّر فتح المجلة المحفوظة: $resumeError',
                textDirection: TextDirection.rtl,
                textAlign: TextAlign.center,
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 14),
              FilledButton(
                key: const Key('magazine-resume-back'),
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('رجوع'),
              ),
            ],
          ),
        ),
      );
    }
    if (!_imagesReady) {
      return Material(
        color: const Color(0xFFF3F4F6),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 14),
              Text(
                widget.resumeProjectId != null
                    ? 'جاري فتح المجلة المحفوظة…'
                    : 'جاري تحميل صور الأصناف…',
                textDirection: TextDirection.rtl,
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ],
          ),
        ),
      );
    }
    final restore = _restoreStudio;
    if (bundle == null) {
      return _PromoMagazineDialog(
        key: ValueKey(_generation),
        products: _looseProducts,
        initialStart: _looseStart,
        initialEnd: _looseEnd,
        programPageOf: _loosePageOf,
        programPageNotes: _looseNotes,
        programPageNames: _looseNames,
        programBar: bar,
        edited: _edited,
        project: _session,
        projectAssets: _codec,
        projectActor: _actor,
        restoreState: restore,
        startDirty: _generation > 0,
        hostState: _hostStateJson,
      );
    }
    return _PromoMagazineDialog(
      key: _studioKey,
      products: bundle.products,
      initialStart: bundle.startAt,
      initialEnd: bundle.endAt,
      programPageOf: bundle.pageOf,
      programPageNotes: bundle.pageNotes,
      programPageNames: bundle.pageNames,
      programPageOrigins: bundle.pageOrigins,
      programBar: bar,
      edited: _edited,
      project: _session,
      projectAssets: _codec,
      projectActor: _actor,
      restoreState: restore,
      startDirty: _generation > 0,
      hostState: _hostStateJson,
      programIds: [for (final p in _programs) p.id],
      programLabels: [for (final p in _programs) p.label],
      programPageSourceIds: _pageSources,
      onRefreshPrices: _refreshProgramPrices,
      programs: _programs,
      onLoadLatestPrograms: _loadLatestPrograms,
      onProgramsChanged: _programsChanged,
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
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: const Color(0xFFF5F7FF),
        border: Border.all(color: const Color(0xFFC7D2FE)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FilledButton.icon(
            key: const Key('magazine-program-add'),
            onPressed: loading ? null : onAdd,
            icon: loading
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.add_rounded, size: 18),
            label: const Text('اختيار برامج العروض'),
            style: FilledButton.styleFrom(backgroundColor: ink),
          ),
          const SizedBox(height: 8),
          if (programs.isEmpty)
            const Text(
              'لا يوجد برنامج — الأصناف المحددة فقط',
              style: TextStyle(color: Color(0xFF6B7280), fontSize: 12),
            ),
          for (var i = 0; i < programs.length; i++) ...[
            if (i > 0) const SizedBox(height: 4),
            _chip(i),
          ],
          if (skippedDuplicates > 0)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Tooltip(
                message: 'الصنف يظهر مرة واحدة: في أول برنامج يحتويه',
                child: Text(
                  'تجاهل $skippedDuplicates صنف مكرر',
                  style: const TextStyle(
                      fontSize: 12, color: Color(0xFFB45309)),
                ),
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
        children: [
          Expanded(
            child: Tooltip(
              message: '${program.label} • ${program.pageSpan} صفحة',
              child: Text(
                '${i + 1}. ${program.label}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontWeight: FontWeight.w700, fontSize: 12),
              ),
            ),
          ),
          action(Icons.arrow_upward_rounded, 'تقديم',
              i > 0 ? () => onMove(i, -1) : null),
          action(Icons.arrow_downward_rounded, 'تأخير',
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

  final List<String> selectedIds;

  @override
  State<_MagazineProgramPickerDialog> createState() =>
      _MagazineProgramPickerDialogState();
}

class _MagazineProgramPickerDialogState
    extends State<_MagazineProgramPickerDialog> {
  final _query = TextEditingController();
  late final Future<List<PromoProgramFilterOption>> _future = Future(
      () => PromoProgramService().listProgramsForMagazineFilter(limit: 200));

  /// Ticked program ids in magazine order (current programs first).
  late final List<String> _picked = [...widget.selectedIds];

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
      title: const Text('اختيار برامج العروض'),
      content: SizedBox(
        width: 520,
        height: 520,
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
                    children: [for (final p in list) _tile(p)],
                  );
                },
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _picked.isEmpty
                  ? 'لم يتم اختيار أي برنامج'
                  : 'المختار: ${_picked.length} برنامج — صفحات كل برنامج تظهر بنفس ترتيبها',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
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
          onPressed: () => Navigator.pop(context, List.of(_picked)),
          child: const Text('تطبيق'),
        ),
      ],
    );
  }

  Widget _tile(PromoProgramFilterOption p) {
    final order = _picked.indexOf(p.id);
    return CheckboxListTile(
      key: Key('magazine-program-option-${p.id}'),
      dense: true,
      controlAffinity: ListTileControlAffinity.leading,
      value: order >= 0,
      onChanged: (v) => setState(() {
        if (v == true) {
          _picked.add(p.id);
        } else {
          _picked.remove(p.id);
        }
      }),
      title: Text(
        p.fujitsuPromId == null
            ? 'مسودة — ${p.description.isEmpty ? 'برنامج ترويج' : p.description}'
            : '#${p.fujitsuPromId} — ${p.description.isEmpty ? 'برنامج ترويج' : p.description}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w800),
      ),
      subtitle: Text(
        '${_statusLabel(p.status)} • ${p.itemCount} صنف • ${p.pageCount} صفحة',
      ),
      secondary: order >= 0
          ? CircleAvatar(
              radius: 12,
              child: Text('${order + 1}', style: const TextStyle(fontSize: 11)),
            )
          : null,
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
    this.subPage = 0,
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
    int subPage = 0,
  }) : this._(
          isCover: false,
          products: products,
          halfHero: halfHero,
          categoryLabel: categoryLabel,
          programPage: programPage,
          subPage: subPage,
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

  /// Continuation index when a program page is split into several pages.
  final int subPage;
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
      margin: const EdgeInsets.only(bottom: 6),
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
    this.project,
    this.projectAssets,
    this.projectActor,
    this.restoreState,
    this.startDirty = false,
    this.hostState,
    this.programIds = const [],
    this.programLabels = const [],
    this.programPageSourceIds = const {},
    this.onRefreshPrices,
    this.programs = const [],
    this.onLoadLatestPrograms,
    this.onProgramsChanged,
    super.key,
  });

  /// Programs the pages come from; the studio owns them from here on
  /// («تحديث برامج العروض» / add / remove re-lay them out in place).
  final List<MagazineProgramSource> programs;

  /// Latest saved version of the open programs plus barcode → photo.
  final Future<
          ({List<MagazineProgramSource> programs, Map<String, String> images})>
      Function()? onLoadLatestPrograms;

  /// The studio changed its program list (sync / undo); the host keeps it
  /// for the program bar and the project save.
  final ValueChanged<List<MagazineProgramSource>>? onProgramsChanged;

  /// Saved project this studio edits («حفظ واستكمال مشاريع المجلة»).
  final _MagazineProjectSession? project;
  final MagazineAssetCodec? projectAssets;

  /// Active staff name for created_by / updated_by.
  final String? projectActor;

  /// Saved `studio` block: restored instead of loading defaults.
  final Map<String, dynamic>? restoreState;

  /// Programs changed in the host: the rebuilt magazine is unsaved.
  final bool startDirty;
  final Map<String, dynamic> Function()? hostState;
  final List<String> programIds;
  final List<String> programLabels;

  /// Magazine program page → source program id.
  final Map<int, String> programPageSourceIds;

  /// «تحديث الأسعار فقط» in program mode: product id → latest prices.
  final Future<Map<String, ({double price, double? offer})>> Function()?
      onRefreshPrices;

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

  /// «إظهار رقم الصفحة على التصميم»; off by default (no strip at all).
  var _showPageNumber = false;
  var _preferDesignedCover = false;
  var _separateCategoriesByPage = false;

  /// Auto «قسم: …» title on pages; custom page titles always show.
  var _showCategoryHeader = false;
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

  /// Studio-only cards. Not in [_orderedProducts], so pagination stays put.
  final _manualProducts = <Product>[];
  final _manualBind = <String, _ManualBind>{};
  var _manualDialogOpen = false;
  void Function(Uint8List bytes)? _manualImagePaste;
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
  final _cardTitleFocus = FocusNode(debugLabel: 'card-title');
  final _layerTextFocus = FocusNode(debugLabel: 'layer-text');

  /// Window paste / drop listener for card photos (web only).
  VoidCallback? _stopImagePaste;

  /// Ctrl+V adds next to the card's own photos instead of replacing them.
  bool _pasteAppend = false;
  String? _imageNotice;

  /// Card open in «بيانات وتعديل الكارت»; pastes go there first.
  String? _quickEditId;

  /// Bumped on every studio rebuild so the quick editor dialog follows.
  final _studioTick = ValueNotifier<int>(0);

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _studioTick.value++;
  }

  /// Project save state: unsaved edits, a save in flight, last error.
  var _projectDirty = false;
  var _projectArmed = false;
  var _projectSaving = false;
  String? _projectSaveError;
  Future<bool>? _saveInFlight;
  var _exitConfirmed = false;

  /// Selected brand zone of the current page («إعدادات المنطقة المحددة»).
  int? _frameZone;

  /// «لصق خلفية»: the next Ctrl+V image goes to this page / zone.
  ({int page, int? zone})? _bgPasteTarget;

  /// Selected company design image of the current page (dashed box).
  String? _designLayerId;

  /// Non-printable magnetic guides while a card is dragged by «✥».
  final _cardGuides = ValueNotifier<List<PromoSnapGuide>>(const []);
  Timer? _nudgeCommit;

  /// Live drag previews: only the listening overlay / card / layer repaints
  /// while the pointer moves; the model is committed once on release.
  final _cardDrag = ValueNotifier<PromoCardDrag?>(null);

  /// Live box of the card being moved / resized on the absolute canvas.
  final _cardRectDrag = ValueNotifier<PromoCardRectDrag?>(null);
  final _designDrag = ValueNotifier<PromoDesignLayer?>(null);
  final _framePreview = ValueNotifier<PromoPageFrame?>(null);

  /// Bumped when the save status changes (status pill / exit guard).
  final _saveTick = ValueNotifier<int>(0);
  PromoWeightUnit _pageWeightUnit = PromoWeightUnit.g250;
  PromoPriceRounding _pageWeightRounding = PromoPriceRounding.none;

  /// Non-weighted cards the user switched to weight pricing.
  final Set<String> _weightPricingOpen = {};
  String? _lastTapId;
  DateTime? _lastTapAt;
  final _canvasPanLock = ValueNotifier<bool>(false);
  final _activeDragPixelDelta = ValueNotifier<Offset>(Offset.zero);
  final _activeResizeScaleMultiplier = ValueNotifier<double>(1);
  final _gestureLeaderId = ValueNotifier<String?>(null);

  /// Program mode: product id → program page / continuation page. Starts as
  /// the program layout; «نقل» / «تقسيم الصفحة» edit it (magazine only).
  late final Map<String, int> _progPageOf = {...widget.programPageOf};
  final _progSub = <String, int>{};

  /// Program mode: the programs as laid out now and their page numbering.
  late List<MagazineProgramSource> _programs = widget.programs;
  late MagazineProgramLayout _progLayout = magazineProgramLayout(_programs);

  /// Products added after the studio opened (sync / added programs), so
  /// undo / redo can bring them back.
  final _catalog = <String, Product>{};

  Map<int, String> get _progNotes =>
      _programs.isEmpty ? widget.programPageNotes : _progLayout.notes;
  Map<int, String> get _progNames =>
      _programs.isEmpty ? widget.programPageNames : _progLayout.names;
  Map<int, String> get _progOrigins =>
      _programs.isEmpty ? widget.programPageOrigins : _progLayout.origins;
  Map<int, String> get _progSources =>
      _programs.isEmpty ? widget.programPageSourceIds : _progLayout.sources;

  /// Free text / price / image layers per magazine page index.
  final _pageLayers = <int, List<PromoFreeLayer>>{};

  /// Pages kept in the studio but skipped by viewer / PNG / PDF / print.
  final _hiddenPages = <int>{};
  String? _selectedLayerId;
  Timer? _layerSaveTimer;

  /// Price-transfer «ختم» queue: product waiting for a click on the page.
  String? _stampProductId;
  int? _stampSourcePage;
  var _stampQuery = '';
  var _stampPageQuery = '';
  var _stampStyle = PromoPriceBadgeStyle.minimal;
  var _stampScale = 1.0;

  /// Look of new price stamps («نسخ هذا التنسيق لكل أسعار الصفحة» sets it).
  var _stampTag = PromoPriceTagStyle.none;

  /// «إزالة الأصناف المنقولة من الصفحة الأصلية تلقائياً».
  var _stampTransfer = true;

  /// Inspector sections the user opened / closed, by title.
  final _accordionOpen = <String, bool>{};

  /// Source-page items ticked for «إنزال المحدد للديزاين».
  final _stampChecked = <String>{};

  /// Ctrl / Shift + click price stamps selected with [_selectedLayerId].
  final _selectedLayerIds = <String>{};
  final _layerDrag = ValueNotifier<PromoLayerDrag?>(null);

  /// «خلفية منطقة الأصناف» picked on the canvas (Ctrl+V target).
  var _contentBgSelected = false;

  /// «هذه الصفحة فقط» (default) vs «كل الصفحات» for layout / style / merge.
  var _scopeAllPages = false;
  var _inspectorTab = 0;
  var _rightCollapsed = false;
  var _itemsQuery = '';
  var _snapFree = true;

  /// Zoom used when not in «ملاءمة».
  var _zoomValue = 1.0;
  final _canvasTransform = TransformationController();
  var _spaceHeld = false;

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
    for (final page in _progPageOf.values) {
      if (page > last) last = page;
    }
    for (final page in [..._progNotes.keys, ..._progNames.keys]) {
      if (page > last) last = page;
    }
    final byPage = <int, Map<int, List<Product>>>{};
    for (final p in items) {
      final page = _progPageOf[p.id] ?? 1;
      ((byPage[page] ??= {})[_progSub[p.id] ?? 0] ??= []).add(p);
    }
    final out = <_FlyerPageModel>[];
    for (var page = 1; page <= last; page++) {
      final subs = byPage[page];
      if (subs == null || subs.isEmpty) {
        out.add(_FlyerPageModel.promoBlank(
          categoryLabel: 'صفحة $page',
          programPage: page,
        ));
        continue;
      }
      for (final sub in subs.keys.toList()..sort()) {
        out.add(_FlyerPageModel.products(
          subs[sub]!,
          programPage: page,
          subPage: sub,
        ));
      }
    }
    return out;
  }

  String? _designerNoteFor(List<_FlyerPageModel> pages, int index) {
    if (index < 0 || index >= pages.length) return null;
    final page = pages[index].programPage;
    if (page == null) return null;
    final note = _progNotes[page]?.trim();
    return note == null || note.isEmpty ? null : note;
  }

  String? _programPageNameFor(List<_FlyerPageModel> pages, int index) {
    if (index < 0 || index >= pages.length) return null;
    final page = pages[index].programPage;
    if (page == null) return null;
    final name = _progNames[page]?.trim();
    return name == null || name.isEmpty ? null : name;
  }

  String? _programOriginFor(List<_FlyerPageModel> pages, int index) {
    if (index < 0 || index >= pages.length) return null;
    final page = pages[index].programPage;
    return page == null ? null : _progOrigins[page];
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
    final pages = _builtPages;
    if (pages.isNotEmpty || _manualProducts.isEmpty) return pages;
    // A magazine with only manual cards still needs a page to hold them.
    if (_page1Layout == PromoMagazinePage1Layout.fullCover) {
      return const [
        _FlyerPageModel.cover(),
        _FlyerPageModel.products([]),
      ];
    }
    return const [_FlyerPageModel.products([])];
  }

  List<_FlyerPageModel> get _builtPages {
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
    final base = _baseProductsForPage(index, model);
    if (_manualProducts.isEmpty || model.isCover) return base;
    final extra = _manualsOnPage(index, _pages);
    if (extra.isEmpty) return base;
    final seen = {for (final p in base) p.id};
    return [
      ...base,
      for (final p in extra)
        if (seen.add(p.id)) p,
    ];
  }

  List<Product> _baseProductsForPage(int index, _FlyerPageModel model) {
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
    if (!_showCategoryHeader) return null;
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
    _stopImagePaste =
        WebImagePaste.listen(_onPastedImage, onText: _onPastedText);
    _start = widget.initialStart;
    _end = widget.initialEnd;
    _untilStock = _start == null && _end == null;
    if (_programMode && _page1Layout == PromoMagazinePage1Layout.halfCover) {
      _page1Layout = PromoMagazinePage1Layout.standard;
    }
    _orderedProducts = _sortedProducts;
    final restore = widget.restoreState;
    if (restore != null) {
      // Saved project: exactly as saved, no regenerated pages or defaults.
      _restoreStudioState(restore);
      unawaited(_measureBrandingAspects());
    } else {
      _ensureKeys();
      unawaited(_loadBranding());
      unawaited(_loadStudioPrefs());
      if (widget.project == null) {
        unawaited(_loadBrandPages());
        unawaited(_loadLayers());
      }
      if (widget.initialStart == null && widget.initialEnd == null) {
        unawaited(_loadDefaultPeriod());
      }
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_materializeRects()) setState(() {});
      _pushHistory();
      _studioFocusNode.requestFocus();
      _projectArmed = true;
      if (widget.startDirty) _markDirty();
    });
  }

  Future<void> _measureBrandingAspects() async {
    final header = _branding.headerBytes;
    final footer = _branding.footerBytes;
    double? headerAspect;
    double? footerAspect;
    try {
      if (header != null) {
        headerAspect = _clampHeaderAspect((await _readImageAspect(header)).$2);
      }
      if (footer != null) {
        footerAspect = _clampHeaderAspect((await _readImageAspect(footer)).$2);
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _globalHeaderAspect = headerAspect;
      _globalFooterAspect = footerAspect;
    });
    if (_materializeRects()) setState(() {});
  }

  @override
  void dispose() {
    _styleSaveTimer?.cancel();
    _overrideSaveTimer?.cancel();
    _brandSaveTimer?.cancel();
    _historyDebounce?.cancel();
    _nudgeCommit?.cancel();
    _cardGuides.dispose();
    _cardDrag.dispose();
    _cardRectDrag.dispose();
    _designDrag.dispose();
    _framePreview.dispose();
    _layerDrag.dispose();
    WebUnloadGuard.set(this, false);
    _saveTick.dispose();
    if (_layerSaveTimer?.isActive ?? false) {
      _layerSaveTimer!.cancel();
      if (widget.project == null) {
        unawaited(PromoFreeLayerStore.saveLayers(_pageLayers));
        unawaited(PromoFreeLayerStore.saveHidden(_hiddenPages));
      }
    }
    _canvasTransform.dispose();
    _studioFocusNode.dispose();
    _cardTitleFocus.dispose();
    _layerTextFocus.dispose();
    _stopImagePaste?.call();
    _studioTick.dispose();
    _canvasPanLock.dispose();
    _activeDragPixelDelta.dispose();
    _activeResizeScaleMultiplier.dispose();
    _gestureLeaderId.dispose();
    if (_brandDirty && widget.project == null) _enqueueBrandSave();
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
      pageLayers: {
        for (final e in _pageLayers.entries)
          e.key: List<PromoFreeLayer>.from(e.value),
      },
      hiddenPages: Set<int>.from(_hiddenPages),
      progPageOf: Map<String, int>.from(_progPageOf),
      progSub: Map<String, int>.from(_progSub),
      programs: _programs,
      products: List<Product>.unmodifiable(_orderedProducts),
      manualProducts: List<Product>.unmodifiable(_manualProducts),
      manualBind: Map<String, _ManualBind>.from(_manualBind),
    );
  }

  void _applyHistory(_MagazineHistorySnapshot snap) {
    final byId = <String, Product>{
      ..._catalog,
      for (final product in widget.products) product.id: product,
      for (final product in _orderedProducts) product.id: product,
      for (final product in snap.products) product.id: product,
    };
    _orderedProducts = [
      for (final id in snap.orderedProductIds)
        if (byId[id] != null) byId[id]!,
    ];
    // Keep any products not listed (shouldn't happen) at the end. Program
    // snapshots list every product (a removed program's items stay out).
    final seen = snap.orderedProductIds.toSet();
    for (final product
        in snap.programs.isEmpty ? widget.products : const <Product>[]) {
      if (!seen.contains(product.id) &&
          !_orderedProducts.any((p) => p.id == product.id)) {
        _orderedProducts.add(product);
      }
    }
    if (snap.programs.isNotEmpty && !identical(snap.programs, _programs)) {
      _setPrograms(snap.programs);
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
    _pageLayers
      ..clear()
      ..addAll({
        for (final e in snap.pageLayers.entries)
          e.key: List<PromoFreeLayer>.from(e.value),
      });
    _hiddenPages
      ..clear()
      ..addAll(snap.hiddenPages);
    if (snap.progPageOf.isNotEmpty) {
      _progPageOf
        ..clear()
        ..addAll(snap.progPageOf);
    }
    _progSub
      ..clear()
      ..addAll(snap.progSub);
    _manualProducts
      ..clear()
      ..addAll(snap.manualProducts);
    _manualBind
      ..clear()
      ..addAll(snap.manualBind);
    _ensureKeys();
    _clampPageIndex();
    _scheduleLayerSave();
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
    if (_history.length > 1) {
      widget.edited?.value = true;
      _markDirty();
    }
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
    if (_materializeRects()) setState(() {});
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
    // A new project starts clean: only global style / theme carry over.
    final standalone = widget.project == null;
    final savedPages = standalone
        ? await PromoMagazineStudioStore.loadSavedPages()
        : <String>{};
    final overrides = standalone
        ? await PromoMagazineStudioStore.loadOverrides()
        : const <String, PromoItemOverride>{};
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
    if (_materializeRects()) setState(() {});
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
    if (widget.project != null) {
      _markDirty();
      return;
    }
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
    final la = _pageLayers.remove(a);
    final lb = _pageLayers.remove(b);
    if (lb != null) _pageLayers[a] = lb;
    if (la != null) _pageLayers[b] = la;
    final ha = _hiddenPages.remove(a);
    final hb = _hiddenPages.remove(b);
    if (hb) _hiddenPages.add(a);
    if (ha) _hiddenPages.add(b);
    if (la != null || lb != null || ha || hb) _scheduleLayerSave();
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

  /// Moves page-indexed studio state (layers, hidden flags, page overrides,
  /// brand pages) for pages ≥ [from] by [delta] after pages are inserted.
  void _shiftPageStateFrom(int from, int delta) {
    if (delta == 0) return;
    Map<int, T> shift<T>(Map<int, T> src) => {
          for (final e in src.entries)
            (e.key >= from ? e.key + delta : e.key): e.value,
        };
    final layers = shift(_pageLayers);
    _pageLayers
      ..clear()
      ..addAll(layers);
    final overrides = shift(_pageOverrides);
    _pageOverrides
      ..clear()
      ..addAll(overrides);
    final brand = shift(_brandPages);
    _brandPages
      ..clear()
      ..addAll(brand);
    final hidden = {
      for (final i in _hiddenPages) i >= from ? i + delta : i,
    };
    _hiddenPages
      ..clear()
      ..addAll(hidden);
    _shiftManualPages(from, delta);
    _scheduleBrandSave();
    _scheduleLayerSave();
  }

  void _reindexBrandAfterRemove(int removed) {
    if (_pageLayers.isNotEmpty || _hiddenPages.isNotEmpty) {
      final layers = <int, List<PromoFreeLayer>>{
        for (final e in _pageLayers.entries)
          if (e.key != removed) (e.key > removed ? e.key - 1 : e.key): e.value,
      };
      _pageLayers
        ..clear()
        ..addAll(layers);
      final hidden = {
        for (final i in _hiddenPages)
          if (i != removed) i > removed ? i - 1 : i,
      };
      _hiddenPages
        ..clear()
        ..addAll(hidden);
      _scheduleLayerSave();
    }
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
    _reindexManualPagesAfterRemove(removed);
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
    if (widget.project != null) {
      _markDirty();
      return;
    }
    _overrideSaveTimer?.cancel();
    _overrideSaveTimer = Timer(const Duration(milliseconds: 350), () {
      unawaited(PromoMagazineStudioStore.saveOverrides(_itemOverrides));
    });
  }

  void _persistMagazineDraft() {
    _markDirty();
    _scheduleLayerSave();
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

  // ─────────── Company background, safe area, brand zones ───────────

  /// Normal product pages only (not the cover or ready-made posters).
  bool _canFramePage(int page) {
    final pages = _pages;
    if (page < 0 || page >= pages.length) return false;
    final p = pages[page];
    return !p.isCover && !p.halfHero && !_brandConfig(page).layout.isBrandAd;
  }

  PromoPageFrame _frameOf(int page) =>
      _pageOverrides[page]?.frame ?? const PromoPageFrame();

  void _putFrame(int page, PromoPageFrame frame) {
    final o = _pageOverrides[page] ?? const PageCustomOverride();
    final next =
        frame.isEmpty ? o.copyWith(clearFrame: true) : o.copyWith(frame: frame);
    if (next.isBlank) {
      _pageOverrides.remove(page);
    } else {
      _pageOverrides[page] = next;
    }
  }

  /// Sidebar edit: one undo step.
  void _editFrame(int page, PromoPageFrame Function(PromoPageFrame f) patch) {
    setState(() {
      final before = _frameOf(page);
      final after = patch(before);
      _putFrame(page, after);
      // Safe area / split / last-row alignment are layout choices: re-lay
      // the cards out. Design images and backgrounds leave cards alone.
      final relayout = before.safeTop != after.safeTop ||
          before.safeBottom != after.safeBottom ||
          before.safeLeft != after.safeLeft ||
          before.safeRight != after.safeRight ||
          before.split != after.split ||
          before.lastRowAlign != after.lastRowAlign ||
          before.hideDefaultHeaderFooter != after.hideDefaultHeaderFooter ||
          !_sameRatios(before.ratios, after.ratios);
      if (relayout) _materializeRects(force: true, only: [page]);
    });
    _pushHistory();
    _markDirty();
  }

  static bool _sameRatios(List<double> a, List<double> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Keyboard nudge of a design image (history on a short pause).
  void _frameLive(int page, PromoPageFrame frame) =>
      setState(() => _putFrame(page, frame));

  /// End of a guide / divider / design drag or slider: one rebuild, one
  /// undo step; then the live preview is dropped.
  void _commitFrame(int page, PromoPageFrame frame) {
    _editFrame(page, (_) => frame);
    _framePreview.value = null;
    _designDrag.value = null;
  }

  /// Product area of page [i] in page pixels (same bands [_FlyerPage] draws).
  Rect _productAreaOf(int i, _FlyerPageModel model) {
    final o = _pageOverrides[i];
    final frame = o?.frame;
    final chrome = !(frame?.hideDefaultHeaderFooter ?? false);
    final headerBytes =
        o?.headerBytes ?? _themeCustom.headerBytes ?? _branding.headerBytes;
    final headerAspect = o?.headerBytes != null
        ? o?.headerAspect
        : (_themeCustom.headerBytes != null ? null : _globalHeaderAspect);
    final footerBytes =
        o?.footerBytes ?? _themeCustom.footerBytes ?? _branding.footerBytes;
    final footerAspect = o?.footerBytes != null
        ? o?.footerAspect
        : (_themeCustom.footerBytes != null ? null : _globalFooterAspect);
    final label = _labelForPage(i, model);
    return promoProductArea(
      chrome: chrome,
      halfHero: model.halfHero,
      customHeader: headerBytes != null && !model.halfHero,
      headerAspect: headerAspect,
      customFooter: footerBytes != null,
      footerAspect: footerAspect,
      sectionPill: chrome && label != null && label.trim().isNotEmpty,
      pageLabel: _showPageNumber,
      frame: frame,
    );
  }

  /// Grid boxes for every card of page [i] as the layout draws them now.
  Map<String, Rect> _layoutRectsOf(int i, List<_FlyerPageModel> pages) {
    final model = pages[i];
    if (model.isCover || _brandConfig(i).layout.isBrandAd) return const {};
    final items = _renderSlots(i, model);
    final o = _pageOverrides[i];
    final layout = o?.layout ?? _style.layout;
    final frame = o?.frame;
    final area = _productAreaOf(i, model);
    final gap = (o?.gridGap ?? _style.gridGap).px;
    Map<String, Rect> grid(List<Product> list, Rect box, PromoRowAlign align) =>
        promoLayoutCardRects(
          products: list,
          overrides: _itemOverrides,
          layout: layout,
          halfHero: model.halfHero,
          freeform: o?.freeform ?? false,
          bentoCols: (o?.bentoCols ?? layout.cols).clamp(1, 6),
          centerHero: o?.centerHero ?? false,
          gap: gap,
          area: box,
          align: align,
        );
    if (frame == null || frame.split == PromoZoneSplit.none) {
      return grid(items, area, frame?.lastRowAlign ?? PromoRowAlign.center);
    }
    // Company zones: lay each zone out inside its own box (logo strip and
    // zone padding included).
    final safe = area.inflate(0); // padding removed below
    final safeBox = Rect.fromLTRB(
        safe.left - 16, safe.top - 12, safe.right + 16, safe.bottom + 14);
    final zones = promoZoneRects(
        frame.split, frame.ratios, safeBox.size, frame.zoneGap);
    final byId = {for (final p in items) p.id: p};
    final buckets = frame.bucket([for (final p in items) p.id]);
    final out = <String, Rect>{};
    for (var z = 0; z < zones.length && z < buckets.length; z++) {
      final zone = frame.zoneAt(z);
      final r = zones[z].shift(safeBox.topLeft);
      final logo = zone.hasLogoStrip ? r.height * zone.logoHeight : 0.0;
      final inner = Rect.fromLTRB(
        r.left + r.width * zone.padSide,
        r.top + logo + r.height * zone.padTop,
        r.right - r.width * zone.padSide,
        r.bottom - r.height * zone.padBottom,
      );
      final list = [
        for (final id in buckets[z])
          if (byId[id] case final p?) p,
      ];
      if (list.isEmpty) continue;
      final zgap = gap.clamp(3.0, 10.0);
      final hero = zone.heroFirst && list.length > 2;
      final slots = list.length + (hero ? 1 : 0);
      final cols = zone.columns > 0
          ? zone.columns
          : promoAutoColumns(slots, inner.width, inner.height, gap: zgap);
      out.addAll(promoLayoutCardRects(
        products: list,
        overrides: {
          for (final p in list)
            p.id: (p.id == list.first.id && hero)
                ? (_itemOverrides[p.id] ?? const PromoItemOverride())
                    .copyWith(hero: true)
                : (_itemOverrides[p.id] ?? const PromoItemOverride())
                    .copyWith(hero: false),
        },
        layout: PromoFlyerLayout.standard9,
        halfHero: false,
        freeform: false,
        bentoCols: cols,
        centerHero: false,
        gap: zgap,
        area: inner,
        align: zone.lastRowAlign ?? frame.lastRowAlign,
      ));
      // uniform() uses layout.cols (3); zones may differ, so redo directly.
      out.removeWhere((id, _) => list.any((p) => p.id == id));
      final rowsList = <List<({Product p, int span})>>[];
      var row = <({Product p, int span})>[];
      var used = 0;
      for (var k = 0; k < list.length; k++) {
        final span = hero && k == 0 ? math.min(2, cols) : 1;
        if (used > 0 && used + span > cols) {
          rowsList.add(row);
          row = [];
          used = 0;
        }
        row.add((p: list[k], span: span));
        used += span;
        if (used >= cols) {
          rowsList.add(row);
          row = [];
          used = 0;
        }
      }
      if (row.isNotEmpty) rowsList.add(row);
      final rowH = (inner.height - (rowsList.length - 1) * zgap) /
          math.max(1, rowsList.length);
      for (var rI = 0; rI < rowsList.length; rI++) {
        final rects = _promoRowRects(
          inner,
          [for (final c in rowsList[rI]) c.span],
          cols,
          zgap,
          inner.top + rI * (rowH + zgap),
          rowH,
          zone.lastRowAlign ?? frame.lastRowAlign,
        );
        for (var c = 0; c < rects.length; c++) {
          out[rowsList[rI][c].p.id] = rects[c];
        }
      }
    }
    return out;
  }

  /// Gives every card without a stored box one (once). Cards already placed
  /// keep theirs; new cards take a free slot. No history, no dirty flag.
  bool _materializeRects({bool force = false, Iterable<int>? only}) {
    final pages = _pages;
    var changed = false;
    for (var i = 0; i < pages.length; i++) {
      if (only != null && !only.contains(i)) continue;
      final items = _renderSlots(i, pages[i]);
      if (items.isEmpty) continue;
      final missing = [
        for (final p in items)
          if (force || !(_itemOverrides[p.id]?.hasRect ?? false)) p,
      ];
      if (missing.isEmpty) continue;
      final layout = _layoutRectsOf(i, pages);
      if (layout.isEmpty) continue;
      final area = _productAreaOf(i, pages[i]);
      final taken = <Rect>[
        for (final p in items)
          if (!missing.contains(p)) promoCardRectPx(_itemOverrides[p.id]!),
      ];
      for (final p in missing) {
        final o = _itemOverrides[p.id] ?? const PromoItemOverride();
        Rect? rect = force || taken.isEmpty ? layout[p.id] : null;
        rect ??= promoFreeCardSlot(taken, layout.values.toList(), area);
        final scale = (o.cardScale ?? 1).clamp(0.5, 2.0);
        final box = scale == 1
            ? rect
            : Rect.fromCenter(
                center: rect.center,
                width: rect.width * scale,
                height: rect.height * scale,
              );
        _itemOverrides[p.id] = promoWithRect(o, box).copyWith(
          baseRefW: rect.width / _pageW,
          baseRefH: rect.height / _pageH,
        );
        taken.add(box);
        changed = true;
      }
    }
    return changed;
  }

  void _commitCardRects(Map<String, Rect> rects) {
    setState(() {
      for (final e in rects.entries) {
        final o = _itemOverrides[e.key];
        if (o == null) continue;
        _itemOverrides[e.key] = promoWithRect(o, e.value);
      }
    });
    _cardRectDrag.value = null;
    _pushHistory();
    _rememberOverrides();
  }

  void _commitCardResize(String id, Rect rect, Size ref) {
    final o = _itemOverrides[id];
    if (o == null) return;
    setState(() {
      _itemOverrides[id] = promoWithRect(o, rect).copyWith(
        baseRefW: ref.width / _pageW,
        baseRefH: ref.height / _pageH,
        clearCardScale: true,
      );
    });
    _cardRectDrag.value = null;
    _pushHistory();
    _rememberOverrides();
  }

  /// «حجم الكارت» slider: scales the selected cards around their centres.
  void _scaleSelectedCards(double scale, {required bool commit}) {
    final ids = {
      ..._selectedIds,
      if (_selectedProductId != null) _primaryOf(_selectedProductId!),
    };
    setState(() {
      for (final id in ids) {
        final o = _itemOverrides[id];
        if (o == null || !o.hasRect) continue;
        final ref = promoCardRefPx(o, promoCardRectPx(o));
        final c = promoCardRectPx(o).center;
        _itemOverrides[id] = promoWithRect(
          o,
          Rect.fromCenter(
            center: c,
            width: (ref.width * scale).clamp(0.08 * _pageW, 0.98 * _pageW),
            height: ref.height * scale,
          ),
        );
      }
    });
    if (commit) {
      _pushHistory();
      _rememberOverrides();
    }
  }

  void _commitCardMove(String id, Offset px) {
    _moveCard(id, px);
    _cardDrag.value = null;
    _onCardGestureEnd();
  }

  void _frameCommit() {
    _pushHistory();
    _markDirty();
  }

  void _selectFrameZone(int? zone) {
    if (_frameZone == zone) return;
    setState(() => _frameZone = zone);
  }

  Future<void> _pickFrameBackground(int page, {int? zone}) async {
    final images = await _pickArtworkImages(maxPages: 1);
    if (images.isEmpty || !mounted) return;
    _applyFrameImage(page, zone, images.first);
  }

  Future<void> _pasteFrameBackground(int page, {int? zone}) async {
    final result = await WebImagePaste.readClipboard();
    if (!mounted) return;
    if (result.status == ClipboardImageStatus.image) {
      _bgPasteTarget = null;
      _applyFrameImage(page, zone, result.bytes!);
      return;
    }
    setState(() => _bgPasteTarget = (page: page, zone: zone));
    _showStudioMessage(result.status == ClipboardImageStatus.blocked
        ? 'اضغط Ctrl+V الآن للصق الخلفية'
        : 'لا توجد صورة في الحافظة — انسخ الخلفية ثم اضغط Ctrl+V');
  }

  /// Zone images fill their zone; page images become a new design layer.
  void _applyFrameImage(int page, int? zone, Uint8List raw) {
    if (!_canFramePage(page)) return;
    final bytes = _shrinkRaster(raw, maxSide: 2000);
    if (zone != null) {
      _editFrame(
        page,
        (f) => f.withZone(zone, f.zoneAt(zone).copyWith(backgroundBytes: bytes)),
      );
      _showStudioMessage('تم تطبيق خلفية الشركة على المنطقة ${zone + 1}');
      return;
    }
    _addDesignLayer(page, bytes);
  }

  static double _imageAspect(Uint8List bytes) {
    try {
      final info = img.findDecoderForData(bytes)?.startDecode(bytes);
      if (info != null && info.width > 0 && info.height > 0) {
        return info.width / info.height;
      }
      final decoded = img.decodeImage(bytes);
      if (decoded != null && decoded.height > 0) {
        return decoded.width / decoded.height;
      }
    } catch (_) {}
    return 0;
  }

  /// «+ رفع / لصق صورة تصميم»: full width at its natural height (never
  /// stretched); a second design lands at the bottom. The first design hides
  /// Safeer's header / footer and the safe area clears banners.
  void _addDesignLayer(int page, Uint8List bytes) {
    final aspect = _imageAspect(bytes);
    final id = 'design-${DateTime.now().microsecondsSinceEpoch}';
    late PromoDesignLayer added;
    _editFrame(page, (f) {
      added = promoPlaceDesignLayer(
        id: id,
        bytes: bytes,
        aspect: aspect,
        pageAspect: _pageW / _pageH,
        existing: f.designLayers,
      );
      final first = f.designLayers.isEmpty;
      final banner = added.height <= PromoPageFrame.maxInset;
      final atTop = added.y < 0.35;
      final fresh = f.safeTop == 0 &&
          f.safeBottom == 0 &&
          f.safeLeft == 0 &&
          f.safeRight == 0;
      final clear = math.min(added.height + 0.01, PromoPageFrame.maxInset);
      return f.copyWith(
        designLayers: [...f.designLayers, added],
        hideDefaultHeaderFooter: first ? true : null,
        adjustSafeArea: true,
        safeTop: banner && atTop
            ? math.max(f.safeTop, clear)
            : (!banner && fresh ? PromoPageFrame.brandedTop : null),
        safeBottom: banner && !atTop
            ? math.max(f.safeBottom, clear)
            : (!banner && fresh ? PromoPageFrame.brandedBottom : null),
        safeLeft: !banner && fresh ? PromoPageFrame.brandedSide : null,
        safeRight: !banner && fresh ? PromoPageFrame.brandedSide : null,
        cardSurface: !banner
            ? (f.cardSurface ?? PromoCardSurface.transparent)
            : null,
      );
    });
    setState(() {
      _designLayerId = id;
      _selectedProductId = null;
      _selectedIds.clear();
    });
    _showStudioMessage(added.y > 0.35
        ? 'تمت إضافة صورة التصميم أسفل الصفحة بدون مط — اسحبها أو غيّر حجمها من الأركان'
        : 'تمت إضافة صورة التصميم بدون مط — اسحبها أو غيّر حجمها من الأركان');
  }

  Future<void> _pickDesignImages(int page) async {
    final images = await _pickArtworkImages(maxPages: 4);
    if (images.isEmpty || !mounted) return;
    for (final bytes in images) {
      _applyFrameImage(page, null, bytes);
    }
  }

  void _selectDesignLayer(String? id) {
    if (_designLayerId == id) return;
    setState(() {
      _designLayerId = id;
      if (id != null) {
        _contentBgSelected = false;
        _selectedProductId = null;
        _selectedIds.clear();
        _selectedLayerId = null;
        _inspectorTab = 0;
      }
    });
  }

  void _editDesignLayer(
    int page,
    String id,
    PromoDesignLayer Function(PromoDesignLayer l) patch,
  ) {
    final layer = _frameOf(page).layer(id);
    if (layer == null) return;
    _editFrame(page, (f) => f.withLayer(patch(layer)));
  }

  void _removeDesignLayer(int page, String id) {
    _editFrame(
      page,
      (f) => f.copyWith(
        designLayers: [
          for (final l in f.designLayers)
            if (l.id != id) l,
        ],
      ),
    );
    if (_designLayerId == id) setState(() => _designLayerId = null);
  }

  void _duplicateDesignLayer(int page, String id) {
    final layer = _frameOf(page).layer(id);
    if (layer == null) return;
    final copy = layer.copyWith(
      id: 'design-${DateTime.now().microsecondsSinceEpoch}',
      x: layer.x + 0.03,
      y: layer.y + 0.03,
    );
    _editFrame(page, (f) {
      final i = f.designLayers.indexWhere((l) => l.id == id);
      return f.copyWith(
        designLayers: [...f.designLayers]..insert(i + 1, copy),
      );
    });
    setState(() => _designLayerId = copy.id);
  }

  /// [up] moves the layer toward the front (drawn later).
  void _reorderDesignLayer(int page, String id, {required bool up}) {
    _editFrame(page, (f) {
      final list = [...f.designLayers];
      final i = list.indexWhere((l) => l.id == id);
      final j = up ? i + 1 : i - 1;
      if (i < 0 || j < 0 || j >= list.length) return f;
      final t = list[i];
      list[i] = list[j];
      list[j] = t;
      return f.copyWith(designLayers: list);
    });
  }

  // ───────────── Free card position («✥» / arrows / centre) ─────────────

  String? get _movableCardId {
    final id = _selectedProductId;
    if (id == null || _selectedIds.length > 1 || _selectedLayerId != null) {
      return null;
    }
    return _primaryOf(id);
  }

  /// Live «✥» drag: [px] is the card offset in page pixels (no history).
  void _moveCard(String id, Offset px) {
    final o = _itemOverrides[id] ?? const PromoItemOverride();
    setState(() {
      _itemOverrides[id] = o.copyWith(
        cardOffsetX: px.dx / _pageW,
        cardOffsetY: px.dy / _pageH,
      );
    });
  }

  void _nudgeCard(String id, Offset px) {
    final stored = _itemOverrides[id];
    if (stored != null && stored.hasRect) {
      _commitCardRects({id: promoCardRectPx(stored).shift(px)});
      return;
    }
    final o = _itemOverrides[id] ?? const PromoItemOverride();
    _moveCard(id, Offset(o.cardOffsetX * _pageW, o.cardOffsetY * _pageH) + px);
    _nudgeCommit?.cancel();
    _nudgeCommit = Timer(const Duration(milliseconds: 450), () {
      if (mounted) _onCardGestureEnd();
    });
  }

  void _resetCardOffset(String id) {
    final o = _itemOverrides[id];
    if (o == null || !o.hasCardOffset) return;
    _moveCard(id, Offset.zero);
    _onCardGestureEnd();
  }

  void _resetAllCardOffsets(int page) {
    setState(() => _materializeRects(force: true, only: [page]));
    _onCardGestureEnd();
    _showStudioMessage('تمت إعادة الكروت لأماكنها في الشبكة');
  }

  /// «توسيط أفقي بالصفحة»: shifts the card so its centre is the page centre.
  void _centerCardOnPage(String id) {
    final i = _pageIndex.clamp(0, _keys.length - 1);
    final boundary = _keys.isEmpty ? null : _keys[i].currentContext;
    final root = boundary?.findRenderObject();
    final rect = root == null ? null : promoCardRects(root)[id];
    if (rect == null) {
      _showStudioMessage('اختر كارتاً في الصفحة الحالية أولاً');
      return;
    }
    final o = _itemOverrides[id] ?? const PromoItemOverride();
    if (o.hasRect) {
      final box = promoCardRectPx(o);
      _commitCardRects({
        id: Rect.fromCenter(
          center: Offset(_pageW / 2, box.center.dy),
          width: box.width,
          height: box.height,
        ),
      });
      return;
    }
    _moveCard(
      id,
      Offset(
        o.cardOffsetX * _pageW + (_pageW / 2 - rect.center.dx),
        o.cardOffsetY * _pageH,
      ),
    );
    _onCardGestureEnd();
  }

  Future<void> _pickZoneLogo(int page, int zone) async {
    final bytes = await _pickImageBytes();
    if (bytes == null || !mounted) return;
    _editFrame(
      page,
      (f) => f.withZone(
        zone,
        f.zoneAt(zone).copyWith(logoBytes: _shrinkRaster(bytes, maxSide: 900)),
      ),
    );
  }

  List<({String id, String name})> _frameItems(int page) => [
        for (final p in _slotsForPage(page, _pages[page]))
          (id: p.id, name: p.name),
      ];

  void _setZoneSplit(int page, PromoZoneSplit split) {
    final items = _frameItems(page);
    _frameZone = split == PromoZoneSplit.none ? null : 0;
    _editFrame(
      page,
      (f) => f.copyWith(
        split: split,
        ratios: split.defaultRatios,
        zones: [for (var i = 0; i < split.zoneCount; i++) f.zoneAt(i)],
        zoneOf: split == PromoZoneSplit.none
            ? const {}
            : promoDistributeZones(items, split.zoneCount),
      ),
    );
  }

  void _redistributeZones(int page, {required bool byBrand}) {
    final items = _frameItems(page);
    _editFrame(
      page,
      (f) => f.copyWith(
        zoneOf: promoDistributeZones(items, f.split.zoneCount, byBrand: byBrand),
      ),
    );
  }

  void _moveToZone(int page, Iterable<String> ids, int zone) {
    final primaries = {for (final id in ids) _primaryOf(id)};
    _editFrame(
      page,
      (f) => f.copyWith(
        zoneOf: {...f.zoneOf, for (final id in primaries) id: zone},
      ),
    );
  }

  /// «سحب أصناف من صفحة أخرى»: moves picked items onto [page] into [zone].
  Future<void> _pullItemsIntoZone(int page, int zone) async {
    final pages = _pages;
    final options = <({int page, Product product})>[
      for (var i = 0; i < pages.length; i++)
        if (i != page && !pages[i].isCover)
          for (final p in _slotsForPage(i, pages[i])) (page: i, product: p),
    ];
    if (options.isEmpty) {
      _showStudioMessage('لا توجد أصناف في صفحات أخرى');
      return;
    }
    final picked = await showDialog<Set<String>>(
      context: context,
      builder: (_) => _PullItemsDialog(
        options: options,
        pageName: (i) => _programPageNameFor(pages, i) == null
            ? 'صفحة ${i + 1}'
            : 'صفحة ${i + 1} • ${_programPageNameFor(pages, i)}',
        zone: zone,
      ),
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    for (final id in picked) {
      _moveProductToPage(id, _pageIndex);
    }
    _moveToZone(_pageIndex, picked, zone);
    _showStudioMessage('تم نقل ${picked.length} صنف إلى المنطقة ${zone + 1}');
  }

  // ───────────────────── Project save / resume ─────────────────────

  /// Any edit: an O(1) flag. Nothing is saved until «حفظ المشروع», Ctrl+S or
  /// «حفظ وخروج».
  void _markDirty() {
    if (!_projectArmed || widget.project == null || _exitConfirmed) return;
    if (_projectDirty) return;
    _projectDirty = true;
    WebUnloadGuard.set(this, true);
    // Edits can land mid-build; the pill repaints right after.
    Future.microtask(_bumpSaveStatus);
  }

  void _bumpSaveStatus() {
    if (mounted) _saveTick.value++;
  }

  bool get _hasUnsavedWork =>
      widget.project != null && (_projectDirty || _projectSaving);

  /// Full `state_json` of the project as it is right now.
  Map<String, dynamic> _projectStateSnapshot() => {
        'version': _projectStateVersion,
        'host': widget.hostState?.call() ?? const <String, dynamic>{},
        'studio': _studioStateJson(),
        'last_active_page_index': _pageIndex,
        'pages_index': _pagesIndexJson(),
      };

  /// «حفظ المشروع» / Ctrl+S / «حفظ وخروج» — the only saves. The state is
  /// captured now; uploads and the write run after any save in flight.
  Future<bool> _saveProject() {
    final project = widget.project;
    final assets = widget.projectAssets;
    if (project == null || assets == null) return Future.value(true);
    final state = _projectStateSnapshot();
    final pageIndex = _pageIndex;
    final draft = (
      title: project.title,
      total: _pages.length,
      saved: _savedPagesCount,
    );
    _projectDirty = false;
    _projectSaving = true;
    _projectSaveError = null;
    _bumpSaveStatus();
    final previous = _saveInFlight ?? Future<bool>.value(true);
    late final Future<bool> next;
    next = previous.then((_) async {
      try {
        final external = await assets.externalize(state, project.id);
        final summary = await assets.repository.save(MagazineProjectDraft(
          id: project.id,
          title: draft.title,
          state: external,
          programIds: _programs.isEmpty
              ? widget.programIds
              : [for (final p in _programs) p.id],
          programLabels: _programs.isEmpty
              ? widget.programLabels
              : [for (final p in _programs) p.label],
          totalPages: draft.total,
          savedPagesCount: draft.saved,
          lastActivePageIndex: pageIndex,
          actor: widget.projectActor,
          isNew: !project.persisted,
        ));
        project
          ..persisted = true
          ..savedAt = summary.updatedAt ?? DateTime.now()
          ..savedPageIndex = pageIndex;
        if (!_projectDirty) WebUnloadGuard.set(this, false);
        _showStudioMessage(assets.inlineFallbacks > 0
            ? 'تم حفظ المشروع ✓ (${assets.inlineFallbacks} صورة محفوظة داخل المشروع لتعذّر رفعها)'
            : 'تم حفظ المشروع ✓');
        return true;
      } catch (e) {
        debugPrint('magazine project save: $e');
        _projectDirty = true;
        _projectSaveError = '$e';
        WebUnloadGuard.set(this, true);
        _showStudioMessage('تعذّر حفظ المشروع: $e');
        return false;
      }
    }).whenComplete(() {
      if (identical(_saveInFlight, next)) {
        _saveInFlight = null;
        _projectSaving = false;
      }
      _bumpSaveStatus();
    });
    _saveInFlight = next;
    return next;
  }

  /// «رجوع» with unsaved edits: حفظ وخروج | خروج بدون حفظ | إلغاء.
  Future<void> _confirmExit() async {
    final title = widget.project?.title ?? 'المجلة';
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          key: const Key('studio-exit-dialog'),
          title: const Text('تعديلات غير محفوظة'),
          content: Text('هل تريد حفظ التعديلات على «$title» قبل الخروج؟'),
          actions: [
            TextButton(
              key: const Key('studio-exit-cancel'),
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إلغاء'),
            ),
            OutlinedButton(
              key: const Key('studio-exit-discard'),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFFDC2626),
              ),
              onPressed: () => Navigator.pop(ctx, 'discard'),
              child: const Text('خروج بدون حفظ'),
            ),
            FilledButton(
              key: const Key('studio-exit-save'),
              onPressed: () => Navigator.pop(ctx, 'save'),
              child: const Text('حفظ وخروج'),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == 'save' && !await _saveProject()) return;
    if (!mounted) return;
    _exitConfirmed = true;
    WebUnloadGuard.set(this, false);
    Navigator.of(context).pop();
  }

  /// «تحديث الأسعار فقط»: latest price / offer for the cards, linked price
  /// stamps and weight bases. Images, merges, titles and layout stay.
  Future<void> _refreshPricesOnly() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _progressLabel = 'جاري تحديث الأسعار من البرامج…';
    });
    String message;
    try {
      final latest = widget.onRefreshPrices != null
          ? await widget.onRefreshPrices!()
          : await _catalogPrices();
      if (!mounted) return;
      final updated = <String, Product>{};
      for (final p in _orderedProducts) {
        final row = latest[p.id];
        if (row == null || row.price <= 0) continue;
        final offer = row.offer != null && row.offer! > 0 ? row.offer : null;
        if (p.price == row.price && p.discountPrice == offer) continue;
        updated[p.id] = _productWithPrices(p, row.price, offer);
      }
      if (updated.isNotEmpty) {
        _pushHistory();
        setState(() => _applyPriceRows(updated));
        _pushHistory();
        _markDirty();
      }
      message = updated.isEmpty
          ? 'الأسعار محدّثة بالفعل — لا يوجد تغيير'
          : 'تم تحديث أسعار ${updated.length} صنف — بدون تغيير الصور أو الدمج أو التخطيط';
    } catch (e) {
      message = 'تعذّر تحديث الأسعار: $e';
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progressLabel = null;
        });
      }
    }
    _showStudioMessage(message);
  }

  /// New prices for cards, extra pages, weight bases and linked price stamps
  /// (weight unit, photos, titles and layout stay).
  void _applyPriceRows(Map<String, Product> updated) {
    _orderedProducts = [
      for (final p in _orderedProducts) updated[p.id] ?? p,
    ];
    for (var i = 0; i < _extraPages.length; i++) {
      final page = _extraPages[i];
      if (!page.products.any((p) => updated.containsKey(p.id))) continue;
      _extraPages[i] = _FlyerPageModel._(
        isCover: page.isCover,
        products: [for (final p in page.products) updated[p.id] ?? p],
        halfHero: page.halfHero,
        categoryLabel: page.categoryLabel,
        isPromoBlank: page.isPromoBlank,
        programPage: page.programPage,
        subPage: page.subPage,
      );
    }
    for (final entry in updated.entries) {
      final o = _itemOverrides[entry.key];
      if (o == null ||
          (o.baseOfferPrice == null && o.baseOriginalPrice == null)) {
        continue;
      }
      final p = entry.value;
      _itemOverrides[entry.key] = o.copyWith(
        baseOfferPrice:
            o.baseOfferPrice == null ? null : _magazineOfferPrice(p),
        baseOriginalPrice: o.baseOriginalPrice == null
            ? null
            : (_magazineListPrice(p) ?? o.baseOriginalPrice),
      );
    }
    for (final entry in _pageLayers.entries.toList()) {
      _pageLayers[entry.key] = [
        for (final l in entry.value)
          if (l.kind == PromoLayerKind.price &&
              updated[l.linkedProductId] != null)
            () {
              final prices = _stampPrices(updated[l.linkedProductId]!);
              return l.copyWith(
                price: prices.price,
                oldPrice: prices.oldPrice,
                clearOldPrice: prices.oldPrice == null,
              );
            }()
          else
            l,
      ];
    }
  }

  void _setPrograms(List<MagazineProgramSource> next) {
    _programs = next;
    _progLayout = magazineProgramLayout(next);
    widget.onProgramsChanged?.call(next);
  }

  /// Keys of every item anywhere in the magazine: cards (removed / merged
  /// too), extra pages, brand zones and transferred price stamps.
  Set<String> _magazineItemKeys() {
    final keys = <String>{};
    void add(String id) {
      final p = _catalog[id] ?? _productById(id);
      keys.addAll(magazineItemKeys(id: id, barcode: p?.barcode));
    }

    for (final p in _orderedProducts) {
      keys.addAll(magazineItemKeys(id: p.id, barcode: p.barcode));
    }
    for (final page in _extraPages) {
      for (final p in page.products) {
        keys.addAll(magazineItemKeys(id: p.id, barcode: p.barcode));
      }
    }
    for (final group in _mergeGroups) {
      group.forEach(add);
    }
    for (final config in _brandPages.values) {
      for (final zone in config.zones.values) {
        zone.productIds.forEach(add);
      }
    }
    for (final layers in _pageLayers.values) {
      for (final layer in layers) {
        if (layer.linkedProductId case final id?) add(id);
      }
    }
    return keys;
  }

  /// Lays the magazine out for [next] programs in place: every page keeps
  /// its overrides, layers, zones and hidden flag by identity (program page
  /// + continuation), [add] products land at the end of their page, pages of
  /// programs no longer in [next] go. One undo step; marks dirty only.
  void _relayoutPrograms(
    List<MagazineProgramSource> next, {
    List<({Product product, String programId, int page})> add = const [],
    Map<String, Product> priced = const {},
    Set<String> exclude = const {},
  }) {
    if (_historyDebounce?.isActive ?? false) {
      _historyDebounce!.cancel();
      _pushHistory();
    }
    final oldPrograms = _programs;
    final oldLayout = _progLayout;
    final newLayout = magazineProgramLayout(next);
    final newIndexOf = {for (var i = 0; i < next.length; i++) next[i].id: i};
    int? moved(int global) {
      for (var i = oldPrograms.length - 1; i >= 0; i--) {
        final start = oldLayout.offsets[i];
        if (global <= start) continue;
        final j = newIndexOf[oldPrograms[i].id];
        return j == null ? null : newLayout.offsets[j] + global - start;
      }
      return global;
    }

    List<String> keysOf(List<_FlyerPageModel> pages, int? Function(int) map) {
      final extraStart = pages.length - _extraPages.length;
      return [
        for (var i = 0; i < pages.length; i++)
          if (pages[i].isCover)
            'cover'
          else if (i >= extraStart)
            'x:${i - extraStart}'
          else if (pages[i].programPage case final g?)
            switch (map(g)) {
              final m? => 'p:$m:${pages[i].subPage}',
              null => 'gone:$i',
            }
          else
            'i:$i',
      ];
    }

    final oldKeys = keysOf(_pages, moved);
    _historyLocked = true;
    try {
      final gone = {
        for (final e in _progPageOf.entries)
          if (moved(e.value) == null) e.key,
      };
      _programs = next;
      _progLayout = newLayout;
      _progPageOf
        ..removeWhere((id, _) => gone.contains(id))
        ..updateAll((_, g) => moved(g) ?? g);
      _progSub.removeWhere((id, _) => gone.contains(id));
      if (gone.isNotEmpty) {
        _orderedProducts = [
          for (final p in _orderedProducts)
            if (!gone.contains(p.id)) p,
        ];
        _excludedIds.removeAll(gone);
        for (final group in _mergeGroups) {
          group.removeWhere(gone.contains);
        }
        _mergeGroups.removeWhere((g) => g.length < 2);
        _stripProductsFromBrandZones(gone);
      }
      if (priced.isNotEmpty) _applyPriceRows(priced);
      for (final id in exclude) {
        final group = _mergeGroupFor(id);
        if (group != null && group.length > 1 && group.first != id) {
          group.remove(id);
          if (group.length < 2) _mergeGroups.remove(group);
        }
        _excludedIds.add(id);
      }
      final placed = <String>[];
      for (final a in add) {
        final id = a.product.id;
        final j = newIndexOf[a.programId];
        if (j == null || _orderedProducts.any((p) => p.id == id)) continue;
        final g = newLayout.offsets[j] + a.page;
        var sub = 0;
        for (final e in _progPageOf.entries) {
          if (e.value == g) sub = math.max(sub, _progSub[e.key] ?? 0);
        }
        _orderedProducts.add(a.product);
        _catalog[id] = a.product;
        _progPageOf[id] = g;
        if (sub > 0) _progSub[id] = sub;
        placed.add(id);
      }
      final pages = _pages;
      final newKeys = keysOf(pages, (g) => g);
      final newIndex = {
        for (var i = 0; i < newKeys.length; i++) newKeys[i]: i,
      };
      _remapPageState({
        for (var i = 0; i < oldKeys.length; i++)
          if (newIndex[oldKeys[i]] case final k?) i: k,
      });
      for (final id in placed) {
        final index = pages.indexWhere(
            (page) => !page.isCover && page.products.any((p) => p.id == id));
        if (index < 0) continue;
        final zones = zonesForLayout(_brandConfig(index).layout);
        if (zones.isNotEmpty) _addProductToZone(index, zones.last, id);
      }
    } finally {
      _historyLocked = false;
    }
    _historyDebounce?.cancel();
    setState(() {
      _ensureKeys();
      _clampPageIndex();
    });
    _pushHistory();
    _markDirty();
    widget.onProgramsChanged?.call(next);
    // New items get a free slot; every existing card keeps its box.
    if (_materializeRects()) setState(() {});
  }

  /// Moves page-indexed state to the pages' new indices ([map] old → new);
  /// pages missing from [map] were removed.
  void _remapPageState(Map<int, int> map) {
    Map<int, T> remap<T>(Map<int, T> src) => {
          for (final e in src.entries)
            if (map[e.key] case final k?) k: e.value,
        };
    final layers = remap(_pageLayers);
    _pageLayers
      ..clear()
      ..addAll(layers);
    final overrides = remap(_pageOverrides);
    _pageOverrides
      ..clear()
      ..addAll(overrides);
    final brand = remap(_brandPages);
    _brandPages
      ..clear()
      ..addAll(brand);
    final hidden = {
      for (final i in _hiddenPages)
        if (map[i] case final k?) k,
    };
    _hiddenPages
      ..clear()
      ..addAll(hidden);
    _savedPageKeys = {
      for (final key in _savedPageKeys)
        if (!key.startsWith('blank-'))
          key
        else if (map[int.tryParse(key.substring(6)) ?? -1] case final k?)
          'blank-$k',
    };
    _pageIndex = map[_pageIndex] ?? _pageIndex;
    _remapManualPages(map);
    _stampSourcePage = null;
    _bgPasteTarget = null;
    _scheduleBrandSave();
    _scheduleLayerSave();
  }

  /// «تحديث برامج العروض»: loads the programs again, previews what changed
  /// and applies only the ticked changes — existing pages stay as designed.
  Future<void> _syncPrograms() async {
    final load = widget.onLoadLatestPrograms;
    if (load == null || _busy) return;
    setState(() {
      _busy = true;
      _progressLabel = 'جاري قراءة برامج العروض…';
    });
    ({List<MagazineProgramSource> programs, Map<String, String> images})?
        latest;
    String? error;
    try {
      latest = await load();
    } catch (e) {
      error = '$e';
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progressLabel = null;
        });
      }
    }
    if (!mounted) return;
    if (latest == null) {
      _showStudioMessage('تعذّر تحميل برامج العروض: $error');
      return;
    }
    final plan = diffMagazinePrograms(
      current: _programs,
      latest: latest.programs,
      inMagazine: _magazineItemKeys(),
      shown: {
        for (final p in _orderedProducts)
          if (!_excludedIds.contains(p.id) &&
              _itemOverrides[p.id]?.isManualItem != true)
            p.id,
      },
      prices: {
        for (final p in _orderedProducts)
          p.id: (price: p.price, offer: p.discountPrice),
      },
    );
    if (plan.isEmpty) {
      _showStudioMessage(
          'كل برامج العروض محدّثة بالفعل — لا توجد صفحات أو أصناف جديدة ✓');
      return;
    }
    final selected = await showDialog<Set<String>>(
      context: context,
      builder: (_) => _ProgramSyncDialog(
        plan: plan,
        lockedRemovals: {
          for (final group in _mergeGroups)
            if (group.length > 1) group.first,
        },
      ),
    );
    if (selected == null || selected.isEmpty || !mounted) return;
    _applySync(plan, selected, latest.images);
  }

  void _applySync(
    MagazineProgramSyncPlan plan,
    Set<String> selected,
    Map<String, String> images,
  ) {
    final chosen = [
      for (final c in plan.all)
        if (selected.contains(c.key)) c,
    ];
    final add = <({Product product, String programId, int page})>[];
    final priced = <String, Product>{};
    final exclude = <String>{};
    var pages = 0;
    var notes = 0;
    for (final c in chosen) {
      switch (c.kind) {
        case MagazineSyncKind.page || MagazineSyncKind.item:
          if (c.kind == MagazineSyncKind.page) pages++;
          for (final line in c.lines) {
            add.add((
              product: magazineProductFromLine(line, imageUrls: images),
              programId: c.programId,
              page: line.pageNumber,
            ));
          }
        case MagazineSyncKind.price:
          final p = _productById(c.productId!);
          final line = c.line!;
          if (p != null) {
            priced[p.id] = _productWithPrices(
              p,
              line.retailPrice,
              line.offerPrice > 0 ? line.offerPrice : null,
            );
          }
        case MagazineSyncKind.note:
          notes++;
        case MagazineSyncKind.removed:
          if (_isManualId(c.productId)) break;
          exclude.add(c.productId!);
      }
    }
    _relayoutPrograms(
      applyMagazineSync(_programs, plan, selected),
      add: add,
      priced: priced,
      exclude: exclude,
    );
    _showStudioMessage([
      if (pages > 0) 'تمت إضافة $pages صفحة',
      if (add.isNotEmpty) 'إضافة ${add.length} صنف',
      if (priced.isNotEmpty) 'تحديث ${priced.length} سعر',
      if (notes > 0) 'تحديث $notes ملاحظة',
      if (exclude.isNotEmpty) 'حذف ${exclude.length} صنف',
    ].join(' و') +
        ' بنجاح — اضغط حفظ المشروع لتثبيت التعديلات');
  }

  /// «اختيار برامج العروض» with the studio open: pages of added programs go
  /// after the existing ones, removed programs' pages go, the rest stays.
  /// Returns the number of products added.
  int _reshapePrograms(
    List<MagazineProgramSource> next,
    Map<String, String> images,
  ) {
    final known = {for (final p in _programs) p.id};
    final keys = _magazineItemKeys();
    for (final program in _programs) {
      if (!next.any((p) => p.id == program.id)) continue;
      for (final line in program.lines) {
        if (!line.offerInvalid) keys.addAll(magazineLineKeys(line));
      }
    }
    final add = <({Product product, String programId, int page})>[];
    for (final program in next) {
      if (known.contains(program.id)) continue;
      for (final line in PromoProgramPages.inPageOrder(program.lines)) {
        if (line.offerInvalid) continue;
        final lineKeys = magazineLineKeys(line);
        if (lineKeys.any(keys.contains)) continue;
        keys.addAll(lineKeys);
        add.add((
          product: magazineProductFromLine(line, imageUrls: images),
          programId: program.id,
          page: line.pageNumber,
        ));
      }
    }
    _relayoutPrograms(next, add: add);
    return add.length;
  }

  /// Loose-product magazines: latest prices from the catalog.
  Future<Map<String, ({double price, double? offer})>> _catalogPrices() async {
    final ids = [for (final p in _orderedProducts) p.id];
    final out = <String, ({double price, double? offer})>{};
    for (var i = 0; i < ids.length; i += 200) {
      final rows = await Supabase.instance.client
          .from('products')
          .select('id, price, discount_price')
          .inFilter('id', ids.sublist(i, math.min(i + 200, ids.length)));
      for (final row in List<Map<String, dynamic>>.from(rows as List)) {
        final price = (row['price'] as num?)?.toDouble();
        if (price == null) continue;
        out['${row['id']}'] = (
          price: price,
          offer: (row['discount_price'] as num?)?.toDouble(),
        );
      }
    }
    return out;
  }

  /// Top of the right rail: project name, save status, save / prices.
  Widget _projectBar() {
    final project = widget.project!;
    return Column(
      key: const Key('studio-project-bar'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _StudioTextField(
          key: ValueKey('project-title-${project.id}'),
          fieldKey: const Key('project-title-field'),
          text: project.title,
          labelText: 'اسم المجلة',
          maxLines: 1,
          prefixIcon: const Icon(Icons.edit_outlined, size: 16),
          onChanged: (v) {
            project.title = v.trim().isEmpty ? _defaultProjectTitle() : v.trim();
            _markDirty();
          },
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(child: _saveStatusPill()),
            const SizedBox(width: 6),
            ValueListenableBuilder<int>(
              valueListenable: _saveTick,
              builder: (context, _, __) => FilledButton.icon(
                key: const Key('project-save'),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  textStyle: const TextStyle(
                      fontSize: 12.5, fontWeight: FontWeight.w800),
                ),
                onPressed: _projectSaving
                    ? null
                    : () => unawaited(_saveProject()),
                icon: const Icon(Icons.save_outlined, size: 16),
                label: const Text('حفظ المشروع'),
              ),
            ),
          ],
        ),
        if (_programMode &&
            _programs.isNotEmpty &&
            widget.onLoadLatestPrograms != null) ...[
          const SizedBox(height: 6),
          Tooltip(
            message: 'يضيف الصفحات والأصناف الجديدة ويحدّث الأسعار والملاحظات '
                'بدون المساس بتصميم الصفحات الحالية',
            child: FilledButton.tonalIcon(
              key: const Key('project-sync-programs'),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                textStyle:
                    const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800),
              ),
              onPressed: _busy ? null : () => unawaited(_syncPrograms()),
              icon: const Icon(Icons.sync_rounded, size: 16),
              label: const Text('تحديث برامج العروض'),
            ),
          ),
        ],
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            key: const Key('project-refresh-prices'),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              textStyle:
                  const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
            ),
            onPressed: _busy ? null : () => unawaited(_refreshPricesOnly()),
            icon: const Icon(Icons.price_change_outlined, size: 16),
            label: const Text('تحديث الأسعار فقط'),
          ),
        ),
      ],
    );
  }

  Widget _saveStatusPill() {
    return ValueListenableBuilder<int>(
      valueListenable: _saveTick,
      builder: (context, _, __) {
        final project = widget.project!;
        final error = _projectSaveError;
        final failed = error != null && _projectDirty;
        Color color;
        Widget? lead;
        String text;
        if (_projectSaving) {
          color = const Color(0xFF475569);
          lead = const SizedBox(
            width: 12,
            height: 12,
            child: CircularProgressIndicator(strokeWidth: 1.6),
          );
          text = 'جاري الحفظ...';
        } else if (failed) {
          color = const Color(0xFFDC2626);
          lead = Icon(Icons.error_outline, size: 14, color: color);
          text = 'تعذّر الحفظ — اضغط للمحاولة';
        } else if (_projectDirty) {
          color = const Color(0xFFB45309);
          text = 'تعديلات غير محفوظة •';
        } else if (project.persisted) {
          color = const Color(0xFF15803D);
          final at = project.savedAt;
          text = at == null
              ? 'تم الحفظ ✓'
              : 'تم الحفظ ✓ ${DateFormat('HH:mm').format(at)}';
        } else {
          color = const Color(0xFF64748B);
          text = 'مشروع جديد — لم يُحفظ بعد';
        }
        final mode = widget.projectAssets?.repository.modeLabel ?? '';
        return Tooltip(
          message: error == null
              ? 'الحفظ يدوي فقط: «حفظ المشروع» أو Ctrl+S • $mode'
              : 'آخر خطأ: $error',
          child: InkWell(
            key: const Key('project-save-status'),
            borderRadius: BorderRadius.circular(999),
            onTap: failed ? () => unawaited(_saveProject()) : null,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.08),
                border: Border.all(color: color.withValues(alpha: 0.45)),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (lead != null) ...[lead, const SizedBox(width: 4)],
                  Flexible(
                    child: Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: color,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _showStudioMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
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
      _pageLayers.clear();
      _hiddenPages.clear();
      _selectedLayerId = null;
      _stampProductId = null;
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
    if (widget.project != null) {
      _markDirty();
      return;
    }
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
    final custom = _itemOverrides[product.id]?.cardImages ?? const [];
    if (custom.isNotEmpty) return custom.first;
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
    _selectedLayerId = null;
    _contentBgSelected = false;
    _designLayerId = null;
    _inspectorTab = 2;
    _inspectorCollapsed = false;
    if (_selectedProductId != product.id) _imageNotice = null;
    final multi = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    final now = DateTime.now();
    final doubleTap = !multi &&
        _lastTapId == product.id &&
        _lastTapAt != null &&
        now.difference(_lastTapAt!) < const Duration(milliseconds: 400);
    _lastTapId = product.id;
    _lastTapAt = now;
    if (doubleTap) {
      unawaited(_openQuickEditor(product.id));
      return;
    }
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

  String _primaryOf(String id) => _mergeGroupFor(id)?.first ?? id;

  /// Card that a paste / drop goes to: the quick editor's, else the
  /// selected card (merge primary, since the card art lives there).
  String? get _imageTargetId {
    final id = _quickEditId ?? _selectedProductId;
    return id == null ? null : _primaryOf(id);
  }

  void _noteImage(String message) {
    setState(() => _imageNotice = message);
    _showStudioMessage(message);
  }

  /// Sets the card's own photos. The first photo replaces every app photo
  /// and placeholder; [append] adds next to the user's photos.
  void _setCardImage(String id, Uint8List raw, {bool append = false}) {
    final primary = _primaryOf(id);
    final bytes = _shrinkRaster(raw, maxSide: 1400);
    final had = (_itemOverrides[primary]?.cardImages ?? const []).isNotEmpty;
    _patchIds([primary], (o) {
      final current = o.cardImages;
      return o.copyWith(
        customImages:
            append && current.isNotEmpty ? [...current, bytes] : [bytes],
        clearImage: true,
        clearImageUrl: true,
      );
    });
    _noteImage(append && had
        ? 'تمت إضافة الصورة بجانب صورك'
        : 'تم لصق الصورة بنجاح — تم استبدال صور التطبيق');
  }

  void _removeCardImage(String primary, int index) {
    _patchIds([primary], (o) {
      final list = [...o.cardImages];
      if (index < 0 || index >= list.length) return o;
      list.removeAt(index);
      return o.copyWith(customImages: list, clearImage: true);
    });
  }

  void _restoreAppImages(String primary) {
    _patchIds(
      [primary],
      (o) => o.copyWith(
        customImages: const [],
        clearImage: true,
        clearImageUrl: true,
      ),
    );
    setState(() {
      _pasteAppend = false;
      _imageNotice = 'تم استرجاع صور التطبيق الأصلية';
    });
  }

  void _onPastedImage(Uint8List bytes) {
    if (!mounted) return;
    if (_manualDialogOpen) {
      _manualImagePaste?.call(bytes);
      return;
    }
    final bg = _bgPasteTarget;
    if (bg != null) {
      _bgPasteTarget = null;
      _applyFrameImage(bg.page, bg.zone, bytes);
      return;
    }
    if (_contentBgSelected && _canFramePage(_currentPage)) {
      _setContentBgImage(_currentPage, bytes);
      return;
    }
    final id = _imageTargetId;
    if (id == null && _inspectorTab == 0 && _canFramePage(_pageIndex)) {
      final split = _frameOf(_pageIndex).split != PromoZoneSplit.none;
      _applyFrameImage(_pageIndex, split ? _frameZone : null, bytes);
      return;
    }
    if (id == null) {
      _showStudioMessage('اختر كارت صنف أولاً ثم الصق الصورة (Ctrl+V)');
      return;
    }
    _setCardImage(id, bytes, append: _pasteAppend);
  }

  Future<void> _pickCardImage(String id, {required bool append}) async {
    final bytes = await _pickImageBytes();
    if (bytes == null || !mounted) return;
    _setCardImage(id, bytes, append: append);
  }

  /// «لصق صورة»: the async Clipboard API. Blocked on plain-HTTP LAN
  /// addresses, where Ctrl+V (window paste event) still works.
  Future<void> _pasteCardImageButton(String id) async {
    final result = await WebImagePaste.readClipboard();
    if (!mounted) return;
    switch (result.status) {
      case ClipboardImageStatus.image:
        _setCardImage(id, result.bytes!, append: _pasteAppend);
      case ClipboardImageStatus.noImage:
        _noteImage('لا توجد صورة في الحافظة — انسخ صورة أولاً');
      case ClipboardImageStatus.blocked:
        _noteImage('اضغط Ctrl+V مباشرة من الكيبورد للصق الصورة');
    }
  }

  Widget _imageThumb(
    Widget child, {
    VoidCallback? onRemove,
    VoidCallback? onOpen,
    Key? key,
    Key? removeKey,
    String removeTooltip = 'حذف الصورة',
  }) {
    Widget box = Container(
      width: 64,
      height: 64,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFCBD5E1)),
      ),
      child: child,
    );
    if (onOpen != null) {
      box = Tooltip(
        message: 'اضغط لتكبير الصورة أو نسخها',
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onOpen,
          child: Stack(
            children: [
              box,
              const PositionedDirectional(
                bottom: 3,
                start: 3,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Color(0xAA0F172A),
                    shape: BoxShape.circle,
                  ),
                  child: Padding(
                    padding: EdgeInsets.all(2),
                    child: Icon(Icons.zoom_in, size: 12, color: Colors.white),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Padding(
      key: key,
      padding: const EdgeInsetsDirectional.only(end: 8),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          box,
          if (onRemove != null)
            PositionedDirectional(
              top: -6,
              end: -6,
              child: Tooltip(
                message: removeTooltip,
                child: Material(
                  key: removeKey,
                  color: const Color(0xFFDC2626),
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: onRemove,
                    child: const Padding(
                      padding: EdgeInsets.all(2),
                      child: Icon(
                        Icons.close_rounded,
                        size: 14,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Merged members whose app photo shows on the card (never none: the card
  /// falls back to the first one, like the canvas does).
  List<Product> _visibleArtMembers(String primary) {
    final hidden =
        _itemOverrides[primary]?.hiddenVariantIds ?? const <String>[];
    final members = [
      for (final id in _mergeGroupFor(primary) ?? [primary]) _productById(id),
    ].whereType<Product>().toList();
    final shown = [
      for (final m in members)
        if (!hidden.contains(m.id)) m,
    ];
    return shown.isEmpty && members.isNotEmpty ? [members.first] : shown;
  }

  /// «×» on an app photo: hides it on the card only (the merged item, its
  /// title, price and barcode stay). One undo step; the last photo stays.
  void _hideAppImage(String primary, String memberId) {
    if (_visibleArtMembers(primary).length < 2) return;
    _patchIds(
      [primary],
      (o) => o.copyWith(hiddenVariantIds: [...o.hiddenVariantIds, memberId]),
    );
    _noteImage('تم حذف الصورة من الكارت — Ctrl+Z للتراجع');
  }

  void _restoreHiddenAppImages(String primary) {
    _patchIds([primary], (o) => o.copyWith(hiddenVariantIds: const []));
    _noteImage('تم استرجاع كل صور التطبيق');
  }

  /// «استخدام هذه الصورة فقط في الكارت»: hides every other app photo.
  void _useOnlyAppImage(String primary, String memberId) {
    final group = _mergeGroupFor(primary) ?? [primary];
    _patchIds(
      [primary],
      (o) => o.copyWith(hiddenVariantIds: [
        for (final id in group)
          if (id != memberId) id,
      ]),
    );
    _noteImage('الكارت يعرض هذه الصورة فقط الآن — Ctrl+Z للتراجع');
  }

  /// Photos the card shows, for the lightbox (user photos win, like the art).
  List<_LightboxImage> _lightboxImages(String primary) {
    final po = _itemOverrides[primary] ?? const PromoItemOverride();
    final custom = po.cardImages;
    if (custom.isNotEmpty) {
      return [
        for (var i = 0; i < custom.length; i++)
          _LightboxImage(bytes: custom[i], label: 'صورة مخصصة ${i + 1}'),
      ];
    }
    final url = po.imageUrl?.trim();
    if (url != null && url.isNotEmpty) {
      return [_LightboxImage(url: url, label: 'صورة من رابط')];
    }
    return [
      for (final m in _visibleArtMembers(primary))
        _LightboxImage(
          url: m.hasValidImageUrl ? m.imageUrl : null,
          label: m.name,
          memberId: m.id,
        ),
    ];
  }

  Future<void> _openImageLightbox(String primary, int index) async {
    final images = _lightboxImages(primary);
    if (images.isEmpty) return;
    final po = _itemOverrides[primary];
    final appPhotos = (po?.cardImages.isEmpty ?? true) &&
        (po?.imageUrl?.trim().isEmpty ?? true);
    await showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.62),
      builder: (_) => _ImageLightbox(
        images: images,
        initialIndex: index.clamp(0, images.length - 1),
        onUseOnly: appPhotos && images.length > 1
            ? (memberId) => _useOnlyAppImage(primary, memberId)
            : null,
      ),
    );
  }

  /// Card photo box shared by «التحرير» and the quick editor.
  List<Widget> _cardImageBox(String primary, {String keyPrefix = 'card'}) {
    final po = _itemOverrides[primary] ?? const PromoItemOverride();
    final custom = po.cardImages;
    final members = [
      for (final id in _mergeGroupFor(primary) ?? [primary]) _productById(id),
    ].whereType<Product>().toList();
    final visible = _visibleArtMembers(primary);
    final appPhotos = custom.isEmpty && po.imageUrl == null;
    final hiddenCount = members.length - visible.length;
    final muted = context.palette.muted;
    return [
      Material(
        key: Key('$keyPrefix-image-box'),
        color: const Color(0xFFF8FAFC),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: Color(0xFF93C5FD), width: 1.4),
        ),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.image_outlined, size: 18),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    custom.isNotEmpty
                        ? 'صورك المخصصة (${custom.length}) — صور التطبيق مخفية'
                        : po.imageUrl != null
                            ? 'صورة من رابط — صور التطبيق مخفية'
                            : 'صور التطبيق (${visible.length})',
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            SizedBox(
              height: 70,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.only(top: 6),
                children: [
                  if (custom.isNotEmpty)
                    for (var i = 0; i < custom.length; i++)
                      _imageThumb(
                        Image.memory(custom[i], fit: BoxFit.contain),
                        key: Key('$keyPrefix-custom-thumb-$i'),
                        removeKey: Key('$keyPrefix-custom-remove-$i'),
                        onRemove: () => _removeCardImage(primary, i),
                        onOpen: () =>
                            unawaited(_openImageLightbox(primary, i)),
                      )
                  else if (!appPhotos)
                    _imageThumb(
                      ProductImage(
                        imageUrl: po.imageUrl,
                        fit: BoxFit.contain,
                        iconSize: 18,
                      ),
                      onOpen: () => unawaited(_openImageLightbox(primary, 0)),
                    )
                  else
                    for (var i = 0; i < visible.length; i++)
                      _imageThumb(
                        ProductImage(
                          imageUrl: visible[i].hasValidImageUrl
                              ? visible[i].imageUrl
                              : null,
                          fit: BoxFit.contain,
                          iconSize: 18,
                        ),
                        key: Key('$keyPrefix-app-thumb-${visible[i].id}'),
                        removeKey:
                            Key('$keyPrefix-app-remove-${visible[i].id}'),
                        removeTooltip: 'حذف هذه الصورة من الكارت',
                        onRemove: visible.length > 1
                            ? () => _hideAppImage(primary, visible[i].id)
                            : null,
                        onOpen: () =>
                            unawaited(_openImageLightbox(primary, i)),
                      ),
                ],
              ),
            ),
            if (appPhotos && hiddenCount > 0)
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: Key('$keyPrefix-restore-hidden-app'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    textStyle: const TextStyle(
                        fontSize: 11.5, fontWeight: FontWeight.w800),
                  ),
                  onPressed: () => _restoreHiddenAppImages(primary),
                  icon: const Icon(Icons.restore_rounded, size: 15),
                  label: Text('استرجاع كل صور التطبيق ($hiddenCount)'),
                ),
              ),
            const SizedBox(height: 4),
            Text(
              'انسخ أي صورة واضغط Ctrl+V هنا مباشرة أو اختر ملفاً من جهازك',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11, color: muted),
            ),
            if (_imageNotice != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  _imageNotice!,
                  key: Key('$keyPrefix-image-notice'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF15803D),
                  ),
                ),
              ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.icon(
                  key: Key('$keyPrefix-paste-image'),
                  onPressed: () => unawaited(_pasteCardImageButton(primary)),
                  icon: const Icon(Icons.content_paste_rounded, size: 16),
                  label: const Text('لصق صورة (Ctrl+V)'),
                ),
                OutlinedButton.icon(
                  key: Key('$keyPrefix-pick-image'),
                  onPressed: () =>
                      unawaited(_pickCardImage(primary, append: false)),
                  icon: const Icon(Icons.folder_open_rounded, size: 16),
                  label: Text(
                    custom.isEmpty ? 'اختيار من الملفات' : 'استبدال من الملفات',
                  ),
                ),
                if (custom.isNotEmpty)
                  OutlinedButton.icon(
                    key: Key('$keyPrefix-add-image'),
                    onPressed: () =>
                        unawaited(_pickCardImage(primary, append: true)),
                    icon: const Icon(
                      Icons.add_photo_alternate_outlined,
                      size: 16,
                    ),
                    label: const Text('+ إضافة صورة أخرى'),
                  ),
                TextButton.icon(
                  onPressed: () => unawaited(_pasteCardImageUrl(primary)),
                  icon: const Icon(Icons.link_rounded, size: 16),
                  label: const Text('رابط صورة'),
                ),
              ],
            ),
            if (custom.isNotEmpty)
              SwitchListTile(
                key: Key('$keyPrefix-paste-append'),
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Ctrl+V يضيف صورة إضافية معها (بدل الاستبدال)',
                  style: TextStyle(fontSize: 12),
                ),
                value: _pasteAppend,
                onChanged: (v) => setState(() => _pasteAppend = v),
              ),
            if (custom.isNotEmpty || po.imageUrl != null)
              TextButton.icon(
                key: Key('$keyPrefix-restore-app-images'),
                onPressed: () => _restoreAppImages(primary),
                icon: const Icon(Icons.restore_rounded, size: 16),
                label: const Text('استرجاع صور التطبيق الأصلية'),
              ),
          ],
          ),
        ),
      ),
    ];
  }

  /// Double-click on a card: «بيانات وتعديل الكارت».
  Future<void> _openQuickEditor(String id) async {
    final primary = _primaryOf(id);
    if (_quickEditId != null || _productById(primary) == null) return;
    setState(() {
      _quickEditId = primary;
      _imageNotice = null;
      _selectedLayerId = null;
      _swapMode = false;
      _selectedIds
        ..clear()
        ..add(id);
      _selectedProductId = id;
    });
    await showDialog<void>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: Dialog(
          key: const Key('quick-card-editor'),
          insetPadding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560, maxHeight: 760),
            child: ValueListenableBuilder<int>(
              valueListenable: _studioTick,
              builder: (_, __, ___) => _quickEditorBody(ctx, primary),
            ),
          ),
        ),
      ),
    );
    if (!mounted) return;
    setState(() {
      _quickEditId = null;
      _imageNotice = null;
    });
  }

  Widget _quickEditorBody(BuildContext ctx, String primary) {
    final product = _productById(primary);
    if (product == null) return const SizedBox.shrink();
    final group = _mergeGroupFor(primary);
    final po = _itemOverrides[primary] ?? const PromoItemOverride();
    void patch(PromoItemOverride Function(PromoItemOverride) f,
            {bool live = false}) =>
        _patchIds([primary], f, debounce: live);
    final members = [
      for (final mid in group ?? [primary]) _productById(mid),
    ].whereType<Product>().toList();
    final defaultTitle = members.length > 1
        ? mergedMagazineTitle([for (final m in members) m.name])
        : product.name;
    final prices = _cardPrices(product, po);
    final unit = po.weightDisplayUnit;
    final d = _weightDefaultsFor(_pageOverrides[_currentPage]);
    final weightShown =
        po.hideWeightPill ? false : (po.showWeightBadge ?? d.visible);
    final w = po.colSpan ?? 1;
    final h = po.rowSpan ?? 1;
    Widget section(String title) => Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 6),
          child: Text(
            title,
            style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
          ),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.edit_note_rounded),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'بيانات وتعديل الكارت',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 17),
                ),
              ),
              IconButton(
                tooltip: 'إغلاق (Esc)',
                onPressed: () => Navigator.pop(ctx),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
          Text(
            group == null ? product.name : 'كارت مدمج: ${members.length} أصناف',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: context.palette.muted),
          ),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ..._cardFrameControls('quick', [primary], po),
                  section('1. صورة الكارت'),
                  ..._cardImageBox(primary, keyPrefix: 'quick'),
                  section('2. الاسم والوصف'),
                  _StudioTextField(
                    key: ValueKey('quick-title-$primary'),
                    fieldKey: const Key('quick-title-field'),
                    text: po.displayName ?? defaultTitle,
                    hintText: defaultTitle,
                    labelText: 'وصف الكارت',
                    onChanged: (v) {
                      final t = v.trim();
                      patch(
                        (p) => t.isEmpty || t == defaultTitle
                            ? p.copyWith(clearName: true)
                            : p.copyWith(displayName: v),
                        live: true,
                      );
                    },
                  ),
                  ..._manualPriceFields(primary),
                  section('3. الوزن والسعر'),
                  _weightUnitSegments(
                    id: 'quick-weight-unit',
                    selected: unit ?? PromoWeightUnit.kg1,
                    onPick: (u) => _applyWeightUnit([primary], u),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    key: const Key('quick-price-preview'),
                    '${unit == null ? 'السعر' : 'سعر ${unit.label}'}: '
                    '${prices.list == null ? '' : 'قبل ${prices.list!.toStringAsFixed(2)} ← '}'
                    'العرض ${prices.offer.toStringAsFixed(2)}',
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: SwitchListTile(
                          key: const Key('quick-show-weight'),
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: const Text('إظهار شارة الوزن'),
                          value: weightShown,
                          onChanged: (v) => patch(
                            (p) => p.copyWith(
                              showWeightBadge: v,
                              hideWeightPill: false,
                            ),
                          ),
                        ),
                      ),
                      if (unit != null)
                        TextButton(
                          onPressed: () => _applyWeightUnit([primary], null),
                          child: const Text('إلغاء تسعير الوزن'),
                        ),
                    ],
                  ),
                  section('4. حجم الكارت'),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final s in const [
                        ('عادي', 1, 1),
                        ('عريض', 2, 1),
                        ('طويل', 1, 2),
                        ('بطل كبير', 2, 2),
                      ])
                        ChoiceChip(
                          key: Key('quick-size-${s.$2}x${s.$3}'),
                          label: Text(s.$1),
                          selected: w == s.$2 && h == s.$3,
                          onSelected: (_) => _setSpan(primary, s.$2, s.$3),
                        ),
                      if (group != null)
                        OutlinedButton.icon(
                          key: const Key('quick-unmerge'),
                          onPressed: () => _unmerge(primary),
                          icon: const Icon(Icons.call_split_rounded, size: 16),
                          label: const Text('فك الدمج'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: FilledButton.icon(
              key: const Key('quick-done'),
              onPressed: () => Navigator.pop(ctx),
              icon: const Icon(Icons.check_rounded),
              label: const Text('تم / إغلاق'),
            ),
          ),
        ],
      ),
    );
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
    if (_isManualId(id)) {
      setState(() {
        _bindManual(id, pageIndex, pages[pageIndex]);
        _selectedProductId = id;
        _swapMode = false;
      });
      _pushHistory();
      _markDirty();
      return;
    }
    if (_programMode) {
      _moveIdsToPageIndex([id], pageIndex);
      return;
    }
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
    // Program pages follow the program order; reorder programs instead.
    if (_programMode &&
        (pages[page].programPage != null || pages[j].programPage != null)) {
      return false;
    }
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
      final layers = _pageLayers[srcIndex];
      if (layers != null && layers.isNotEmpty) {
        var n = 0;
        _pageLayers[newIndex] = [
          for (final l in layers)
            l.copyWith(id: '${l.id}-d${DateTime.now().microsecondsSinceEpoch}-${n++}'),
        ];
        _scheduleLayerSave();
      }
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
    if (_slotsForPage(i, page).isNotEmpty) return;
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

  /// Studio shortcuts. Keys typed into a text field always reach the field,
  /// so Backspace / Delete / Ctrl+Z edit text instead of the page.
  KeyEventResult _onStudioKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (event is KeyDownEvent &&
        key == LogicalKeyboardKey.keyS &&
        (HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isMetaPressed)) {
      // Ctrl+S saves the project even while typing (never the browser page).
      if (widget.project != null) unawaited(_saveProject());
      return KeyEventResult.handled;
    }
    if (_textFieldFocused) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.space) {
      final down = event is! KeyUpEvent;
      if (down != _spaceHeld) setState(() => _spaceHeld = down);
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    final ctrl = keys.isControlPressed || keys.isMetaPressed;
    if (ctrl && key == LogicalKeyboardKey.keyZ) {
      keys.isShiftPressed ? _redo() : _undo();
      return KeyEventResult.handled;
    }
    if (ctrl && key == LogicalKeyboardKey.keyY) {
      _redo();
      return KeyEventResult.handled;
    }
    final arrow = switch (key) {
      LogicalKeyboardKey.arrowLeft => const Offset(-1, 0),
      LogicalKeyboardKey.arrowRight => const Offset(1, 0),
      LogicalKeyboardKey.arrowUp => const Offset(0, -1),
      LogicalKeyboardKey.arrowDown => const Offset(0, 1),
      _ => null,
    };
    if (arrow != null && !ctrl) {
      final step = keys.isShiftPressed ? 10.0 : 2.0;
      final design = _designLayerId;
      final layer = design == null ? null : _frameOf(_pageIndex).layer(design);
      if (layer != null && !layer.locked) {
        _frameLive(
          _pageIndex,
          _frameOf(_pageIndex).withLayer(promoMoveLayer(
            layer,
            arrow.dx * step / _pageW,
            arrow.dy * step / _pageH,
          )),
        );
        _nudgeCommit?.cancel();
        _nudgeCommit = Timer(const Duration(milliseconds: 450), () {
          if (mounted) _frameCommit();
        });
        return KeyEventResult.handled;
      }
      final card = _movableCardId;
      if (card != null) {
        _nudgeCard(card, arrow * step);
        return KeyEventResult.handled;
      }
    }
    if (ctrl &&
        key == LogicalKeyboardKey.keyV &&
        _contentBgSelected &&
        !kIsWeb) {
      unawaited(_pasteContentBgColor(_currentPage));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape && _contentBgSelected) {
      setState(() => _contentBgSelected = false);
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent &&
        (key == LogicalKeyboardKey.delete ||
            key == LogicalKeyboardKey.backspace)) {
      _deleteSelectedByKeyboard();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ─────────── «خلفية منطقة الأصناف» (behind the cards) ───────────

  /// Empty middle of the page clicked: the band behind the cards.
  void _selectContentBg() {
    if (!_canFramePage(_currentPage)) return;
    _studioFocusNode.requestFocus();
    setState(() {
      _contentBgSelected = true;
      _selectedProductId = null;
      _selectedIds.clear();
      _selectedLayerId = null;
      _designLayerId = null;
      _inspectorTab = 0;
      _inspectorCollapsed = false;
    });
  }

  void _setContentBgImage(int page, Uint8List raw) {
    if (!_canFramePage(page)) return;
    final bytes = _shrinkRaster(raw, maxSide: 2000);
    _editFrame(page, (f) => f.copyWith(contentBgImage: bytes));
    _showStudioMessage('تم وضع الصورة خلف الكروت (منطقة الأصناف فقط)');
  }

  void _setContentBgColor(int page, Color color) {
    if (!_canFramePage(page)) return;
    _editFrame(page, (f) => f.copyWith(contentBgColor: color));
  }

  /// Ctrl+V of text while the content area is selected: `#F5E6D3` /
  /// `8B5A2B` sets its colour. Other text pastes are left alone.
  bool _onPastedText(String text) {
    if (!mounted || !_contentBgSelected || _textFieldFocused) return false;
    final color = promoParseColor(text);
    if (color == null) return false;
    _setContentBgColor(_currentPage, color);
    _showStudioMessage(
        'تم لصق اللون ${promoColorHex(color)} لخلفية منطقة الأصناف');
    return true;
  }

  Future<void> _pasteContentBgColor(int page) async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final color = promoParseColor(data?.text ?? '');
    if (color == null) {
      _showStudioMessage('لا يوجد لون في الحافظة — انسخ كود مثل #F5E6D3');
      return;
    }
    _setContentBgColor(page, color);
  }

  Future<void> _copyContentBgColor(Color color) async {
    final hex = promoColorHex(color);
    await Clipboard.setData(ClipboardData(text: hex));
    if (mounted) _showStudioMessage('تم نسخ اللون $hex');
  }

  Future<void> _pasteContentBgImage(int page) async {
    final result = await WebImagePaste.readClipboard();
    if (!mounted) return;
    if (result.status == ClipboardImageStatus.image) {
      _setContentBgImage(page, result.bytes!);
      return;
    }
    setState(() => _contentBgSelected = true);
    _showStudioMessage(result.status == ClipboardImageStatus.blocked
        ? 'اضغط Ctrl+V الآن للصق صورة خلفية منطقة الأصناف'
        : 'لا توجد صورة في الحافظة — انسخ صورة ثم اضغط Ctrl+V');
  }

  Future<void> _uploadContentBgImage(int page) async {
    final bytes = await _pickImageBytes();
    if (bytes == null || !mounted) return;
    _setContentBgImage(page, bytes);
  }

  /// «تطبيق على كل الصفحات»: same middle background on every product page.
  void _contentBgToAllPages(PromoPageFrame from) {
    final pages = _pages;
    var count = 0;
    setState(() {
      for (var i = 0; i < pages.length; i++) {
        if (!_canFramePage(i)) continue;
        count++;
        _putFrame(
          i,
          _frameOf(i).copyWith(
            contentBgColor: from.contentBgColor,
            clearContentBgColor: from.contentBgColor == null,
            contentBgImage: from.contentBgImage,
            clearContentBgImage: from.contentBgImage == null,
            contentBgFit: from.contentBgFit,
            contentBgOpacity: from.contentBgOpacity,
          ),
        );
      }
    });
    _pushHistory();
    _markDirty();
    _showStudioMessage('تم تطبيق خلفية منطقة الأصناف على $count صفحة');
  }

  void _deleteLayers(Set<String> ids) {
    final page = _currentPage;
    setState(() {
      final next = [
        for (final l in _layersOf(page))
          if (!ids.contains(l.id)) l,
      ];
      if (next.isEmpty) {
        _pageLayers.remove(page);
      } else {
        _pageLayers[page] = next;
      }
      _selectedLayerId = null;
      _selectedLayerIds.clear();
    });
    _pushHistory();
    _scheduleLayerSave();
  }

  void _deleteSelectedByKeyboard() {
    if (_textFieldFocused) return;
    final layers = _layerSelection;
    if (layers.length > 1) {
      _deleteLayers(layers);
      return;
    }
    final layer = _selectedLayerId;
    if (layer != null) {
      _deleteLayer(layer);
      return;
    }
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
    for (final product in _manualProducts) {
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

  List<List<String>> _suggestMergeIdGroups({Set<String>? onlyIds}) {
    final free = [
      for (final product in _visibleProducts)
        if (_mergeGroupFor(product.id) == null &&
            (onlyIds == null || onlyIds.contains(product.id)))
          product,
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
    final groups = _suggestMergeIdGroups(
      onlyIds: _scopeAllPages
          ? null
          : {for (final p in _currentPageSlotProducts()) p.id},
    );
    if (!mounted) return;
    if (groups.isEmpty) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('اقتراح دمج المتشابه تلقائياً'),
          content: Text(
            _scopeAllPages
                ? 'لا توجد مجموعات من 2 إلى 4 أصناف بنفس السعر التقريبي وبداية الاسم.'
                : 'لا توجد أصناف متشابهة للدمج في هذه الصفحة.',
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
                  '${groups.length} مجموعات جاهزة للدمج في كروت واحدة '
                  '(${_scopeAllPages ? 'كل الصفحات' : 'هذه الصفحة فقط'}).',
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
    final pages = _pages;
    final list = [
      for (final i in indices ?? List<int>.generate(_keys.length, (i) => i))
        if (!_skipsExport(i, pages)) i,
    ];
    final total = list.length;
    final restoreViewer = _viewerOpen;
    final restoreLayer = _selectedLayerId;
    final restoreStamp = _stampProductId;
    setState(() {
      _viewerOpen = false;
      _selectedLayerId = null;
      _stampProductId = null;
    });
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
      if (mounted) {
        setState(() {
          _viewerOpen = restoreViewer;
          _selectedLayerId = restoreLayer;
          _stampProductId = restoreStamp;
        });
      }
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
                      if (draft.cardImages.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Image.memory(
                            draft.cardImages.first,
                            height: 72,
                            fit: BoxFit.contain,
                          ),
                        ),
                      OutlinedButton.icon(
                        onPressed: () async {
                          final bytes = await _pickImageBytes();
                          if (bytes == null) return;
                          setLocal(() => draft = draft.copyWith(
                                customImages: [bytes],
                                clearImage: true,
                              ));
                        },
                        icon: const Icon(Icons.image_rounded, size: 18),
                        label: Text(
                          draft.cardImages.isEmpty
                              ? 'صورة مخصصة للصنف'
                              : 'تغيير الصورة المخصصة',
                        ),
                      ),
                      if (draft.cardImages.isNotEmpty)
                        TextButton(
                          onPressed: () => setLocal(
                            () => draft = draft.copyWith(
                              clearImage: true,
                              customImages: const [],
                            ),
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
    final picked = await showPromoColorPicker(
      context,
      initial: initial,
      title: 'لون خلفية الكارت',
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
          if (override?.hasRect ?? false) ...[
            Text(
              'حجم الكارت ${(((override!.rectW! * _pageW) / ((override.baseRefW ?? override.rectW!) * _pageW)) * 100).round()}%',
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
            ),
            Slider(
              key: const Key('card-size-slider'),
              value: (override.rectW! / (override.baseRefW ?? override.rectW!))
                  .clamp(0.5, 2.0),
              min: 0.5,
              max: 2.0,
              onChanged: (v) => _scaleSelectedCards(v, commit: false),
              onChangeEnd: (v) => _scaleSelectedCards(v, commit: true),
            ),
            TextButton(
              key: const Key('card-size-reset'),
              onPressed: () => _scaleSelectedCards(1, commit: true),
              child: const Text('إعادة الحجم 100%'),
            ),
          ] else ...[
            Text(
              'حجم الكارت ${(override?.cardScale ?? _style.cardScale).toStringAsFixed(2)}',
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
            ),
            Slider(
              value:
                  (override?.cardScale ?? _style.cardScale).clamp(0.65, 1.50),
              min: 0.65,
              max: 1.50,
              divisions: 17,
              onChanged: (v) => _patchSelection(
                (prev) => prev.copyWith(cardScale: v),
              ),
            ),
          ],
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
                                  !cur.isCover &&
                                  _slotsForPage(
                                    page.clamp(0, pagesNow.length - 1),
                                    cur,
                                  ).isEmpty;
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

  double get _effectiveZoom =>
      _canvasZoom == _CanvasZoom.fit ? 1 : _zoomValue;

  void _setZoom(double? value) {
    setState(() {
      if (value == null) {
        _canvasZoom = _CanvasZoom.fit;
      } else {
        _canvasZoom = _CanvasZoom.manual;
        _zoomValue = value.clamp(0.4, 3.0);
      }
      _canvasTransform.value = Matrix4.identity();
    });
  }

  var _middlePan = false;

  Widget _wrapCanvas(Widget canvas) {
    Widget body;
    if (_canvasZoom == _CanvasZoom.fit) {
      body = Padding(
        padding: const EdgeInsets.all(10),
        child: Center(
          child: AspectRatio(
            aspectRatio: _pageW / _pageH,
            child: FittedBox(
              fit: BoxFit.contain,
              child: canvas,
            ),
          ),
        ),
      );
    } else {
      final scale = _zoomValue;
      body = ValueListenableBuilder<bool>(
        valueListenable: _canvasPanLock,
        builder: (context, locked, _) {
          return InteractiveViewer(
            transformationController: _canvasTransform,
            constrained: false,
            scaleEnabled: false,
            panEnabled: !locked,
            alignment: Alignment.center,
            boundaryMargin: const EdgeInsets.all(600),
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
    final panning = _spaceHeld && _canvasZoom == _CanvasZoom.manual;
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerSignal: (event) {
        if (event is! PointerScrollEvent) return;
        if (!HardwareKeyboard.instance.isControlPressed) return;
        GestureBinding.instance.pointerSignalResolver.register(event, (e) {
          final dy = (e as PointerScrollEvent).scrollDelta.dy;
          if (dy == 0) return;
          final base = _effectiveZoom;
          _setZoom(base * (dy > 0 ? 0.9 : 1.1));
        });
      },
      onPointerDown: (e) {
        _middlePan = e.buttons == kMiddleMouseButton;
      },
      onPointerMove: (e) {
        if (_canvasZoom != _CanvasZoom.manual) return;
        if (!_middlePan && !_spaceHeld) return;
        _canvasTransform.value =
            Matrix4.translationValues(e.delta.dx, e.delta.dy, 0)
                .multiplied(_canvasTransform.value);
      },
      onPointerUp: (_) => _middlePan = false,
      onPointerCancel: (_) => _middlePan = false,
      child: MouseRegion(
        cursor: panning ? SystemMouseCursors.grab : MouseCursor.defer,
        child: IgnorePointer(ignoring: panning, child: body),
      ),
    );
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

  // ───────────────────────── Free layers ─────────────────────────

  Future<void> _loadLayers() async {
    final layers = await PromoFreeLayerStore.loadLayers();
    final hidden = await PromoFreeLayerStore.loadHidden();
    if (!mounted) return;
    setState(() {
      _pageLayers
        ..clear()
        ..addAll(layers);
      _hiddenPages
        ..clear()
        ..addAll(hidden);
    });
  }

  void _scheduleLayerSave() {
    if (widget.project != null) {
      _markDirty();
      return;
    }
    _layerSaveTimer?.cancel();
    _layerSaveTimer = Timer(const Duration(milliseconds: 500), () {
      unawaited(PromoFreeLayerStore.saveLayers(_pageLayers));
      unawaited(PromoFreeLayerStore.saveHidden(_hiddenPages));
    });
  }

  int get _currentPage {
    final count = _pages.length;
    return count == 0 ? 0 : _pageIndex.clamp(0, count - 1);
  }

  List<PromoFreeLayer> _layersOf(int page) => _pageLayers[page] ?? const [];

  PromoFreeLayer? get _selectedLayer {
    final id = _selectedLayerId;
    if (id == null) return null;
    for (final layer in _layersOf(_currentPage)) {
      if (layer.id == id) return layer;
    }
    return null;
  }

  var _layerSeq = 0;
  String _newLayerId() =>
      'L${DateTime.now().microsecondsSinceEpoch}-${_layerSeq++}';

  void _addLayer(PromoFreeLayer layer) {
    final page = _currentPage;
    setState(() {
      _pageLayers[page] = [..._layersOf(page), layer];
      _selectedLayerId = layer.id;
      _selectedProductId = null;
      _selectedIds.clear();
      _inspectorTab = 2;
    });
    _pushHistory();
    _scheduleLayerSave();
  }

  void _updateLayerOn(
    int page,
    String id,
    PromoFreeLayer Function(PromoFreeLayer layer) update, {
    bool commit = true,
  }) {
    final list = _layersOf(page);
    final i = list.indexWhere((l) => l.id == id);
    if (i < 0) return;
    setState(() {
      _pageLayers[page] = [...list]..[i] = update(list[i]);
    });
    if (commit) _pushHistoryDebounced();
    _scheduleLayerSave();
  }

  void _updateLayer(String id, PromoFreeLayer Function(PromoFreeLayer) f) =>
      _updateLayerOn(_currentPage, id, f);

  /// Primary layer + Ctrl / Shift additions still on the current page.
  Set<String> get _layerSelection {
    final primary = _selectedLayerId;
    if (primary == null) return const {};
    final onPage = {for (final l in _layersOf(_currentPage)) l.id};
    return {
      for (final id in _selectedLayerIds)
        if (onPage.contains(id)) id,
      primary,
    };
  }

  void _selectLayer(String id, {bool additive = false}) {
    final primary = _selectedLayerId;
    if (!additive || primary == null) {
      _selectedLayerIds.clear();
      _selectedLayerId = id;
      return;
    }
    final next = {..._layerSelection};
    if (next.add(id)) {
      _selectedLayerId = id;
    } else {
      next.remove(id);
      if (id == primary) _selectedLayerId = next.firstOrNull;
    }
    _selectedLayerIds
      ..clear()
      ..addAll(next);
  }

  /// End of a (multi-)drag on the canvas: one history step.
  void _moveLayers(int page, Set<String> ids, Offset d) {
    setState(() {
      _pageLayers[page] = [
        for (final l in _layersOf(page))
          ids.contains(l.id)
              ? l.copyWith(
                  x: (l.x + d.dx).clamp(0.0, 1.0),
                  y: (l.y + d.dy).clamp(0.0, 1.0),
                )
              : l,
      ];
    });
    _pushHistory();
    _scheduleLayerSave();
  }

  /// One history step for an edit over several layers of the current page.
  void _editLayers(
    Set<String> ids,
    PromoFreeLayer Function(PromoFreeLayer) f,
  ) {
    final page = _currentPage;
    final list = _layersOf(page);
    if (!list.any((l) => ids.contains(l.id))) return;
    setState(() {
      _pageLayers[page] = [
        for (final l in list) ids.contains(l.id) ? f(l) : l,
      ];
    });
    _pushHistory();
    _scheduleLayerSave();
  }

  Set<String> get _pageStampIds => {
        for (final l in _layersOf(_currentPage))
          if (l.kind == PromoLayerKind.price) l.id,
      };

  /// «تحديد كل الأسعار في الصفحة».
  void _selectAllStamps() {
    final ids = _pageStampIds;
    if (ids.isEmpty) return;
    setState(() {
      if (!ids.contains(_selectedLayerId)) _selectedLayerId = ids.first;
      _selectedLayerIds
        ..clear()
        ..addAll(ids);
      _selectedProductId = null;
      _selectedIds.clear();
      _inspectorTab = 2;
    });
  }

  /// «نسخ هذا التنسيق لكل أسعار الصفحة»; new stamps follow it too.
  void _copyStampStyleToPage(PromoFreeLayer from) {
    _stampStyle = from.badgeStyle;
    _stampScale = from.scale;
    _stampTag = from.tagStyle;
    _editLayers(
      _pageStampIds,
      (l) => l.copyWith(
        badgeStyle: from.badgeStyle,
        tagStyle: from.tagStyle,
        scale: from.scale,
        rotation: from.rotation,
        currency: from.currency,
      ),
    );
    _showStudioMessage('تم نسخ التنسيق لكل أسعار الصفحة');
  }

  void _deleteLayer(String id) {
    final page = _currentPage;
    setState(() {
      final next = [
        for (final l in _layersOf(page))
          if (l.id != id) l,
      ];
      if (next.isEmpty) {
        _pageLayers.remove(page);
      } else {
        _pageLayers[page] = next;
      }
      if (_selectedLayerId == id) _selectedLayerId = null;
    });
    _pushHistory();
    _scheduleLayerSave();
  }

  void _duplicateLayer(String id) {
    final layer = _layersOf(_currentPage).where((l) => l.id == id).firstOrNull;
    if (layer == null) return;
    _addLayer(layer.copyWith(
      id: _newLayerId(),
      x: (layer.x + 0.04).clamp(0.0, 1.0),
      y: (layer.y + 0.04).clamp(0.0, 1.0),
    ));
  }

  /// [delta] > 0 brings the layer forward (drawn later).
  void _reorderLayer(String id, int delta) {
    final page = _currentPage;
    final list = [..._layersOf(page)];
    final i = list.indexWhere((l) => l.id == id);
    final j = i + delta;
    if (i < 0 || j < 0 || j >= list.length) return;
    final layer = list.removeAt(i);
    list.insert(j, layer);
    setState(() => _pageLayers[page] = list);
    _pushHistory();
    _scheduleLayerSave();
  }

  void _addTextLayer() {
    _addLayer(PromoFreeLayer(
      id: _newLayerId(),
      kind: PromoLayerKind.text,
      text: '',
      width: 0.5,
      y: 0.3,
      color: _effectivePrimary,
    ));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _layerTextFocus.requestFocus();
    });
  }

  void _addFreePriceLayer() => _addLayer(PromoFreeLayer(
        id: _newLayerId(),
        kind: PromoLayerKind.price,
        price: 99.95,
        oldPrice: 120,
        badgeStyle: _stampStyle,
        scale: _stampScale,
        tagStyle: _stampTag,
      ));

  Future<void> _addImageLayer() async {
    final bytes = await _pickImageBytes();
    if (bytes == null || !mounted) return;
    _addLayer(PromoFreeLayer(
      id: _newLayerId(),
      kind: PromoLayerKind.image,
      width: 0.25,
      imageBytes: _shrinkRaster(bytes, maxSide: 900),
    ));
  }

  Future<void> _replaceLayerImage(String id) async {
    final bytes = await _pickImageBytes();
    if (bytes == null || !mounted) return;
    _updateLayer(
      id,
      (l) => l.copyWith(imageBytes: _shrinkRaster(bytes, maxSide: 900)),
    );
  }

  void _toggleHiddenPage(int page) {
    setState(() {
      if (!_hiddenPages.remove(page)) _hiddenPages.add(page);
    });
    _pushHistory();
    _scheduleLayerSave();
  }

  // ─────────────────── Price transfer «سحب الأسعار» ───────────────────

  /// Items offered by the stamp panel: the chosen source page (merged cards
  /// expanded to every variant) or every magazine item, filtered by search.
  List<Product> _stampCandidates() {
    final pages = _pages;
    final src = _stampSourcePage;
    final pool = <Product>[];
    final seen = <String>{};
    void addWithGroup(Product p) {
      for (final item in _mergedByPrimary[p.id] ?? [p]) {
        if (seen.add(item.id)) pool.add(item);
      }
    }

    if (src != null && src >= 0 && src < pages.length) {
      for (final p in _slotsForPage(src, pages[src])) {
        addWithGroup(p);
      }
    } else {
      for (final p in _orderedProducts) {
        if (!_excludedIds.contains(p.id) && seen.add(p.id)) pool.add(p);
      }
    }
    final q = _stampQuery.trim();
    if (q.isEmpty) return pool;
    return [
      for (final p in pool)
        if (arabicSearchContains(p.name, q) ||
            (p.barcode ?? '').contains(q))
          p,
    ];
  }

  Set<String> _stampedIdsOn(int page) => {
        for (final l in _layersOf(page))
          if (l.kind == PromoLayerKind.price && l.linkedProductId != null)
            l.linkedProductId!,
      };

  /// Product id → page of the linked stamp that moved it off its promo
  /// page («إزالة الأصناف المنقولة»). Derived from the stamps, so deleting
  /// a stamp or Ctrl+Z brings the item back.
  Map<String, int> get _transferredTo => {
        for (final e in _pageLayers.entries)
          for (final l in e.value)
            if (l.transferred && l.linkedProductId != null)
              l.linkedProductId!: e.key,
      };

  /// Every item of page [i], merged cards expanded.
  List<Product> _pageItems(int i, _FlyerPageModel model) {
    final merged = _mergedByPrimary;
    return [
      for (final p in _slotsForPage(i, model)) ...(merged[p.id] ?? [p]),
    ];
  }

  /// Page [i] cards minus those whose items were all moved to another page.
  List<Product> _renderSlots(
    int i,
    _FlyerPageModel model, [
    Map<String, int>? moved,
  ]) {
    final slots = _slotsForPage(i, model);
    final to = moved ?? _transferredTo;
    if (to.isEmpty) return slots;
    bool gone(String id) {
      final page = to[id];
      return page != null && page != i;
    }

    final merged = _mergedByPrimary;
    return [
      for (final p in slots)
        if (!(merged[p.id] ?? [p]).every((m) => gone(m.id))) p,
    ];
  }

  /// «تم نقل كل الأصناف لتصميم شركة»: skipped by viewer / PNG / PDF.
  bool _autoHidden(
    int i,
    List<_FlyerPageModel> pages, [
    Map<String, int>? moved,
  ]) {
    if (i < 0 || i >= pages.length || pages[i].isCover) return false;
    final to = moved ?? _transferredTo;
    if (to.isEmpty) return false;
    return _slotsForPage(i, pages[i]).isNotEmpty &&
        _renderSlots(i, pages[i], to).isEmpty;
  }

  bool _skipsExport(int i, List<_FlyerPageModel> pages) =>
      _hiddenPages.contains(i) || _autoHidden(i, pages);

  static String _latinDigits(String s) {
    final out = StringBuffer();
    for (final r in s.runes) {
      if (r >= 0x0660 && r <= 0x0669) {
        out.writeCharCode(0x30 + r - 0x0660);
      } else if (r >= 0x06F0 && r <= 0x06F9) {
        out.writeCharCode(0x30 + r - 0x06F0);
      } else {
        out.writeCharCode(r);
      }
    }
    return out.toString();
  }

  /// «ابحث عن صفحة»: page number («4» / «ص ٤»), page / program name or any
  /// item name; Arabic digits and the wrong keyboard layout still match.
  List<int> _stampSourceMatches(
    List<_FlyerPageModel> pages,
    int current,
    String query,
  ) {
    final q = _latinDigits(query.trim());
    final number = int.tryParse(
      q.replaceAll(
          RegExp(r'(صفحة|ص|page|p|\s|\.|#)', caseSensitive: false), ''),
    );
    final out = <int>[];
    for (var i = 0; i < pages.length; i++) {
      if (i == current || pages[i].isCover) continue;
      final items = _pageItems(i, pages[i]);
      if (items.isEmpty) continue;
      if (q.isEmpty || number == i + 1) {
        out.add(i);
        continue;
      }
      if (number != null) continue;
      final name = _programPageNameFor(pages, i) ?? '';
      final origin = _programOriginFor(pages, i) ?? '';
      final hit = matchesWithLayout(
        q,
        (v) =>
            arabicSearchContains(name, v) ||
            arabicSearchContains(origin, v) ||
            items.any((p) => arabicSearchContains(p.name, v)),
      );
      if (hit) out.add(i);
    }
    return out;
  }

  String _stampPageTitle(List<_FlyerPageModel> pages, int i) {
    final name = _programPageNameFor(pages, i);
    final count = _pageItems(i, pages[i]).length;
    return 'ص ${i + 1}${name == null ? '' : ' • $name'} ($count أصناف)';
  }

  static Offset _cascadeAt(int n) =>
      Offset(0.2 + (n % 4) * 0.2, 0.25 + ((n ~/ 4) % 4) * 0.17);

  /// «إنزال المحدد للديزاين»: ticked items cascade onto the page (1 undo).
  void _dropCheckedStamps(List<Product> candidates) {
    final page = _currentPage;
    final placed = _stampedIdsOn(page);
    final picks = [
      for (final p in candidates)
        if (_stampChecked.contains(p.id) && !placed.contains(p.id)) p,
    ];
    if (picks.isEmpty) return;
    var n = _layersOf(page).where((l) => l.kind == PromoLayerKind.price).length;
    final added = [for (final p in picks) _stampLayerFor(p, _cascadeAt(n++))];
    setState(() {
      _pageLayers[page] = [..._layersOf(page), ...added];
      _selectedLayerId = added.last.id;
      _selectedLayerIds
        ..clear()
        ..addAll(added.map((l) => l.id));
      _selectedProductId = null;
      _selectedIds.clear();
      _stampChecked.clear();
    });
    _pushHistory();
    _scheduleLayerSave();
    _showStudioMessage('تم إنزال ${added.length} سعر للديزاين');
  }

  ({double price, double? oldPrice}) _stampPrices(Product p) {
    final prices = _cardPrices(p, _itemOverrides[p.id]);
    final offer = prices.offer;
    final list = prices.list;
    return (
      price: offer,
      oldPrice: list != null && list > offer + 0.009 ? list : null,
    );
  }

  PromoFreeLayer _stampLayerFor(Product p, Offset at) {
    final prices = _stampPrices(p);
    return PromoFreeLayer(
      id: _newLayerId(),
      kind: PromoLayerKind.price,
      x: at.dx.clamp(0.0, 1.0),
      y: at.dy.clamp(0.0, 1.0),
      price: prices.price,
      oldPrice: prices.oldPrice,
      badgeStyle: _stampStyle,
      scale: _stampScale,
      tagStyle: _stampTag,
      linkedProductId: p.id,
      transferred: _stampTransfer,
    );
  }

  void _armStamp(String id) {
    setState(() {
      _stampProductId = _stampProductId == id ? null : id;
      _selectedLayerId = null;
    });
  }

  void _placeStamp(Product product, Offset at, {bool advance = false}) {
    final page = _currentPage;
    final layer = _stampLayerFor(product, at);
    setState(() {
      _pageLayers[page] = [..._layersOf(page), layer];
      _selectedLayerId = layer.id;
      if (advance) {
        final placed = _stampedIdsOn(page);
        _stampProductId = _stampCandidates()
            .where((c) => !placed.contains(c.id))
            .firstOrNull
            ?.id;
      }
    });
    _pushHistory();
    _scheduleLayerSave();
  }

  void _stampAt(Offset at) {
    final id = _stampProductId;
    final product = id == null ? null : _productById(id);
    if (product == null) return;
    _placeStamp(product, at, advance: true);
  }

  void _dropStamp(String productId, Offset at) {
    final product = _productById(productId);
    if (product == null) return;
    _placeStamp(product, at);
  }

  /// «+»: cascades stamps over the page so they can be dragged into place.
  void _stampAtNextSlot(Product product) {
    final n = _layersOf(_currentPage)
        .where((l) => l.kind == PromoLayerKind.price)
        .length;
    _placeStamp(product, _cascadeAt(n));
  }

  void _applyStampStyleToPage() {
    final page = _currentPage;
    final list = _layersOf(page);
    if (list.every((l) => l.kind != PromoLayerKind.price)) return;
    setState(() {
      _pageLayers[page] = [
        for (final l in list)
          l.kind == PromoLayerKind.price
              ? l.copyWith(
                  badgeStyle: _stampStyle,
                  scale: _stampScale,
                  tagStyle: _stampTag,
                )
              : l,
      ];
    });
    _pushHistory();
    _scheduleLayerSave();
  }

  void _refreshLinkedPrices() {
    var count = 0;
    setState(() {
      for (final entry in _pageLayers.entries.toList()) {
        _pageLayers[entry.key] = [
          for (final l in entry.value)
            if (l.kind == PromoLayerKind.price &&
                l.linkedProductId != null &&
                _productById(l.linkedProductId!) != null)
              () {
                count++;
                final prices = _stampPrices(_productById(l.linkedProductId!)!);
                return l.copyWith(
                  price: prices.price,
                  oldPrice: prices.oldPrice,
                  clearOldPrice: prices.oldPrice == null,
                );
              }()
            else
              l,
        ];
      }
    });
    _pushHistory();
    _scheduleLayerSave();
    _showStudioMessage(count == 0
        ? 'لا توجد أسعار مرتبطة بأصناف'
        : 'تم تحديث $count سعر من بيانات العرض');
  }

  // ─────────────────── Supplier artwork pages ───────────────────

  static bool _isPdf(Uint8List bytes) =>
      bytes.length > 4 &&
      bytes[0] == 0x25 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x44 &&
      bytes[3] == 0x46;

  /// PNG / JPG / WebP, or a PDF rasterised page by page (max [maxPages]).
  Future<List<Uint8List>> _pickArtworkImages({int maxPages = 24}) async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp', 'pdf'],
    );
    if (file == null) return const [];
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) return const [];
    if (!_isPdf(bytes)) return [_shrinkRaster(bytes, maxSide: 1600)];
    if (!mounted) return const [];
    setState(() {
      _busy = true;
      _progressLabel = 'جاري تحويل ملف PDF إلى صور…';
    });
    final out = <Uint8List>[];
    try {
      await for (final page in Printing.raster(bytes, dpi: 144)) {
        out.add(await page.toPng());
        if (out.length >= maxPages) break;
      }
    } catch (e) {
      _showStudioMessage('تعذر قراءة ملف PDF: $e');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progressLabel = null;
        });
      }
    }
    return out;
  }

  /// «صفحة تصميم شركة جاهز»: each image / PDF page becomes a full-bleed
  /// supplier page (brand layout «صفحة كاملة لشركة»), ready for stamps.
  Future<void> _addArtworkPages() async {
    final images = await _pickArtworkImages();
    if (images.isEmpty || !mounted) return;
    final start = _pages.length;
    setState(() {
      for (var k = 0; k < images.length; k++) {
        _extraPages.add(const _FlyerPageModel.promoBlank(
          categoryLabel: 'تصميم شركة',
        ));
        _brandPages[start + k] = PromoBrandPageConfig(
          layout: PromoBrandPageLayout.fullBrand,
          zones: {
            PromoBrandZoneId.full: PromoBrandZoneConfig(
              zoneId: PromoBrandZoneId.full,
              backgroundBytes: images[k],
              bgFit: PromoZoneBgFit.fill,
            ),
          },
        );
      }
      _pageIndex = start;
      _selectedZoneId = PromoBrandZoneId.full;
      _selectedProductId = null;
      _selectedLayerId = null;
      _inspectorTab = 2;
    });
    _ensureKeys();
    _pushHistory();
    _scheduleBrandSave();
    _showStudioMessage(images.length == 1
        ? 'تمت إضافة صفحة تصميم الشركة — اسحب الأسعار عليها'
        : 'تمت إضافة ${images.length} صفحات تصميم من ملف PDF');
  }

  // ─────────────────── Page structure (program pages) ───────────────────

  List<String> _pageKeys(List<_FlyerPageModel> pages) => [
        for (var i = 0; i < pages.length; i++)
          pages[i].programPage == null
              ? 'x$i'
              : 'p${pages[i].programPage}:${pages[i].subPage}',
      ];

  /// Drops page-indexed state of program pages that vanished (emptied
  /// continuation pages) after a move.
  void _reconcileRemovedPages(List<String> before) {
    final after = _pageKeys(_pages).toSet();
    for (var i = before.length - 1; i >= 0; i--) {
      if (before[i].startsWith('p') && !after.contains(before[i])) {
        _reindexBrandAfterRemove(i);
        _reindexPageOverridesAfterRemove(i);
        if (_pageIndex > i) _pageIndex--;
      }
    }
  }

  Set<String> _withGroups(Iterable<String> ids) {
    final all = <String>{};
    for (final id in ids) {
      all.add(id);
      final group = _mergeGroupFor(id);
      if (group != null) all.addAll(group);
    }
    return all;
  }

  void _moveIdsToPageIndex(List<String> ids, int pageIndex) {
    final pages = _pages;
    if (pageIndex < 0 || pageIndex >= pages.length) return;
    final target = pages[pageIndex];
    final progPage = target.programPage;
    if (progPage == null || target.isCover) {
      _showStudioMessage('اختر صفحة أصناف من صفحات البرنامج');
      return;
    }
    final before = _pageKeys(pages);
    final targetKey = before[pageIndex];
    setState(() {
      for (final id in _withGroups(ids)) {
        _progPageOf[id] = progPage;
        if (target.subPage == 0) {
          _progSub.remove(id);
        } else {
          _progSub[id] = target.subPage;
        }
        if (_isManualId(id)) _bindManual(id, pageIndex, target);
      }
      _reconcileRemovedPages(before);
      final idx = _pageKeys(_pages).indexOf(targetKey);
      if (idx >= 0) _pageIndex = idx;
      _selectedProductId = ids.first;
      _swapMode = false;
    });
    _ensureKeys();
    _pushHistory();
  }

  /// Inserts [count] continuation pages after the current program page and
  /// returns the first new sub-page number.
  int _openSubPages(_FlyerPageModel page, int index, int count) {
    final progPage = page.programPage!;
    final s = page.subPage;
    for (final entry in _progPageOf.entries) {
      if (entry.value != progPage) continue;
      final sub = _progSub[entry.key] ?? 0;
      if (sub > s) _progSub[entry.key] = sub + count;
    }
    for (final e in _manualBind.entries.toList()) {
      final b = e.value;
      if (b.programPage != progPage || b.subPage <= s) continue;
      _manualBind[e.key] = b.copyWith(subPage: b.subPage + count);
    }
    _shiftPageStateFrom(index + 1, count);
    return s + 1;
  }

  void _moveSelectionToNewPage() {
    final ids = _selection.toList();
    if (ids.isEmpty) return;
    if (!_programMode) {
      _showStudioMessage('النقل لصفحة جديدة متاح لمجلات برامج الترويج');
      return;
    }
    final pages = _pages;
    final i = _currentPage;
    final page = pages[i];
    if (page.programPage == null) return;
    final moving = _withGroups(ids);
    if (page.products.every((p) => moving.contains(p.id))) {
      _showStudioMessage('حدد جزءاً من أصناف الصفحة فقط');
      return;
    }
    setState(() {
      final sub = _openSubPages(page, i, 1);
      for (final id in moving) {
        _progPageOf[id] = page.programPage!;
        _progSub[id] = sub;
      }
      _pageIndex = i + 1;
      _selectedIds.clear();
      _selectedProductId = null;
    });
    _ensureKeys();
    _pushHistory();
    _showStudioMessage('تم نقل ${ids.length} صنف إلى صفحة جديدة بعد الصفحة الحالية');
  }

  /// «تقسيم الصفحة تلقائياً»: [per] items per page; extra pages follow.
  void _splitCurrentPage(int per) {
    if (!_programMode) {
      _setStyle(_style.copyWith(
        layout: per <= 9
            ? PromoFlyerLayout.standard9
            : PromoFlyerLayout.dense12,
      ));
      return;
    }
    final pages = _pages;
    final i = _currentPage;
    final page = pages[i];
    final items = _slotsForPage(i, page);
    if (page.programPage == null || items.length <= per) {
      _showStudioMessage('الصفحة فيها ${items.length} صنف — لا حاجة للتقسيم');
      return;
    }
    final chunks = (items.length / per).ceil();
    final layout = per <= 9
        ? PromoFlyerLayout.standard9
        : (per <= 12 ? PromoFlyerLayout.dense12 : PromoFlyerLayout.bento);
    setState(() {
      final first = _openSubPages(page, i, chunks - 1);
      for (var k = 0; k < items.length; k++) {
        final chunk = k ~/ per;
        for (final id in _withGroups([items[k].id])) {
          _progPageOf[id] = page.programPage!;
          if (chunk == 0) {
            if (page.subPage == 0) {
              _progSub.remove(id);
            } else {
              _progSub[id] = page.subPage;
            }
          } else {
            _progSub[id] = first + chunk - 1;
          }
        }
      }
      for (var p = i; p < i + chunks; p++) {
        final o = _pageOverrides[p] ?? const PageCustomOverride();
        _pageOverrides[p] = o.copyWith(
          layout: layout,
          bentoCols: layout.isBento ? 4 : null,
        );
      }
    });
    _ensureKeys();
    _pushHistory();
    _showStudioMessage('تم تقسيم الصفحة إلى $chunks صفحات ($per صنف لكل صفحة)');
  }

  void _restoreExcluded(String id) {
    setState(() => _excludedIds.remove(id));
    _ensureKeys();
    _pushHistory();
  }

  // ─────────────────── Scope-aware page style ───────────────────

  List<int> get _scopePages {
    final pages = _pages;
    if (!_scopeAllPages) return [_currentPage];
    return [
      for (var i = 0; i < pages.length; i++)
        if (!pages[i].isCover && !pages[i].isPromoBlank) i,
    ];
  }

  void _patchPages(PageCustomOverride Function(PageCustomOverride o) patch) {
    setState(() {
      for (final i in _scopePages) {
        final next = patch(_pageOverrides[i] ?? const PageCustomOverride());
        if (next.isBlank) {
          _pageOverrides.remove(i);
        } else {
          _pageOverrides[i] = next;
        }
      }
    });
    _ensureKeys();
    _pushHistory();
  }

  PromoFlyerLayout _layoutOfPage(int i) =>
      _pageOverrides[i]?.layout ?? _style.layout;

  void _applyLayoutScoped(PromoFlyerLayout layout) {
    if (_scopeAllPages) {
      _setStyle(_style.copyWith(layout: layout));
      _patchPages((o) => o.copyWith(clearLayout: true, freeform: false));
    } else {
      _patchPages((o) => o.copyWith(layout: layout, freeform: false));
    }
    // Explicit preset: re-lay the cards out neatly (part of the same step).
    setState(() => _materializeRects(force: true, only: _scopePages));
  }

  void _applyGapScoped(PromoGridGap gap) {
    if (_scopeAllPages) {
      _setStyle(_style.copyWith(gridGap: gap));
      _patchPages((o) => o.copyWith(clearGridGap: true));
      return;
    }
    _patchPages((o) => o.copyWith(gridGap: gap));
    setState(() => _materializeRects(force: true, only: _scopePages));
  }

  void _applyBadgeStyleScoped(PromoPriceBadgeStyle style) {
    if (_scopeAllPages) {
      _setStyle(_style.copyWith(priceBadgeStyle: style));
      _patchPages((o) => o.copyWith(clearPriceBadgeStyle: true));
      return;
    }
    _patchPages((o) => o.copyWith(priceBadgeStyle: style));
  }

  /// Page presets: bento base columns + spans of the page's cards.
  void _applyBentoPreset(String preset) {
    final pages = _pages;
    final cols = switch (preset) {
      'centerHero' || 'mixed' || 'g4x4' => 4,
      'g2x3' => 2,
      _ => 3,
    };
    setState(() {
      for (final i in _scopePages) {
        if (i >= pages.length) continue;
        final items = _slotsForPage(i, pages[i]);
        for (var k = 0; k < items.length; k++) {
          final id = items[k].id;
          final prev = _itemOverrides[id] ?? const PromoItemOverride();
          var next = prev.copyWith(clearSpan: true, hero: false);
          if (k == 0 && preset == 'centerHero') {
            next = next.copyWith(colSpan: 2, rowSpan: 2);
          } else if (k == 0 && preset == 'topHero') {
            next = next.copyWith(colSpan: 3, rowSpan: 2);
          } else if (preset == 'mixed' && k % 5 == 0) {
            next = next.copyWith(colSpan: 2, rowSpan: 1);
          }
          _itemOverrides[id] = next;
        }
        final o = _pageOverrides[i] ?? const PageCustomOverride();
        _pageOverrides[i] = o.copyWith(
          layout: PromoFlyerLayout.bento,
          bentoCols: cols,
          centerHero: preset == 'centerHero',
          freeform: false,
        );
      }
      _materializeRects(force: true, only: _scopePages);
    });
    _ensureKeys();
    _pushHistory();
    _rememberOverrides();
  }

  void _setFreeform(bool on) =>
      _patchPages((o) => o.copyWith(freeform: on));

  // ─────────────────── Card editing on canvas ───────────────────

  void _patchIds(
    Iterable<String> ids,
    PromoItemOverride Function(PromoItemOverride prev) patch, {
    bool debounce = false,
  }) {
    final list = ids.toList();
    if (list.isEmpty) return;
    setState(() {
      for (final id in list) {
        _itemOverrides[id] = patch(_itemOverrides[id] ?? const PromoItemOverride());
      }
    });
    if (debounce) {
      _pushHistoryDebounced();
    } else {
      _pushHistory();
    }
    _rememberOverrides();
  }

  /// Bento span for [id]; switches the page to bento so the size shows.
  void _setSpan(String id, int w, int h) {
    final page = _currentPage;
    setState(() {
      final o = _pageOverrides[page] ?? const PageCustomOverride();
      final layout = o.layout ?? _style.layout;
      if (!layout.isBento && !o.freeform) {
        _pageOverrides[page] = o.copyWith(
          layout: PromoFlyerLayout.bento,
          bentoCols: o.bentoCols ?? (layout.cols < 3 ? 3 : layout.cols),
        );
      }
    });
    _patchIds([id], (o) => o.copyWith(colSpan: w, rowSpan: h));
  }

  int _bentoColsOf(int page) =>
      _pageOverrides[page]?.bentoCols ?? _layoutOfPage(page).cols;

  void _swapCards(String a, String b) {
    setState(() => _swapById(a, b));
    _pushHistory();
  }

  void _panImage(String id, Offset delta) {
    final o = _itemOverrides[id] ?? const PromoItemOverride();
    setState(() {
      _itemOverrides[id] = o.copyWith(
        imageOffsetX: (o.imageOffsetX + delta.dx).clamp(-0.6, 0.6),
        imageOffsetY: (o.imageOffsetY + delta.dy).clamp(-0.6, 0.6),
      );
    });
  }

  void _dragPrice(String id, Offset delta) {
    final o = _itemOverrides[id] ?? const PromoItemOverride();
    setState(() {
      _itemOverrides[id] = o.copyWith(
        priceOffsetX: (o.priceOffsetX + delta.dx).clamp(-400.0, 400.0),
        priceOffsetY: (o.priceOffsetY + delta.dy).clamp(-400.0, 400.0),
      );
    });
  }

  void _dragWeight(String id, Offset delta) {
    final o = _itemOverrides[id] ?? const PromoItemOverride();
    setState(() {
      _itemOverrides[id] = o.copyWith(
        weightOffsetX: (o.weightOffsetX + delta.dx).clamp(-400.0, 400.0),
        weightOffsetY: (o.weightOffsetY + delta.dy).clamp(-400.0, 400.0),
      );
    });
  }

  /// Card ids (merge primaries) on the scoped pages that sell by weight.
  List<String> _weightedIdsInScope() {
    final pages = _pages;
    final merged = _mergedByPrimary;
    final ids = <String>[];
    for (final i in _scopePages) {
      if (i >= pages.length) continue;
      for (final p in _slotsForPage(i, pages[i])) {
        final members = merged[p.id] ?? [p];
        if (members.any((m) => _isWeightedItem(m, _itemOverrides[m.id]))) {
          ids.add(p.id);
        }
      }
    }
    return ids;
  }

  /// Sets the printed weight unit; the 1 KG prices are kept as the base so
  /// switching units never compounds rounding. Null returns to 1 KG pricing.
  void _applyWeightUnit(
    Iterable<String> ids,
    PromoWeightUnit? unit, {
    PromoPriceRounding? rounding,
  }) {
    final list = ids.toList();
    if (list.isEmpty) return;
    setState(() {
      for (final id in list) {
        final product = _productById(id);
        if (product == null) continue;
        final prev = _itemOverrides[id] ?? const PromoItemOverride();
        _itemOverrides[id] = unit == null
            ? prev.copyWith(clearWeightPricing: true)
            : prev.copyWith(
                weightDisplayUnit: unit,
                weightPriceRounding: rounding,
                baseOfferPrice:
                    prev.baseOfferPrice ?? _magazineOfferPrice(product),
                baseOriginalPrice:
                    prev.baseOriginalPrice ?? _magazineListPrice(product),
              );
      }
    });
    _pushHistory();
    _rememberOverrides();
  }

  /// Page switch for weight badges. [resetCards] also drops per-card
  /// show/hide choices so every card on the scoped pages follows it.
  void _setWeightsVisible(bool visible, {bool resetCards = false}) {
    if (resetCards) {
      final pages = _pages;
      for (final i in _scopePages) {
        if (i >= pages.length) continue;
        for (final p in _slotsForPage(i, pages[i])) {
          final o = _itemOverrides[p.id];
          if (o == null) continue;
          _itemOverrides[p.id] =
              o.copyWith(clearShowWeightBadge: true, hideWeightPill: false);
        }
      }
      _rememberOverrides();
    }
    _patchPages((o) => o.copyWith(showWeights: visible));
  }

  /// Card inspector «تطبيق الشكل والمكان على الصفحة».
  void _applyCardWeightStyleToPage(String id) {
    final pages = _pages;
    if (pages.isEmpty) return;
    final page = _currentPage;
    final src = _itemOverrides[id] ?? const PromoItemOverride();
    final defaults = _weightDefaultsFor(_pageOverrides[page]);
    setState(() {
      _pageOverrides[page] =
          (_pageOverrides[page] ?? const PageCustomOverride()).copyWith(
        weightShape: src.weightBadgeShape ?? defaults.shape,
        weightCorner: src.weightBadgePosition ?? defaults.corner,
        weightScale: src.weightBadgeScale ?? defaults.scale,
        weightColor: src.weightBadgeColor ?? defaults.color,
      );
      for (final p in _slotsForPage(page, pages[page])) {
        final o = _itemOverrides[p.id] ?? const PromoItemOverride();
        _itemOverrides[p.id] = o.copyWith(
          clearWeightBadgeStyle: true,
          weightOffsetX: src.weightOffsetX,
          weightOffsetY: src.weightOffsetY,
        );
      }
    });
    _pushHistory();
    _rememberOverrides();
  }

  Widget _weightColorRow(Color selected, ValueChanged<Color> onPick) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final c in promoWeightBadgeColors)
          Tooltip(
            message: c.$1,
            child: InkWell(
              onTap: () => onPick(Color(c.$2)),
              child: Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: Color(c.$2),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected.toARGB32() == c.$2
                        ? const Color(0xFF2563EB)
                        : Colors.white,
                    width: selected.toARGB32() == c.$2 ? 3 : 1,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _weightUnitSegments({
    required String id,
    required PromoWeightUnit selected,
    required ValueChanged<PromoWeightUnit> onPick,
  }) {
    return SizedBox(
      width: double.infinity,
      child: SegmentedButton<PromoWeightUnit>(
        key: ValueKey(id),
        showSelectedIcon: false,
        style: const ButtonStyle(
          visualDensity: VisualDensity.compact,
          padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 2)),
        ),
        segments: [
          for (final u in PromoWeightUnit.values)
            ButtonSegment(
              value: u,
              label: FittedBox(
                key: ValueKey('$id-${u.name}'),
                child: Text(u.label, style: const TextStyle(fontSize: 12)),
              ),
            ),
        ],
        selected: {selected},
        onSelectionChanged: (s) => onPick(s.first),
      ),
    );
  }

  /// «الصفحة» tab: weight badge switches and the page weight-pricing bar.
  List<Widget> _pageWeightTools(int page) {
    final o = _pageOverrides[page];
    final d = _weightDefaultsFor(o);
    final weighted = _weightedIdsInScope();
    final converted = weighted
        .where((id) => _itemOverrides[id]?.weightDisplayUnit != null)
        .length;
    return [
      SwitchListTile(
        key: const Key('studio-show-weights'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: const Text('إظهار شارات الأوزان'),
        subtitle: Text(_scopeAllPages ? 'لكل الصفحات' : 'للصفحة الحالية'),
        value: d.visible,
        onChanged: (v) => _setWeightsVisible(v),
      ),
      Row(
        children: [
          Expanded(
            child: OutlinedButton(
              key: const Key('studio-weights-show-all'),
              onPressed: () => _setWeightsVisible(true, resetCards: true),
              child: const FittedBox(child: Text('إظهار كل الأوزان')),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: OutlinedButton(
              key: const Key('studio-weights-hide-all'),
              onPressed: () => _setWeightsVisible(false, resetCards: true),
              child: const FittedBox(child: Text('إخفاء كل الأوزان')),
            ),
          ),
        ],
      ),
      _sectionTitle('شكل الشارة'),
      Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final s in PromoWeightBadgeShape.values)
            ChoiceChip(
              label: Text(s.label, style: const TextStyle(fontSize: 11)),
              selected: d.shape == s,
              visualDensity: VisualDensity.compact,
              onSelected: (_) => _patchPages((p) => p.copyWith(weightShape: s)),
            ),
        ],
      ),
      _sectionTitle('مكان الشارة'),
      Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          ChoiceChip(
            label: const Text('تلقائي (عكس السعر)', style: TextStyle(fontSize: 11)),
            selected: d.corner == null,
            visualDensity: VisualDensity.compact,
            onSelected: (_) =>
                _patchPages((p) => p.copyWith(clearWeightCorner: true)),
          ),
          for (final c in PromoWeightBadgeCorner.values)
            ChoiceChip(
              label: Text(c.label, style: const TextStyle(fontSize: 11)),
              selected: d.corner == c,
              visualDensity: VisualDensity.compact,
              onSelected: (_) =>
                  _patchPages((p) => p.copyWith(weightCorner: c)),
            ),
        ],
      ),
      _slider(
        label: 'حجم الشارة',
        value: d.scale,
        min: 0.5,
        max: 2.0,
        onChanged: (v) => setState(() {
          for (final i in _scopePages) {
            _pageOverrides[i] = (_pageOverrides[i] ?? const PageCustomOverride())
                .copyWith(weightScale: v);
          }
        }),
      ),
      _weightColorRow(
        d.color,
        (c) => _patchPages((p) => p.copyWith(weightColor: c)),
      ),
      TextButton(
        onPressed: () => _patchPages((p) => p.copyWith(clearWeightStyle: true)),
        child: const Text('شكل الشارة الافتراضي'),
      ),
      const SizedBox(height: 6),
      Container(
        key: const Key('studio-weight-pricing-bar'),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: const Color(0xFFF0FDF4),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFFBBF7D0)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'تسعير أصناف الوزن في الصفحة',
              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
            ),
            const SizedBox(height: 2),
            Text(
              weighted.isEmpty
                  ? 'لا توجد أصناف وزن ${_scopeAllPages ? 'في المجلة' : 'في هذه الصفحة'}.'
                  : '${weighted.length} صنف وزن • محوّل منها $converted. '
                      'الأسعار الأصلية لكل 1 كجم تبقى محفوظة.',
              style: TextStyle(fontSize: 11, color: context.palette.muted),
            ),
            const SizedBox(height: 6),
            _weightUnitSegments(
              id: 'page-weight-unit',
              selected: _pageWeightUnit,
              onPick: (u) => setState(() => _pageWeightUnit = u),
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                for (final r in PromoPriceRounding.values)
                  ChoiceChip(
                    label: Text(r.label, style: const TextStyle(fontSize: 11)),
                    selected: _pageWeightRounding == r,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _pageWeightRounding = r),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            FilledButton.icon(
              key: const Key('studio-weight-convert-all'),
              onPressed: weighted.isEmpty
                  ? null
                  : () => _applyWeightUnit(
                        weighted,
                        _pageWeightUnit,
                        rounding: _pageWeightRounding,
                      ),
              icon: const Icon(Icons.calculate_outlined, size: 16),
              label: Text('تحويل الكل إلى ${_pageWeightUnit.label}'),
            ),
            TextButton(
              onPressed: converted == 0
                  ? null
                  : () => _applyWeightUnit(weighted, null),
              child: const Text('إرجاع الكل لسعر 1 كجم'),
            ),
          ],
        ),
      ),
    ];
  }

  /// Card inspector: weighted price calculator.
  List<Widget> _weightPricingCard(
    Product product,
    PromoItemOverride po,
    _OverridePatch patch, {
    List<String>? ids,
  }) {
    final id = product.id;
    final targets = ids ?? [id];
    final unit = po.weightDisplayUnit;
    final weighted = _isWeightedItem(product, po);
    if (!weighted && !_weightPricingOpen.contains(id)) {
      return [
        SwitchListTile(
          key: const Key('card-weight-pricing-switch'),
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('تسعير بالوزن'),
          subtitle: const Text('الصنف غير مسجل كوزن — فعّل لتسعيره بالوزن'),
          value: false,
          onChanged: (v) => setState(() {
            if (v) _weightPricingOpen.add(id);
          }),
        ),
      ];
    }
    final baseOffer = po.baseOfferPrice ?? _magazineOfferPrice(product);
    final baseList = po.baseOriginalPrice ?? _magazineListPrice(product);
    final shown = _cardPrices(product, po);
    return [
      const Text(
        'سعر العرض حسب الوزن',
        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
      ),
      const SizedBox(height: 4),
      _weightUnitSegments(
        id: 'card-weight-unit',
        selected: unit ?? PromoWeightUnit.kg1,
        onPick: (u) => _applyWeightUnit(targets, u),
      ),
      const SizedBox(height: 4),
      Text(
        'سعر 1 كجم: ${baseList == null ? '' : '${baseList.toStringAsFixed(2)} ← '}'
        '${baseOffer.toStringAsFixed(2)}',
        style: TextStyle(fontSize: 11, color: context.palette.muted),
      ),
      Text(
        key: const Key('card-weight-price-preview'),
        'المطبوع (${(unit ?? PromoWeightUnit.kg1).label}): '
        '${shown.list == null ? '' : '${shown.list!.toStringAsFixed(2)} ← '}'
        '${shown.offer.toStringAsFixed(2)}',
        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
      ),
      const SizedBox(height: 4),
      Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final r in PromoPriceRounding.values)
            ChoiceChip(
              label: Text(r.label, style: const TextStyle(fontSize: 11)),
              selected: po.weightPriceRounding == r,
              visualDensity: VisualDensity.compact,
              onSelected: unit == null
                  ? null
                  : (_) => patch((p) => p.copyWith(weightPriceRounding: r)),
            ),
        ],
      ),
      if (unit != null)
        TextButton(
          onPressed: () {
            _weightPricingOpen.remove(id);
            _applyWeightUnit(targets, null);
          },
          child: const Text('إلغاء تسعير الوزن (سعر 1 كجم الأصلي)'),
        ),
    ];
  }

  /// Card inspector: weight badge visibility, shape, corner, size, colour.
  List<Widget> _weightBadgeCard(
    String primary,
    PromoItemOverride po,
    _OverridePatch patch, {
    _OverridePatch? textPatch,
  }) {
    final d = _weightDefaultsFor(_pageOverrides[_currentPage]);
    final visible =
        po.hideWeightPill ? false : (po.showWeightBadge ?? d.visible);
    final shape = po.weightBadgeShape ?? d.shape;
    final pricePos = po.priceBadgePosition ?? _style.priceBadgePosition;
    final corner = po.weightBadgePosition ??
        d.corner ??
        PromoWeightBadgeCorner.oppositeOf(pricePos);
    return [
      SwitchListTile(
        key: const Key('card-show-weight'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: const Text('إظهار الوزن'),
        value: visible,
        onChanged: (v) => patch(
          (p) => p.copyWith(showWeightBadge: v, hideWeightPill: false),
        ),
      ),
      if (visible) ...[
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            for (final s in PromoWeightBadgeShape.values)
              ChoiceChip(
                label: Text(s.label, style: const TextStyle(fontSize: 11)),
                selected: shape == s,
                visualDensity: VisualDensity.compact,
                onSelected: (_) =>
                    patch((p) => p.copyWith(weightBadgeShape: s)),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            for (final c in PromoWeightBadgeCorner.values)
              ChoiceChip(
                label: Text(c.label, style: const TextStyle(fontSize: 11)),
                selected: corner == c,
                visualDensity: VisualDensity.compact,
                onSelected: (_) => patch(
                  (p) => p.copyWith(
                    weightBadgePosition: c,
                    weightOffsetX: 0,
                    weightOffsetY: 0,
                  ),
                ),
              ),
          ],
        ),
        _slider(
          label: 'حجم الشارة',
          value: po.weightBadgeScale ?? d.scale,
          min: 0.5,
          max: 2.0,
          onChanged: (v) =>
              patch((p) => p.copyWith(weightBadgeScale: v), live: true),
        ),
        _weightColorRow(
          po.weightBadgeColor ?? d.color,
          (c) => patch((p) => p.copyWith(weightBadgeColor: c)),
        ),
        Row(
          children: [
            Expanded(
              child: Text(
                'اسحب الشارة على الكارت لتحريكها بحرية.',
                style: TextStyle(fontSize: 11, color: context.palette.muted),
              ),
            ),
            TextButton(
              key: const Key('card-weight-reset'),
              onPressed: () => patch(
                (p) => p.copyWith(weightOffsetX: 0, weightOffsetY: 0),
              ),
              child: const Text('إعادة ضبط'),
            ),
          ],
        ),
        _StudioTextField(
          key: ValueKey('card-weight-$primary'),
          text: po.weightText ?? '',
          labelText: 'نص شارة الوزن (اختياري)',
          hintText: 'مثال: 500 جم',
          maxLines: 1,
          onChanged: (v) => (textPatch ?? patch)(
            (p) => v.trim().isEmpty
                ? p.copyWith(clearWeightText: true)
                : p.copyWith(weightText: v),
            live: true,
          ),
        ),
        const SizedBox(height: 6),
        OutlinedButton.icon(
          key: const Key('card-weight-apply-page'),
          onPressed: () => _applyCardWeightStyleToPage(primary),
          icon: const Icon(Icons.copy_all_rounded, size: 16),
          label: const Text('تطبيق الشكل والمكان على الصفحة'),
        ),
      ],
    ];
  }

  void _freeMove(String id, Rect rect) {
    final o = _itemOverrides[id] ?? const PromoItemOverride();
    setState(() {
      _itemOverrides[id] = o.copyWith(
        freeX: rect.left.clamp(-0.2, 1.0),
        freeY: rect.top.clamp(-0.2, 1.0),
        freeW: rect.width.clamp(0.05, 1.2),
        freeH: rect.height.clamp(0.05, 1.2),
      );
    });
  }

  void _onCardGestureEnd() {
    _pushHistory();
    _rememberOverrides();
  }

  Future<void> _pasteCardImageUrl([String? target]) async {
    final id = target ?? _selectedProductId;
    if (id == null) return;
    final ctrl = TextEditingController(
      text: _itemOverrides[id]?.imageUrl ?? '',
    );
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('رابط صورة الصنف'),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: ctrl,
            autofocus: true,
            textDirection: TextDirection.ltr,
            decoration: const InputDecoration(
              hintText: 'https://…/image.jpg',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onSubmitted: (v) => Navigator.pop(ctx, v),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('استخدام الرابط'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (url == null || !mounted) return;
    final clean = url.trim();
    if (clean.isEmpty) {
      _patchIds([id], (o) => o.copyWith(clearImageUrl: true));
      return;
    }
    if (!Product.isValidImageUrl(clean)) {
      _showStudioMessage('الرابط غير صالح — يجب أن يبدأ بـ http أو https');
      return;
    }
    _patchIds([id], (o) => o.copyWith(
          imageUrl: clean,
          clearImage: true,
          clearCutout: true,
          customImages: const [],
        ));
  }

  void _toggleVariantArt(String primaryId, String variantId) {
    final o = _itemOverrides[primaryId] ?? const PromoItemOverride();
    final hidden = [...o.hiddenVariantIds];
    if (!hidden.remove(variantId)) hidden.add(variantId);
    _patchIds([primaryId], (prev) => prev.copyWith(hiddenVariantIds: hidden));
  }

  /// Reorders a merged variant among the non-primary slots.
  void _moveMergeMember(String id, int delta) {
    final group = _mergeGroupFor(id);
    if (group == null) return;
    final i = group.indexOf(id);
    final j = i + delta;
    if (i < 1 || j < 1 || j >= group.length) return;
    setState(() {
      group
        ..removeAt(i)
        ..insert(j, id);
    });
    _pushHistory();
  }

  void _removeFromMerge(String id) {
    final group = _mergeGroupFor(id);
    if (group == null) return;
    setState(() {
      group.remove(id);
      _mergeGroups.removeWhere((g) => g.length < 2);
      _clampPageIndex();
    });
    _ensureKeys();
    _pushHistory();
  }

  void _addToMerge(String primaryId, String otherId) {
    final group = _mergeGroupFor(primaryId) ?? [primaryId];
    _mergeProducts([...group, otherId]);
  }

  Widget _buildInspector() {
    if (_inspectorCollapsed) {
      return SizedBox(
        width: 48,
        child: ColoredBox(
          color: Colors.white,
          child: Column(
            children: [
              const SizedBox(height: 8),
              IconButton(
                tooltip: 'إظهار أدوات التصميم',
                onPressed: () => setState(() => _inspectorCollapsed = false),
                icon: const Icon(Icons.keyboard_double_arrow_right_rounded),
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
    final canEditPage = page != null && !page.isCover;
    const tabs = <(IconData, String)>[
      (Icons.dashboard_customize_outlined, 'الصفحة'),
      (Icons.checklist_rounded, 'الأصناف'),
      (Icons.edit_rounded, 'التحرير'),
    ];
    final tab = _inspectorTab.clamp(0, tabs.length - 1);

    return SizedBox(
      key: const Key('studio-left-panel'),
      width: 312,
      child: Material(
        color: Colors.white,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 4, 8),
              child: Row(
                children: [
                  Expanded(
                    child: SegmentedButton<int>(
                      key: const Key('studio-tabs'),
                      segments: [
                        for (var t = 0; t < tabs.length; t++)
                          ButtonSegment(
                            value: t,
                            tooltip: tabs[t].$2,
                            label: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(tabs[t].$1, size: 14),
                                  const SizedBox(width: 3),
                                  Text(
                                    tabs[t].$2,
                                    key: Key('studio-tab-$t'),
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                      selected: {tab},
                      showSelectedIcon: false,
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                      ),
                      onSelectionChanged: (v) =>
                          setState(() => _inspectorTab = v.first),
                    ),
                  ),
                  IconButton(
                    tooltip: 'طي اللوحة',
                    visualDensity: VisualDensity.compact,
                    onPressed: () =>
                        setState(() => _inspectorCollapsed = true),
                    icon: const Icon(Icons.keyboard_double_arrow_left_rounded),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView(
                key: ValueKey('studio-tab-body-$tab'),
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
                children: switch (tab) {
                  1 => _itemsTab(safeIndex),
                  2 => _editTab(safeIndex),
                  _ => _pageTab(safeIndex, canEditPage),
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _accordion(
    String title,
    List<Widget> children, {
    bool initiallyExpanded = false,
    IconData? icon,
  }) {
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        // Off-screen sections leave the lazy tab list; this restores open state.
        initiallyExpanded: _accordionOpen[title] ?? initiallyExpanded,
        onExpansionChanged: (open) => _accordionOpen[title] = open,
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 8),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        leading: icon == null ? null : Icon(icon, size: 18),
        title: Text(
          title,
          style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
        ),
        children: children,
      ),
    );
  }

  /// Tab «الصفحة»: the only home of page / magazine styling.
  List<Widget> _pageTab(int safeIndex, bool canEditPage) {
    final palette = context.palette;
    final pages = _pages;
    final page = pages.isEmpty ? null : pages[safeIndex];
    final brandLayout = page == null
        ? PromoBrandPageLayout.standardSafeer
        : _brandConfig(safeIndex).layout;
    return [
      ..._pageLayoutTab(safeIndex, canEditPage),
      const Divider(height: 20),
      if (canEditPage) ..._pageFrameSections(safeIndex),
      _accordion(
        'شارات الأوزان وتسعير الوزن',
        icon: Icons.scale_outlined,
        [..._pageWeightTools(safeIndex)],
      ),
      _accordion(
        'الثيم والهوية',
        icon: Icons.palette_outlined,
        initiallyExpanded: true,
        [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => unawaited(_openThemeMenu()),
            child: Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: palette.border),
              ),
              child: Row(
                children: [
                  Container(
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [_effectivePrimary, _theme.secondary],
                      ),
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _theme.label,
                      style: const TextStyle(
                          fontWeight: FontWeight.w800, fontSize: 13),
                    ),
                  ),
                  const Icon(Icons.expand_more_rounded),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              OutlinedButton.icon(
                onPressed: () => unawaited(_openThemeCustomizer()),
                icon: const Icon(Icons.tune_rounded, size: 16),
                label: const Text('تخصيص الثيم'),
              ),
              if (!brandLayout.isBrandAd) ...[
                OutlinedButton.icon(
                  onPressed:
                      canEditPage ? () => unawaited(_pickPageHeader()) : null,
                  icon: const Icon(Icons.vertical_align_top_rounded, size: 16),
                  label: const Text('هيدر الصفحة'),
                ),
                OutlinedButton.icon(
                  onPressed:
                      canEditPage ? () => unawaited(_pickPageFooter()) : null,
                  icon: const Icon(Icons.vertical_align_bottom_rounded,
                      size: 16),
                  label: const Text('فوتر الصفحة'),
                ),
              ],
              OutlinedButton.icon(
                key: const Key('promo-page-customize'),
                onPressed: canEditPage
                    ? () => unawaited(_openPageCustomizeDialog(safeIndex))
                    : null,
                icon: const Icon(Icons.edit_note_rounded, size: 16),
                label: const Text('عنوان وخلفية الصفحة'),
              ),
            ],
          ),
          _sectionTitle('هيدر / فوتر / غلاف كل المجلة'),
          _BrandingUploadRow(
            label: 'هيدر علوي مخصص',
            bytes: _branding.headerBytes,
            onUpload: () => unawaited(
                _pickAndSaveSlot(PromoMagazineBrandingStore.headerKey)),
            onClear: () =>
                unawaited(_clearSlot(PromoMagazineBrandingStore.headerKey)),
          ),
          const SizedBox(height: 6),
          _BrandingUploadRow(
            label: 'فوتر سفلي مخصص',
            bytes: _branding.footerBytes,
            onUpload: () => unawaited(
                _pickAndSaveSlot(PromoMagazineBrandingStore.footerKey)),
            onClear: () =>
                unawaited(_clearSlot(PromoMagazineBrandingStore.footerKey)),
          ),
          const SizedBox(height: 6),
          _BrandingUploadRow(
            label: 'غلاف كامل للمجلة',
            bytes: _branding.coverBytes,
            onUpload: () => unawaited(
                _pickAndSaveSlot(PromoMagazineBrandingStore.coverKey)),
            onClear: () =>
                unawaited(_clearSlot(PromoMagazineBrandingStore.coverKey)),
          ),
        ],
      ),
      if (page != null && brandLayout.isBrandAd)
        _accordion(
          'تقسيم صفحة الشركات (مناطق إعلانية)',
          icon: Icons.view_quilt_outlined,
          initiallyExpanded: brandLayout.isBrandAd,
          [
            ..._brandLayoutPicker(safeIndex),
            if (brandLayout.isBrandAd) ..._brandZoneControls(safeIndex),
          ],
        ),
      _accordion(
        'الغلاف والصفحة الأولى',
        icon: Icons.menu_book_outlined,
        [
          for (final mode in PromoMagazinePage1Layout.values)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: ChoiceChip(
                label: Text(
                  switch (mode) {
                    PromoMagazinePage1Layout.standard =>
                      'بدون غلاف (أصناف من أول صفحة)',
                    PromoMagazinePage1Layout.halfCover =>
                      'نصف صفحة غلاف + 6 أصناف',
                    PromoMagazinePage1Layout.fullCover => 'صفحة غلاف كاملة',
                  },
                  style: const TextStyle(fontSize: 12),
                ),
                selected: _page1Layout == mode,
                onSelected: (_) => setState(() {
                  _page1Layout = mode;
                  _pageIndex = 0;
                  _ensureKeys();
                }),
              ),
            ),
          SwitchListTile(
            key: const Key('show-page-number'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('إظهار رقم الصفحة على التصميم'),
            subtitle: const Text('«صفحة X من Y» — مخفي افتراضياً'),
            value: _showPageNumber,
            onChanged: (v) {
              setState(() => _showPageNumber = v);
              _markDirty();
            },
          ),
          if (_page1Layout != PromoMagazinePage1Layout.standard) ...[
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('تاريخ سريان العرض على الغلاف'),
              value: _showDatesOnCover,
              onChanged: (v) => setState(() => _showDatesOnCover = v),
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('تصميم غلاف جاهز بدون صورة'),
              value: _preferDesignedCover ||
                  (_page1Layout == PromoMagazinePage1Layout.fullCover &&
                      _branding.coverBytes == null),
              onChanged: (_) => setState(() {
                _preferDesignedCover = !_preferDesignedCover;
                _page1Layout = PromoMagazinePage1Layout.fullCover;
                _pageIndex = 0;
                _ensureKeys();
              }),
            ),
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
        ],
      ),
      _accordion(
        'مدة سريان العرض',
        icon: Icons.event_rounded,
        [
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('حتى نفاذ الكمية'),
            value: _untilStock,
            onChanged: (v) => setState(() {
              _untilStock = v;
              if (v) {
                _start = null;
                _end = null;
              }
            }),
          ),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () => _pickDate(start: true),
                  child: Text(
                    _start == null
                        ? 'من تاريخ…'
                        : 'من ${DateFormat('dd/MM/yyyy').format(_start!)}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: OutlinedButton(
                  onPressed: () => _pickDate(start: false),
                  child: Text(
                    _end == null
                        ? 'إلى تاريخ…'
                        : 'إلى ${DateFormat('dd/MM/yyyy').format(_end!)}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
      _accordion(
        'متقدم',
        icon: Icons.settings_outlined,
        [
          _sectionTitle('نسب وأحجام الكروت'),
          Container(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: palette.border),
            ),
            child: _proportionsControls(),
          ),
          if (!_programMode)
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('فصل كل قسم في صفحات مستقلة'),
              subtitle: const Text('يدوي فقط — يعيد ترتيب الأصناف حسب القسم'),
              value: _separateCategoriesByPage && !_flatOrder,
              onChanged: (selected) => setState(() {
                _separateCategoriesByPage = selected;
                if (selected) _flatOrder = false;
                _pageIndex = 0;
                _ensureKeys();
              }),
            ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed:
                _busy ? null : () => unawaited(_confirmDeleteMagazine()),
            icon: const Icon(Icons.delete_forever_rounded, size: 18),
            label: const Text('حذف المجلة وبدء من جديد'),
            style: OutlinedButton.styleFrom(
              foregroundColor: const Color(0xFFDC2626),
              side: const BorderSide(color: Color(0xFFDC2626)),
            ),
          ),
        ],
      ),
    ];
  }

  /// Tab «التحرير»: card editor, layer editor, or overlays / supplier art.
  List<Widget> _editTab(int page) {
    final quick = Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        FilledButton.tonalIcon(
          key: const Key('layer-add-text'),
          onPressed: _addTextLayer,
          icon: const Icon(Icons.text_fields_rounded, size: 16),
          label: const Text('نص'),
        ),
        FilledButton.tonalIcon(
          key: const Key('layer-add-price'),
          onPressed: _addFreePriceLayer,
          icon: const Icon(Icons.sell_outlined, size: 16),
          label: const Text('سعر حر'),
        ),
        FilledButton.tonalIcon(
          key: const Key('layer-add-image'),
          onPressed: () => unawaited(_addImageLayer()),
          icon: const Icon(Icons.add_photo_alternate_outlined, size: 16),
          label: const Text('صورة / شارة'),
        ),
        FilledButton.tonalIcon(
          key: const Key('layer-add-manual'),
          onPressed: () => unawaited(_promptManualCard()),
          icon: const Icon(Icons.add_box_outlined, size: 16),
          label: const Text('+ إضافة صنف يدوي'),
        ),
      ],
    );
    final layer = _selectedLayer;
    final id = _selectedProductId;
    final product = id == null ? null : _productById(id);
    if (layer != null) {
      return [quick, const Divider(height: 20), ..._layerEditor(layer)];
    }
    if (product != null) {
      return [
        quick,
        const Divider(height: 20),
        ..._cardPositionTools(),
        ..._cardTab(),
      ];
    }
    return [
      quick,
      const SizedBox(height: 8),
      Text(
        'اضغط على كارت صنف أو عنصر في الصفحة لتعديله هنا.',
        style: TextStyle(
          color: context.palette.muted,
          fontWeight: FontWeight.w700,
          fontSize: 12,
        ),
      ),
      ..._layersTab(page),
    ];
  }

  /// «دمج المتشابه (الصفحة دي فقط)»: always scoped to the current page.
  Future<void> _promptAutoMergeOnPage() async {
    final prev = _scopeAllPages;
    _scopeAllPages = false;
    try {
      await _promptAutoMerge();
    } finally {
      if (mounted) setState(() => _scopeAllPages = prev);
    }
  }

  /// Drag-reorder inside «الأصناف»: moves [movedId] before / after [targetId].
  void _reorderItem(String movedId, String targetId, {required bool after}) {
    if (movedId == targetId) return;
    final from = _orderedProducts.indexWhere((p) => p.id == movedId);
    if (from < 0) return;
    setState(() {
      final item = _orderedProducts.removeAt(from);
      var to = _orderedProducts.indexWhere((p) => p.id == targetId);
      if (to < 0) {
        _orderedProducts.insert(from, item);
        return;
      }
      if (after) to++;
      _orderedProducts.insert(to, item);
      _flatOrder = true;
    });
    _ensureKeys();
    _pushHistory();
  }

  // ─────────────────────── Canvas chrome ───────────────────────

  /// Page [i] with its free layers on top (inside the export boundary).
  Widget _withLayers(int i, int safeIndex, Widget page) {
    final interactive = !_busy && !_viewerOpen && i == safeIndex;
    return Stack(
      children: [
        page,
        Positioned.fill(
          child: _FreeLayersOverlay(
            layers: _layersOf(i),
            selectedId: _selectedLayerId,
            interactive: interactive,
            stampArmed: _stampProductId != null,
            selectedIds: _layerSelection,
            drag: _layerDrag,
            onSelect: (id, {additive = false}) {
              _studioFocusNode.requestFocus();
              setState(() {
                _selectLayer(id, additive: additive);
                _selectedProductId = null;
                _selectedIds.clear();
                _contentBgSelected = false;
                _inspectorTab = 2;
              });
            },
            onMoveCommit: (ids, d) => _moveLayers(i, ids, d),
            onGestureEnd: () {
              _pushHistory();
              _scheduleLayerSave();
            },
            onResize: (id, f) => _updateLayerOn(
              i,
              id,
              (l) => switch (l.kind) {
                PromoLayerKind.price =>
                  l.copyWith(scale: (l.scale * f).clamp(0.3, 4.0)),
                PromoLayerKind.text => l.copyWith(
                    width: (l.width * f).clamp(0.05, 1.2),
                    fontSize: (l.fontSize * f).clamp(6.0, 160.0),
                  ),
                PromoLayerKind.image =>
                  l.copyWith(width: (l.width * f).clamp(0.03, 1.5)),
              },
              commit: false,
            ),
            onStampAt: _stampAt,
            onDropProduct: _dropStamp,
          ),
        ),
      ],
    );
  }

  Widget _collapsedRail() {
    return SizedBox(
      width: 46,
      child: Column(
        children: [
          const SizedBox(height: 6),
          IconButton(
            tooltip: 'رجوع',
            onPressed: _busy ? null : () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.arrow_forward_rounded),
          ),
          IconButton(
            tooltip: 'إظهار اللوحة',
            onPressed: () => setState(() => _rightCollapsed = false),
            icon: const Icon(Icons.chevron_left_rounded),
          ),
          IconButton(
            tooltip: 'تراجع (Ctrl+Z)',
            onPressed: _canUndo ? _undo : null,
            icon: const Icon(Icons.undo_rounded),
          ),
          IconButton(
            tooltip: 'تقدم (Ctrl+Y)',
            onPressed: _canRedo ? _redo : null,
            icon: const Icon(Icons.redo_rounded),
          ),
        ],
      ),
    );
  }

  void _jumpToPage(int i) {
    if (_viewerOpen) {
      return;
    }
    if (_savedPageKeys.contains(_pageSignature(i))) {
      _returnPageToEditor(i);
      return;
    }
    setState(() {
      _pageIndex = i;
      _selectedLayerId = null;
      _selectedLayerIds.clear();
      _contentBgSelected = false;
    });
  }

  void _openViewer(List<int> savedIndices) {
    setState(() {
      _viewerSavedOnly = savedIndices.isNotEmpty;
      _viewerCursor = 0;
      _viewerOpen = true;
      _stampProductId = null;
      _selectedLayerId = null;
    });
  }

  /// Right sidebar: structure & navigation only (no styling controls).
  Widget _buildRightRail({
    required List<_FlyerPageModel> pages,
    required int safeIndex,
    required List<int> editingIndices,
    required List<int> savedIndices,
    required List<int> viewIndices,
    required int viewerCursor,
  }) {
    return SizedBox(
      key: const Key('studio-right-rail'),
      width: 284,
      child: Material(
        color: Colors.white,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _railHeader(pages.length, savedIndices),
            const Divider(height: 1),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(10, 10, 10, 12),
                children: _viewerOpen
                    ? _viewerControls(safeIndex, viewIndices, viewerCursor)
                    : [
                        if (widget.programBar != null) ...[
                          _sectionTitle('برامج العروض'),
                          widget.programBar!,
                        ],
                        ..._pageList(
                          pages,
                          safeIndex,
                          editingIndices,
                          savedIndices,
                        ),
                        const SizedBox(height: 8),
                        Tooltip(
                          message: 'إنشاء ملصقات الرفوف لأصناف هذه المجلة',
                          child: OutlinedButton.icon(
                            key: const Key('studio-shelf-labels'),
                            onPressed: _busy
                                ? null
                                : () => openShelfLabels(
                                      context,
                                      magazineState: _projectStateSnapshot(),
                                    ),
                            icon: const Icon(Icons.sell_outlined, size: 16),
                            label: const Text('ملصقات الرفوف'),
                          ),
                        ),
                      ],
              ),
            ),
            const Divider(height: 1),
            _zoomBar(),
          ],
        ),
      ),
    );
  }

  Widget _railHeader(int pageCount, List<int> savedIndices) {
    Widget icon(IconData data, String tip, VoidCallback? onTap, {Key? key}) =>
        IconButton(
          key: key,
          tooltip: tip,
          onPressed: onTap,
          icon: Icon(data, size: 20),
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
        );
    const compact = ButtonStyle(
      padding: WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      ),
      visualDensity: VisualDensity.compact,
      textStyle: WidgetStatePropertyAll(
        TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 10, 6, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              icon(
                Icons.arrow_forward_rounded,
                'رجوع',
                _busy ? null : () => Navigator.of(context).maybePop(),
                key: const Key('studio-back'),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  _viewerOpen ? 'عرض وتصدير' : 'استوديو المجلة',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontWeight: FontWeight.w900, fontSize: 15),
                ),
              ),
              icon(Icons.undo_rounded, 'تراجع (Ctrl+Z)',
                  _canUndo ? _undo : null),
              icon(Icons.redo_rounded, 'تقدم (Ctrl+Y)',
                  _canRedo ? _redo : null),
              icon(
                Icons.sell_outlined,
                'إنشاء ملصقات الرفوف لأصناف هذه المجلة',
                _busy
                    ? null
                    : () => openShelfLabels(
                          context,
                          magazineState: _projectStateSnapshot(),
                        ),
              ),
              icon(
                Icons.keyboard_double_arrow_right_rounded,
                'طي اللوحة',
                () => setState(() => _rightCollapsed = true),
              ),
            ],
          ),
          if (widget.project != null) ...[
            const SizedBox(height: 6),
            _projectBar(),
          ],
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                flex: 2,
                child: Tooltip(
                  message: 'تعليم الصفحة كمكتملة والانتقال للتالية '
                      '(لا يحفظ المشروع — استخدم «حفظ المشروع»)',
                  child: FilledButton.icon(
                    key: const Key('studio-save-page'),
                    style: compact,
                    onPressed: _busy || _viewerOpen ? null : _saveCurrentPage,
                    icon: const Icon(Icons.check_circle_outline, size: 16),
                    label: const FittedBox(
                      child: Text('اعتماد الصفحة', softWrap: false),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                flex: 3,
                child: _viewerOpen
                    ? OutlinedButton.icon(
                        style: compact,
                        onPressed: () => setState(() => _viewerOpen = false),
                        icon: const Icon(Icons.edit_rounded, size: 16),
                        label: const FittedBox(
                          child: Text('رجوع للتحرير', softWrap: false),
                        ),
                      )
                    : FilledButton.tonalIcon(
                        key: const Key('studio-open-viewer'),
                        style: compact,
                        onPressed: pageCount == 0
                            ? null
                            : () => _openViewer(savedIndices),
                        icon: const Icon(Icons.auto_stories_rounded, size: 16),
                        label: const FittedBox(
                          child: Text('عرض وتصدير', softWrap: false),
                        ),
                      ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _pageRowLabel(List<_FlyerPageModel> pages, int i) {
    final p = pages[i];
    if (p.isCover) return 'الغلاف';
    final name = _programPageNameFor(pages, i);
    if (p.isPromoBlank) {
      if (_brandConfig(i).layout == PromoBrandPageLayout.fullBrand) {
        return 'بوستر جاهز (أسعار فقط)';
      }
      return name ?? p.categoryLabel ?? 'صفحة فارغة';
    }
    final base = name ??
        (p.programPage != null ? 'صفحة ${p.programPage}' : 'أصناف');
    final cont = p.subPage > 0 ? ' • تكملة ${p.subPage}' : '';
    return '$base$cont (${p.products.length} صنف)';
  }

  List<Widget> _pageList(
    List<_FlyerPageModel> pages,
    int safeIndex,
    List<int> editingIndices,
    List<int> savedIndices,
  ) {
    final editPos = editingIndices.indexOf(safeIndex);
    final note = _designerNoteFor(pages, safeIndex);
    final name = _programPageNameFor(pages, safeIndex);
    final origin = _programOriginFor(pages, safeIndex);
    return [
      _sectionTitle('صفحات المجلة (${pages.length})'),
      Row(
        children: [
          IconButton(
            tooltip: 'الصفحة السابقة',
            visualDensity: VisualDensity.compact,
            onPressed: editPos <= 0 ? null : () => _stepEditing(-1),
            icon: const Icon(Icons.chevron_right),
          ),
          Expanded(
            child: Center(
              child: Text(
                pages.isEmpty ? '—' : 'ص ${safeIndex + 1} / ${pages.length}',
                style: const TextStyle(fontWeight: FontWeight.w900),
              ),
            ),
          ),
          IconButton(
            tooltip: 'الصفحة التالية',
            visualDensity: VisualDensity.compact,
            onPressed: editPos < 0 || editPos >= editingIndices.length - 1
                ? null
                : () => _stepEditing(1),
            icon: const Icon(Icons.chevron_left),
          ),
        ],
      ),
      Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              key: const Key('studio-add-artwork-page'),
              onPressed: _busy ? null : () => unawaited(_addArtworkPages()),
              icon: const Icon(Icons.picture_as_pdf_outlined, size: 16),
              label: const Text('+ بوستر جاهز (أسعار فقط)',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5)),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: _busy ? null : _insertBlankPromoPage,
              icon: const Icon(Icons.note_add_outlined, size: 16),
              label: const Text('صفحة فارغة',
                  style: TextStyle(fontSize: 12)),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 6),
              ),
            ),
          ),
        ],
      ),
      const SizedBox(height: 8),
      for (var i = 0; i < pages.length; i++) ...[
        _pageRow(pages, i, safeIndex, saved: savedIndices.contains(i)),
        if (i == safeIndex &&
            pages[i].programPage != null &&
            (note != null || origin != null))
          _DesignerNoteBanner(
            page: pages[i].programPage!,
            name: name,
            note: note,
            origin: origin,
          ),
      ],
    ];
  }

  Widget _pageRow(
    List<_FlyerPageModel> pages,
    int i,
    int safeIndex, {
    required bool saved,
  }) {
    final active = i == safeIndex;
    final allMoved = _autoHidden(i, pages);
    final hidden = _hiddenPages.contains(i) || allMoved;
    final origin = _programOriginFor(pages, i);
    Widget act(IconData data, String tip, VoidCallback? onTap,
            {Color? color}) =>
        IconButton(
          tooltip: tip,
          onPressed: onTap,
          icon: Icon(data, size: 16, color: onTap == null ? null : color),
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
        );
    return Container(
      key: Key('studio-page-row-$i'),
      margin: const EdgeInsets.only(bottom: 4),
      decoration: BoxDecoration(
        color: active ? const Color(0xFFEFF6FF) : null,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: active ? const Color(0xFF2563EB) : const Color(0xFFE5E7EB),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => _jumpToPage(i),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(8, 4, 2, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    'ص ${i + 1}',
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 12,
                      color: active ? const Color(0xFF1D4ED8) : null,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _pageRowLabel(pages, i),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: hidden ? const Color(0xFF9CA3AF) : null,
                        decoration: hidden ? TextDecoration.lineThrough : null,
                      ),
                    ),
                  ),
                  if (saved)
                    const Tooltip(
                      message: 'محفوظة',
                      child: Icon(Icons.check_circle_rounded,
                          size: 14, color: Color(0xFF16A34A)),
                    ),
                  act(
                    hidden
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                    hidden ? 'إظهار في التصدير' : 'إخفاء من التصدير',
                    () => _toggleHiddenPage(i),
                    color: hidden ? const Color(0xFFB45309) : null,
                  ),
                ],
              ),
              if (origin != null)
                Text(
                  origin,
                  style: TextStyle(fontSize: 10, color: context.palette.muted),
                ),
              if (allMoved)
                Container(
                  key: Key('page-all-moved-$i'),
                  margin: const EdgeInsets.only(top: 2),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFFDCFCE7),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: const Text(
                    'تم نقل كل الأصناف لتصميم شركة',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF15803D),
                    ),
                  ),
                ),
              if (active && !pages[i].isCover)
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    act(
                      Icons.arrow_upward_rounded,
                      'تقديم الصفحة',
                      _canShiftPage(i, -1) ? () => _shiftPage(-1) : null,
                    ),
                    act(
                      Icons.arrow_downward_rounded,
                      'تأخير الصفحة',
                      _canShiftPage(i, 1) ? () => _shiftPage(1) : null,
                    ),
                    act(
                      Icons.copy_all_rounded,
                      'تكرار الصفحة',
                      _busy ? null : _duplicateCurrentPage,
                    ),
                    act(
                      Icons.delete_outline_rounded,
                      'حذف الصفحة',
                      _busy
                          ? null
                          : () => unawaited(_confirmDeleteCurrentPage()),
                      color: const Color(0xFFDC2626),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _viewerControls(
    int safeIndex,
    List<int> viewIndices,
    int viewerCursor,
  ) {
    return [
      SegmentedButton<bool>(
        segments: const [
          ButtonSegment(value: true, label: Text('المحفوظ فقط')),
          ButtonSegment(value: false, label: Text('كل الصفحات')),
        ],
        selected: {_viewerSavedOnly},
        showSelectedIcon: false,
        onSelectionChanged: (v) => setState(() {
          _viewerSavedOnly = v.first;
          _viewerCursor = 0;
        }),
      ),
      const SizedBox(height: 6),
      Row(
        children: [
          IconButton(
            onPressed: viewerCursor <= 0
                ? null
                : () => setState(() => _viewerCursor = viewerCursor - 1),
            icon: const Icon(Icons.chevron_right),
          ),
          Expanded(
            child: Center(
              child: Text(
                '${viewIndices.isEmpty ? 0 : viewerCursor + 1} / ${viewIndices.length}',
                style: const TextStyle(fontWeight: FontWeight.w900),
              ),
            ),
          ),
          IconButton(
            onPressed: viewerCursor >= viewIndices.length - 1
                ? null
                : () => setState(() => _viewerCursor = viewerCursor + 1),
            icon: const Icon(Icons.chevron_left),
          ),
        ],
      ),
      Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (var k = 0; k < viewIndices.length; k++)
            ChoiceChip(
              label: Text('${viewIndices[k] + 1}'),
              selected: k == viewerCursor,
              visualDensity: VisualDensity.compact,
              onSelected: (_) => setState(() => _viewerCursor = k),
            ),
        ],
      ),
      _sectionTitle('تصدير (بدون الصفحات المخفية)'),
      FilledButton.icon(
        onPressed: _busy || viewIndices.isEmpty
            ? null
            : () async {
                await _downloadPdf(indices: viewIndices);
                await _persistDefaultPeriod();
              },
        icon: const Icon(Icons.picture_as_pdf_rounded, size: 18),
        label: const Text('تحميل PDF'),
      ),
      const SizedBox(height: 6),
      FilledButton.tonalIcon(
        onPressed: _busy || viewIndices.isEmpty
            ? null
            : () async {
                await _downloadAllPng();
                await _persistDefaultPeriod();
              },
        icon: const Icon(Icons.download_rounded, size: 18),
        label: const Text('تحميل الصور PNG'),
      ),
      const SizedBox(height: 6),
      OutlinedButton.icon(
        onPressed: _busy || viewIndices.isEmpty
            ? null
            : () async {
                await _printMagazine(indices: viewIndices);
                await _persistDefaultPeriod();
              },
        icon: const Icon(Icons.print_rounded, size: 18),
        label: const Text('طباعة المجلة'),
      ),
      const SizedBox(height: 6),
      OutlinedButton.icon(
        onPressed: _busy || viewIndices.isEmpty ? null : _copyCurrent,
        icon: const Icon(Icons.copy_rounded, size: 18),
        label: const Text('نسخ صورة الصفحة'),
      ),
      const SizedBox(height: 12),
      OutlinedButton.icon(
        onPressed:
            viewIndices.isEmpty ? null : () => _returnPageToEditor(safeIndex),
        icon: const Icon(Icons.edit_note_rounded, size: 18),
        label: const Text('إرجاع الصفحة للتعديل'),
      ),
    ];
  }

  Widget _zoomBar() {
    Widget pill(String label, bool selected, VoidCallback onTap) => InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
            decoration: BoxDecoration(
              color: selected ? const Color(0xFFDBEAFE) : null,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color:
                    selected ? const Color(0xFF2563EB) : const Color(0xFFD1D5DB),
              ),
            ),
            child: Text(
              label,
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
            ),
          ),
        );
    bool at(double v) =>
        _canvasZoom == _CanvasZoom.manual && (_zoomValue - v).abs() < 0.01;
    return Tooltip(
      message: 'Ctrl + عجلة الماوس للتكبير • Space أو زر الماوس الأوسط للتحريك',
      child: Padding(
        key: const Key('studio-zoom-bar'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    pill('ملاءمة', _canvasZoom == _CanvasZoom.fit,
                        () => _setZoom(null)),
                    const SizedBox(width: 4),
                    pill('100%', at(1), () => _setZoom(1)),
                    const SizedBox(width: 4),
                    pill('125%', at(1.25), () => _setZoom(1.25)),
                  ],
                ),
              ),
            ),
            IconButton(
              tooltip: 'تصغير',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              onPressed: () =>
                  _setZoom((_effectiveZoom - 0.1).clamp(0.4, 3.0).toDouble()),
              icon: const Icon(Icons.remove_rounded, size: 18),
            ),
            Text(
              '${(_effectiveZoom * 100).round()}%',
              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
            ),
            IconButton(
              tooltip: 'تكبير',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              onPressed: () =>
                  _setZoom((_effectiveZoom + 0.1).clamp(0.4, 3.0).toDouble()),
              icon: const Icon(Icons.add_rounded, size: 18),
            ),
          ],
        ),
      ),
    );
  }

  // ─────────────────────── Inspector tabs ───────────────────────

  Widget _sectionTitle(String text) => Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 6),
        child: Text(
          text,
          style: TextStyle(
            fontWeight: FontWeight.w900,
            color: context.palette.muted,
            fontSize: 12,
          ),
        ),
      );

  Widget _scopeToggle() => SegmentedButton<bool>(
        key: const Key('studio-scope'),
        segments: const [
          ButtonSegment(value: false, label: Text('هذه الصفحة فقط')),
          ButtonSegment(value: true, label: Text('كل الصفحات')),
        ],
        selected: {_scopeAllPages},
        showSelectedIcon: false,
        style: const ButtonStyle(visualDensity: VisualDensity.compact),
        onSelectionChanged: (v) => setState(() => _scopeAllPages = v.first),
      );

  Widget _slider({
    required String label,
    required double value,
    required double min,
    required double max,
    required ValueChanged<double> onChanged,
    String Function(double v)? format,
  }) {
    final v = value.isFinite ? value.clamp(min, max).toDouble() : min;
    return Row(
      children: [
        SizedBox(
          width: 92,
          child: Text(label, style: const TextStyle(fontSize: 12)),
        ),
        Expanded(
          child: Slider(
            value: v,
            min: min,
            max: max,
            onChanged: onChanged,
            onChangeEnd: (_) => _onCardGestureEnd(),
          ),
        ),
        SizedBox(
          width: 40,
          child: Text(
            format?.call(v) ?? v.toStringAsFixed(2),
            style: const TextStyle(fontSize: 11),
          ),
        ),
      ],
    );
  }

  List<Widget> _pageLayoutTab(int page, bool canEditPage) {
    final layout = _layoutOfPage(page);
    final o = _pageOverrides[page];
    final freeform = o?.freeform ?? false;
    final gap = o?.gridGap ?? _style.gridGap;
    final badge = o?.priceBadgeStyle ?? _style.priceBadgeStyle;
    final cols = _bentoColsOf(page);
    Widget gridBtn(String label, bool selected, VoidCallback onTap) =>
        ChoiceChip(
          label: Text(
            label,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
          ),
          selected: selected,
          visualDensity: VisualDensity.compact,
          onSelected: canEditPage ? (_) => onTap() : null,
        );
    bool fixed(PromoFlyerLayout l) => layout == l && !freeform;
    return [
      _scopeToggle(),
      const SizedBox(height: 4),
      Text(
        _scopeAllPages
            ? 'التغييرات تطبق على كل صفحات المجلة.'
            : 'التغييرات تطبق على الصفحة الحالية فقط.',
        style: TextStyle(fontSize: 11, color: context.palette.muted),
      ),
      _sectionTitle('الشبكة والتخطيط'),
      Wrap(
        key: const Key('studio-grid-buttons'),
        spacing: 6,
        runSpacing: 6,
        children: [
          gridBtn('6', fixed(PromoFlyerLayout.large6),
              () => _applyLayoutScoped(PromoFlyerLayout.large6)),
          gridBtn('9', fixed(PromoFlyerLayout.standard9),
              () => _applyLayoutScoped(PromoFlyerLayout.standard9)),
          gridBtn('12', fixed(PromoFlyerLayout.dense12),
              () => _applyLayoutScoped(PromoFlyerLayout.dense12)),
          gridBtn('16', layout.isBento && !freeform && cols == 4,
              () => _applyBentoPreset('g4x4')),
          gridBtn('بطل كبير', fixed(PromoFlyerLayout.heroPlus6),
              () => _applyLayoutScoped(PromoFlyerLayout.heroPlus6)),
          gridBtn('بطلين', fixed(PromoFlyerLayout.dualPlus6),
              () => _applyLayoutScoped(PromoFlyerLayout.dualPlus6)),
          gridBtn('بنتو مرن', layout.isBento && !freeform && cols != 4,
              () => _applyLayoutScoped(PromoFlyerLayout.bento)),
          gridBtn('تحريك حر', freeform, () => _setFreeform(!freeform)),
        ],
      ),
      if (layout.isBento && !freeform) ...[
        const SizedBox(height: 6),
        Row(
          children: [
            const Text('أعمدة البنتو', style: TextStyle(fontSize: 12)),
            const Spacer(),
            for (final c in const [2, 3, 4, 5])
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 4),
                child: ChoiceChip(
                  label: Text('$c'),
                  selected: cols == c,
                  visualDensity: VisualDensity.compact,
                  onSelected: canEditPage
                      ? (_) => _patchPages((p) => p.copyWith(bentoCols: c))
                      : null,
                ),
              ),
          ],
        ),
        _accordion('قوالب بنتو جاهزة', [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final preset in const [
                ('centerHero', 'بطل في المنتصف'),
                ('topHero', 'بطل علوي + شبكة'),
                ('mixed', 'صفوف مختلطة'),
                ('g2x3', 'شبكة 2×3'),
                ('g3x3', 'شبكة 3×3'),
                ('g3x4', 'شبكة 3×4'),
              ])
                ActionChip(
                  label: Text(preset.$2, style: const TextStyle(fontSize: 11)),
                  visualDensity: VisualDensity.compact,
                  onPressed:
                      canEditPage ? () => _applyBentoPreset(preset.$1) : null,
                ),
            ],
          ),
        ]),
      ],
      if (freeform)
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('محاذاة لشبكة 8px'),
          subtitle: const Text('اسحب الكروت لأي مكان وكبّرها من الركن'),
          value: _snapFree,
          onChanged: (v) => setState(() => _snapFree = v),
        ),
      _sectionTitle('المسافات'),
      Wrap(
        spacing: 6,
        children: [
          for (final g in PromoGridGap.values)
            ChoiceChip(
              label: Text(g.label),
              selected: gap == g,
              visualDensity: VisualDensity.compact,
              onSelected: canEditPage ? (_) => _applyGapScoped(g) : null,
            ),
        ],
      ),
      _sectionTitle('شكل شارة السعر'),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final s in PromoPriceBadgeStyle.values)
            ChoiceChip(
              label: Text(s.label, style: const TextStyle(fontSize: 11)),
              selected: badge == s,
              visualDensity: VisualDensity.compact,
              onSelected:
                  canEditPage ? (_) => _applyBadgeStyleScoped(s) : null,
            ),
        ],
      ),
      SwitchListTile(
        key: const Key('studio-category-header'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: const Text('إظهار عنوان القسم'),
        subtitle: const Text('اسم القسم أعلى كل صفحة (للمجلة كلها)'),
        value: _showCategoryHeader,
        onChanged: (v) => setState(() => _showCategoryHeader = v),
      ),
    ];
  }

  List<Widget> _itemsTab(int page) {
    final pages = _pages;
    if (pages.isEmpty || page >= pages.length) {
      return [const Text('لا توجد صفحات')];
    }
    final slots = _slotsForPage(page, pages[page]);
    final merged = _mergedByPrimary;
    final q = _itemsQuery.trim();
    final rows = <Product>[
      for (final p in slots)
        for (final item in merged[p.id] ?? [p])
          if (q.isEmpty ||
              arabicSearchContains(item.name, q) ||
              (item.barcode ?? '').contains(q))
            item,
    ];
    final sel = _selection;
    final hiddenItems = [
      for (final p in _orderedProducts)
        if (_excludedIds.contains(p.id) &&
            (!_programMode ||
                _progPageOf[p.id] == pages[page].programPage))
          p,
      for (final p in _manualProducts)
        if (_excludedIds.contains(p.id) &&
            _manualPageIndex(p.id, pages) == page)
          p,
    ];
    final canReorder = q.isEmpty && rows.length > 1;
    return [
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          FilledButton.tonalIcon(
            key: const Key('studio-add-manual-items'),
            onPressed: () => unawaited(_promptManualCard()),
            icon: const Icon(Icons.add_box_outlined, size: 16),
            label: const Text('+ إضافة صنف يدوي'),
          ),
          FilledButton.tonalIcon(
            key: const Key('studio-merge-selected'),
            onPressed: sel.length >= 2
                ? () => _mergeProducts(sel.toList())
                : null,
            icon: const Icon(Icons.merge_rounded, size: 16),
            label: const Text('دمج المحدد'),
          ),
          OutlinedButton.icon(
            key: const Key('studio-merge-similar-page'),
            onPressed: slots.length < 2
                ? null
                : () => unawaited(_promptAutoMergeOnPage()),
            icon: const Icon(Icons.auto_awesome_rounded, size: 16),
            label: const Text('دمج المتشابه (الصفحة دي فقط)'),
          ),
          OutlinedButton.icon(
            onPressed: sel.any((id) => _mergeGroupFor(id) != null)
                ? () {
                    for (final id in sel.toList()) {
                      if (_mergeGroupFor(id) != null) _unmerge(id);
                    }
                  }
                : null,
            icon: const Icon(Icons.call_split_rounded, size: 16),
            label: const Text('فك الدمج'),
          ),
          OutlinedButton.icon(
            key: const Key('studio-split-two'),
            onPressed: slots.length < 2
                ? null
                : () => _splitCurrentPage((slots.length / 2).ceil()),
            icon: const Icon(Icons.vertical_split_outlined, size: 16),
            label: const Text('تقسيم الصفحة لصفحتين'),
          ),
        ],
      ),
      if (sel.isNotEmpty) ...[
        const SizedBox(height: 4),
        Wrap(
          spacing: 2,
          children: [
            TextButton.icon(
              onPressed: _moveSelectionToNewPage,
              icon: const Icon(Icons.post_add_rounded, size: 16),
              label: const Text('نقل لصفحة جديدة'),
            ),
            TextButton.icon(
              onPressed: () => unawaited(_promptMoveToPage()),
              icon: const Icon(Icons.drive_file_move_outline, size: 16),
              label: const Text('نقل لصفحة أخرى'),
            ),
            TextButton.icon(
              onPressed: _excludeSelected,
              icon: const Icon(Icons.visibility_off_outlined, size: 16),
              label: const Text('إخفاء'),
            ),
          ],
        ),
        ..._zoneMoveChips(page, sel),
      ],
      const SizedBox(height: 8),
      TextField(
        key: const Key('studio-items-search'),
        decoration: const InputDecoration(
          prefixIcon: Icon(Icons.search_rounded, size: 18),
          hintText: 'بحث في أصناف الصفحة',
          isDense: true,
          border: OutlineInputBorder(),
        ),
        onChanged: (v) => setState(() => _itemsQuery = v),
      ),
      const SizedBox(height: 4),
      Row(
        children: [
          Expanded(
            child: Text(
              '${slots.length} كارت • ${rows.length} صنف',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12),
            ),
          ),
          TextButton(
            onPressed: _selectAllOnPage,
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            child: const Text('تحديد الكل'),
          ),
          TextButton(
            onPressed: sel.isEmpty ? null : _clearSelection,
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            child: const Text('إلغاء'),
          ),
        ],
      ),
      ReorderableListView(
        key: const Key('studio-items-list'),
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        buildDefaultDragHandles: false,
        onReorderItem: (oldIndex, newIndex) {
          if (!canReorder) return;
          final ids = [for (final r in rows) r.id];
          final moved = ids.removeAt(oldIndex);
          ids.insert(newIndex, moved);
          if (ids.length < 2) return;
          if (newIndex == 0) {
            _reorderItem(moved, ids[1], after: false);
          } else {
            _reorderItem(moved, ids[newIndex - 1], after: true);
          }
        },
        children: [
          for (var k = 0; k < rows.length; k++)
            KeyedSubtree(
              key: ValueKey('studio-item-${rows[k].id}'),
              child: _itemRow(rows[k], k, canReorder: canReorder),
            ),
        ],
      ),
      if (hiddenItems.isNotEmpty) ...[
        _sectionTitle('أصناف مخفية (${hiddenItems.length})'),
        for (final p in hiddenItems)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: TextButton(
              onPressed: () => _restoreExcluded(p.id),
              child: const Text('إرجاع'),
            ),
          ),
      ],
    ];
  }

  Widget _itemRow(Product item, int index, {required bool canReorder}) {
    final group = _mergeGroupFor(item.id);
    final checked = _selection.contains(item.id);
    final focused = _selectedProductId == item.id;
    final offer = _magazineOfferPrice(item);
    final old = _stampPrices(item).oldPrice;
    return Material(
      color: focused ? const Color(0xFFEFF6FF) : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () {
          _studioFocusNode.requestFocus();
          setState(() {
            _selectedLayerId = null;
            _selectedIds
              ..clear()
              ..add(item.id);
            _selectedProductId = item.id;
          });
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            children: [
              if (canReorder)
                ReorderableDragStartListener(
                  index: index,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 2),
                    child: Icon(Icons.drag_indicator_rounded,
                        size: 18, color: Color(0xFF9CA3AF)),
                  ),
                ),
              Checkbox(
                value: checked,
                visualDensity: VisualDensity.compact,
                onChanged: (_) => setState(() {
                  if (_selectedIds.isEmpty && _selectedProductId != null) {
                    _selectedIds.add(_selectedProductId!);
                  }
                  if (!_selectedIds.remove(item.id)) {
                    _selectedIds.add(item.id);
                  }
                  _selectedProductId =
                      _selectedIds.isEmpty ? null : _selectedIds.last;
                }),
              ),
              SizedBox(
                width: 38,
                height: 38,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: ProductImage(imageUrl: item.imageUrl, iconSize: 18),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                    Text(
                      [
                        offer.toStringAsFixed(2),
                        if (old != null) 'بدل ${old.toStringAsFixed(2)}',
                        if (group != null)
                          group.first == item.id ? 'كارت مدمج' : 'ضمن دمج',
                      ].join(' • '),
                      style: const TextStyle(
                          fontSize: 11, color: Color(0xFFB91C1C)),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// «إخفاء إطار الكارت» for [ids] in one undo step, plus one-click title
  /// colours for text that now sits directly on the page background.
  List<Widget> _cardFrameControls(
    String k,
    List<String> ids,
    PromoItemOverride po,
  ) {
    final frameless = po.showCardFrame == false;
    return [
      SwitchListTile(
        key: Key('$k-hide-frame'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        secondary: const Icon(Icons.crop_free_rounded),
        title: const Text(
          'إخفاء إطار الكارت (بدون خلفية وبوردر)',
          style: TextStyle(fontWeight: FontWeight.w800),
        ),
        subtitle: const Text(
          'الصورة والوصف والسعر والوزن تبقى كما هي',
          style: TextStyle(fontSize: 11),
        ),
        value: frameless,
        onChanged: (v) => _patchIds(
          ids,
          (p) => v
              ? p.copyWith(showCardFrame: false)
              : p.copyWith(clearShowCardFrame: true),
        ),
      ),
      if (frameless)
        Wrap(
          spacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text(
              'لون الوصف:',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
            ),
            for (final (name, label, color) in const [
              ('white', 'أبيض', Color(0xFFFFFFFF)),
              ('black', 'أسود', Color(0xFF0F172A)),
              ('yellow', 'أصفر', Color(0xFFFFD600)),
            ])
              ChoiceChip(
                key: Key('$k-title-$name'),
                label: Text(label),
                selected: po.titleColor == color,
                onSelected: (_) =>
                    _patchIds(ids, (p) => p.copyWith(titleColor: color)),
              ),
          ],
        ),
      const SizedBox(height: 6),
    ];
  }

  List<Widget> _cardTab() {
    final layer = _selectedLayer;
    if (layer != null) return _layerEditor(layer);
    final id = _selectedProductId;
    final product = id == null ? null : _productById(id);
    if (product == null) {
      return [
        Text(
          'اختر كارت صنف أو طبقة (نص / سعر / صورة) من الصفحة لتعديلها.',
          style: TextStyle(
            color: context.palette.muted,
            fontWeight: FontWeight.w700,
          ),
        ),
      ];
    }
    final group = _mergeGroupFor(product.id);
    final primary = group?.first ?? product.id;
    final po = _itemOverrides[primary] ?? const PromoItemOverride();
    void patch(PromoItemOverride Function(PromoItemOverride) f,
            {bool live = false}) =>
        _patchIds([primary], f, debounce: live);
    // Price / weight badge styling follows the whole multi-selection.
    final batch = <String>{
      primary,
      for (final sid in _selection) _mergeGroupFor(sid)?.first ?? sid,
    }.toList();
    void stylePatch(PromoItemOverride Function(PromoItemOverride) f,
            {bool live = false}) =>
        _patchIds(batch, f, debounce: live);
    final members = [
      for (final mid in group ?? [primary]) _productById(mid),
    ].whereType<Product>().toList();
    final primaryProduct = _productById(primary) ?? product;
    final defaultTitle = members.length > 1
        ? mergedMagazineTitle([for (final m in members) m.name])
        : primaryProduct.name;
    return [
      if (batch.length > 1)
        _batchBanner(
          'card-batch-badge',
          'محدد ${batch.length} أصناف — التعديلات تُطبّق على الجميع',
        ),
      Text(
        product.name,
        style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14),
      ),
      const SizedBox(height: 6),
      Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: const Color(0xFFEFF6FF),
          borderRadius: BorderRadius.circular(8),
        ),
        child: const Text(
          'اسحب الصورة داخل الكارت لتحريكها، واسحب شارة السعر لنقلها. '
          'في البنتو: اسحب كارتاً على آخر للتبديل، والركن لتغيير الحجم.',
          style: TextStyle(fontSize: 11),
        ),
      ),
      const SizedBox(height: 8),
      ..._cardFrameControls('card', batch, po),
      ..._cardImageBox(primary),
      const SizedBox(height: 6),
      _accordion('1. الاسم والوصف', initiallyExpanded: true, [
        _StudioTextField(
          key: ValueKey('card-title-$primary'),
          fieldKey: const Key('card-title-field'),
          focusNode: _cardTitleFocus,
          text: po.displayName ?? defaultTitle,
          hintText: defaultTitle,
          labelText: 'وصف الكارت (نقرتين على الكارت للتعديل)',
          onChanged: (v) {
            final t = v.trim();
            patch(
              (p) => t.isEmpty || t == defaultTitle
                  ? p.copyWith(clearName: true)
                  : p.copyWith(displayName: v),
              live: true,
            );
          },
        ),
        ..._manualPriceFields(primary),
        _slider(
          label: 'حجم الخط',
          value: po.titleFontSize ?? _style.nameFontSize,
          min: 9,
          max: 32,
          format: (v) => v.toStringAsFixed(0),
          onChanged: (v) =>
              patch((p) => p.copyWith(titleFontSize: v), live: true),
        ),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            FilterChip(
              label: const Text('عريض'),
              selected: po.titleBold ?? true,
              onSelected: (v) => patch((p) => p.copyWith(titleBold: v)),
            ),
            for (final a in const [
              ('start', 'يمين'),
              ('center', 'وسط'),
              ('end', 'يسار')
            ])
              ChoiceChip(
                label: Text(a.$2),
                selected: (po.titleAlign ?? 'center') == a.$1,
                onSelected: (_) => patch((p) => p.copyWith(titleAlign: a.$1)),
              ),
            for (final n in const [1, 2, 3])
              ChoiceChip(
                label: Text('$n سطر'),
                selected: (po.titleMaxLines ?? 2) == n,
                onSelected: (_) => patch((p) => p.copyWith(titleMaxLines: n)),
              ),
            FilterChip(
              label: const Text('العنوان أعلى الصورة'),
              selected: po.titleOnTop,
              onSelected: (v) => patch((p) => p.copyWith(titleOnTop: v)),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          children: [
            for (final c in const [
              Color(0xFF0F172A),
              Color(0xFFD32F2F),
              Color(0xFF0B3D6E),
              Color(0xFF15803D),
              Colors.white,
            ])
              InkWell(
                onTap: () => patch((p) => p.copyWith(titleColor: c)),
                child: Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    color: c,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: po.titleColor == c
                          ? const Color(0xFF2563EB)
                          : const Color(0xFFD1D5DB),
                      width: po.titleColor == c ? 3 : 1,
                    ),
                  ),
                ),
              ),
            TextButton(
              onPressed: () => patch((p) => p.copyWith(clearTitleStyle: true)),
              child: const Text('افتراضي'),
            ),
          ],
        ),
      ]),
      _accordion('2. الصورة والدمج', [
        _slider(
          label: 'تكبير الصورة',
          value: po.imageZoom,
          min: 0.5,
          max: 2.5,
          onChanged: (v) => _patchIds(
              [primary], (p) => p.copyWith(imageZoom: v),
              debounce: true),
        ),
        _slider(
          label: 'تدوير',
          value: po.imageRotation,
          min: -180,
          max: 180,
          format: (v) => '${v.round()}°',
          onChanged: (v) => _patchIds(
            [primary],
            (p) => p.copyWith(imageRotation: v),
            debounce: true,
          ),
        ),
        TextButton.icon(
          onPressed: () => _patchIds(
            [primary],
            (p) => p.copyWith(
              imageZoom: 1,
              imageRotation: 0,
              imageOffsetX: 0,
              imageOffsetY: 0,
            ),
          ),
          icon: const Icon(Icons.center_focus_strong_rounded, size: 16),
          label: const Text('إعادة ضبط الصورة'),
        ),
        if (group != null) ...[
          _sectionTitle('صور الكارت المدمج (${group.length})'),
          for (var k = 0; k < group.length; k++)
            if (_productById(group[k]) case final v?)
              Row(
                children: [
                  Checkbox(
                    value: !po.hiddenVariantIds.contains(v.id),
                    visualDensity: VisualDensity.compact,
                    onChanged: (_) => _toggleVariantArt(primary, v.id),
                  ),
                  SizedBox(
                    width: 30,
                    height: 30,
                    child: ProductImage(imageUrl: v.imageUrl, iconSize: 14),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      v.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11),
                    ),
                  ),
                  if (k > 0) ...[
                    IconButton(
                      tooltip: 'تقديم',
                      visualDensity: VisualDensity.compact,
                      onPressed:
                          k > 1 ? () => _moveMergeMember(v.id, -1) : null,
                      icon: const Icon(Icons.arrow_upward_rounded, size: 16),
                    ),
                    IconButton(
                      tooltip: 'تأخير',
                      visualDensity: VisualDensity.compact,
                      onPressed: k < group.length - 1
                          ? () => _moveMergeMember(v.id, 1)
                          : null,
                      icon: const Icon(Icons.arrow_downward_rounded, size: 16),
                    ),
                    IconButton(
                      tooltip: 'إزالة من الدمج',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _removeFromMerge(v.id),
                      icon: const Icon(Icons.close_rounded, size: 16),
                    ),
                  ],
                ],
              ),
        ],
        PopupMenuButton<String>(
          tooltip: 'إضافة صنف من الصفحة إلى هذا الكارت',
          onSelected: (other) => _addToMerge(primary, other),
          itemBuilder: (_) => [
            for (final p in _currentPageSlotProducts())
              if (p.id != primary)
                PopupMenuItem(value: p.id, child: Text(p.name)),
          ],
          child: const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: [
                Icon(Icons.add_photo_alternate_outlined, size: 18),
                SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'إضافة صورة صنف آخر للكارت (دمج)',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
      ]),
      _accordion('3. شارة السعر والوزن', [
        ..._priceTagControls(
          k: 'card-tag',
          ids: batch.toSet(),
          preset: po.priceBadgeStyle ?? _style.priceBadgeStyle,
          tag: po.priceTag ?? PromoPriceTagStyle.none,
          scale: po.priceScale,
          minScale: 0.5,
          maxScale: 2.5,
          rotation: po.priceTag?.rotation ?? 0,
          showOld: !po.hideOldPrice,
          currency: po.currency,
          onChange: (c) => stylePatch(c.applyToCard),
        ),
        TextButton(
          key: const Key('card-price-reset-position'),
          onPressed: () => stylePatch((p) => p.copyWith(
                priceOffsetX: 0,
                priceOffsetY: 0,
                priceScale: 1,
              )),
          child: const Text('إرجاع مكان السعر'),
        ),
      ]),
      _accordion(
        'شارة الوزن وتسعير الوزن',
        icon: Icons.scale_outlined,
        initiallyExpanded: _isWeightedItem(primaryProduct, po),
        [
          ..._weightPricingCard(primaryProduct, po, stylePatch, ids: batch),
          const Divider(height: 18),
          ..._weightBadgeCard(primary, po, stylePatch, textPatch: patch),
        ],
      ),
      _accordion('4. حجم الكارت', [
      Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final s in [
            ('عادي 1×1', 1, 1),
            ('عريض 2×1', 2, 1),
            ('طويل 1×2', 1, 2),
            ('بطل 2×2', 2, 2),
            ('عرض كامل', _bentoColsOf(_currentPage), 1),
          ])
            ChoiceChip(
              label: Text(s.$1, style: const TextStyle(fontSize: 11)),
              selected: (po.colSpan ?? 1) == s.$2 && (po.rowSpan ?? 1) == s.$3,
              onSelected: (_) => _setSpan(primary, s.$2, s.$3),
            ),
        ],
      ),
      Text(
        'الكارت يتحول لشبكة بنتو ويعاد ترتيب باقي الكروت تلقائياً.',
        style: TextStyle(fontSize: 11, color: context.palette.muted),
      ),
      ]),
      _accordion('خيارات متقدمة (الأصناف المحددة)', [_buildItemTools()]),
    ];
  }

  List<Widget> _layerEditor(PromoFreeLayer layer) {
    void upd(PromoFreeLayer Function(PromoFreeLayer) f) =>
        _updateLayer(layer.id, f);
    final stamps = {
      for (final l in _layersOf(_currentPage))
        if (l.kind == PromoLayerKind.price && _layerSelection.contains(l.id))
          l.id,
    };
    return [
      if (stamps.length > 1)
        _batchBanner(
          'stamp-batch-badge',
          'محدد ${stamps.length} أسعار — التعديلات تُطبّق على الجميع',
        ),
      Row(
        children: [
          Expanded(
            child: Text(
              'طبقة: ${layer.kind.label}',
              style: const TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
          IconButton(
            tooltip: 'تكرار',
            onPressed: () => _duplicateLayer(layer.id),
            icon: const Icon(Icons.copy_rounded, size: 18),
          ),
          IconButton(
            tooltip: 'حذف (Delete)',
            onPressed: () => _deleteLayer(layer.id),
            icon: const Icon(Icons.delete_outline_rounded,
                size: 18, color: Color(0xFFDC2626)),
          ),
        ],
      ),
      if (layer.kind == PromoLayerKind.text) ...[
        _StudioTextField(
          key: ValueKey('layer-text-${layer.id}'),
          fieldKey: const Key('layer-text-field'),
          focusNode: _layerTextFocus,
          text: layer.text,
          labelText: 'النص',
          hintText: 'اكتب النص هنا',
          maxLines: 3,
          onChanged: (v) => upd((l) => l.copyWith(text: v)),
        ),
        _slider(
          label: 'حجم الخط',
          value: layer.fontSize,
          min: 8,
          max: 120,
          format: (v) => v.toStringAsFixed(0),
          onChanged: (v) => upd((l) => l.copyWith(fontSize: v)),
        ),
        _slider(
          label: 'عرض الصندوق',
          value: layer.width,
          min: 0.08,
          max: 1.0,
          onChanged: (v) => upd((l) => l.copyWith(width: v)),
        ),
        FilterChip(
          label: const Text('عريض'),
          selected: layer.bold,
          onSelected: (v) => upd((l) => l.copyWith(bold: v)),
        ),
        _sectionTitle('لون النص / الخلفية'),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final c in [..._studioSwatches.take(8), Colors.white])
              InkWell(
                onTap: () => upd((l) => l.copyWith(color: c)),
                onLongPress: () => upd((l) => l.copyWith(bgColor: c)),
                child: Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    color: c,
                    shape: BoxShape.circle,
                    border: Border.all(color: const Color(0xFFD1D5DB)),
                  ),
                ),
              ),
            TextButton(
              onPressed: () => upd((l) => l.copyWith(
                    bgColor: const Color(0xFFFFEB3B),
                  )),
              child: const Text('خلفية صفراء'),
            ),
            TextButton(
              onPressed: () => upd((l) => l.copyWith(clearBg: true)),
              child: const Text('بدون خلفية'),
            ),
          ],
        ),
        Text('ضغطة: لون النص • ضغطة مطولة: لون الخلفية',
            style: TextStyle(fontSize: 10, color: context.palette.muted)),
      ],
      if (layer.kind == PromoLayerKind.price) ...[
        Row(
          children: [
            Expanded(
              child: TextFormField(
                key: ValueKey('layer-price-${layer.id}'),
                initialValue: layer.price?.toStringAsFixed(2) ?? '',
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'سعر العرض',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onChanged: (v) {
                  final n = double.tryParse(v.trim());
                  if (n != null) upd((l) => l.copyWith(price: n));
                },
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: TextFormField(
                key: ValueKey('layer-old-${layer.id}'),
                initialValue: layer.oldPrice?.toStringAsFixed(2) ?? '',
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'السعر قبل',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onChanged: (v) {
                  final n = double.tryParse(v.trim());
                  upd((l) => n == null
                      ? l.copyWith(clearOldPrice: true)
                      : l.copyWith(oldPrice: n));
                },
              ),
            ),
          ],
        ),
        if (layer.linkedProductId != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'مرتبط بـ: ${_productById(layer.linkedProductId!)?.name ?? layer.linkedProductId}',
              style: const TextStyle(fontSize: 11, color: Color(0xFF2563EB)),
            ),
          ),
        if (layer.transferred) ...[
          const SizedBox(height: 4),
          Text(
            'الصنف منقول من صفحته الأصلية (لا يظهر هناك ولا في التصدير)',
            style: TextStyle(fontSize: 11, color: context.palette.muted),
          ),
          TextButton.icon(
            key: const Key('stamp-restore'),
            onPressed: () => _updateLayer(
              layer.id,
              (l) => l.copyWith(transferred: false),
            ),
            icon: const Icon(Icons.undo_rounded, size: 16),
            label: const Text('إرجاع الصنف لصفحته الأصلية'),
          ),
        ],
        const Divider(height: 18),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            OutlinedButton.icon(
              key: const Key('stamp-select-all'),
              onPressed: _selectAllStamps,
              icon: const Icon(Icons.select_all_rounded, size: 16),
              label: const Text('تحديد كل الأسعار في الصفحة'),
            ),
            OutlinedButton.icon(
              key: const Key('stamp-copy-style'),
              onPressed: () => _copyStampStyleToPage(layer),
              icon: const Icon(Icons.format_paint_outlined, size: 16),
              label: const Text('نسخ هذا التنسيق لكل أسعار الصفحة'),
            ),
          ],
        ),
        Text(
          'Ctrl / Shift + ضغطة على الأسعار لتحديد أكثر من سعر وتعديلها معاً.',
          style: TextStyle(fontSize: 10.5, color: context.palette.muted),
        ),
        const SizedBox(height: 6),
        ..._priceTagControls(
          k: 'stamp-tag',
          ids: stamps,
          preset: layer.badgeStyle,
          tag: layer.tagStyle,
          scale: layer.scale,
          minScale: 0.4,
          maxScale: 3.5,
          rotation: layer.rotation,
          showOld: !layer.tagStyle.hideOld,
          currency: layer.currency,
          onChange: (c) => _editLayers(stamps, c.applyToLayer),
        ),
      ],
      if (layer.kind == PromoLayerKind.image) ...[
        OutlinedButton.icon(
          onPressed: () => unawaited(_replaceLayerImage(layer.id)),
          icon: const Icon(Icons.image_outlined, size: 16),
          label: const Text('استبدال الصورة'),
        ),
        _slider(
          label: 'العرض',
          value: layer.width,
          min: 0.04,
          max: 1.2,
          onChanged: (v) => upd((l) => l.copyWith(width: v)),
        ),
      ],
      if (layer.kind != PromoLayerKind.price)
        _slider(
          label: 'تدوير',
          value: layer.rotation,
          min: -180,
          max: 180,
          format: (v) => '${v.round()}°',
          onChanged: (v) => upd((l) => l.copyWith(rotation: v)),
        ),
      Row(
        children: [
          TextButton.icon(
            onPressed: () => _reorderLayer(layer.id, 1),
            icon: const Icon(Icons.flip_to_front_rounded, size: 16),
            label: const Text('للأمام'),
          ),
          TextButton.icon(
            onPressed: () => _reorderLayer(layer.id, -1),
            icon: const Icon(Icons.flip_to_back_rounded, size: 16),
            label: const Text('للخلف'),
          ),
        ],
      ),
    ];
  }

  List<Widget> _layersTab(int page) {
    final pages = _pages;
    final layers = _layersOf(page);
    final candidates = _stampCandidates();
    final placed = _stampedIdsOn(page);
    final remaining = candidates.where((p) => !placed.contains(p.id)).length;
    final moved = _transferredTo;
    final src = _stampSourcePage;
    final pageMatches = src == null || src >= pages.length
        ? _stampSourceMatches(pages, page, _stampPageQuery)
        : const <int>[];
    return [
      if (layers.isNotEmpty) ...[
        _sectionTitle('طبقات الصفحة (${layers.length}) — الأعلى أولاً'),
        for (final l in layers.reversed)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            selected: l.id == _selectedLayerId,
            leading: Icon(switch (l.kind) {
              PromoLayerKind.text => Icons.text_fields_rounded,
              PromoLayerKind.price => Icons.sell_outlined,
              PromoLayerKind.image => Icons.image_outlined,
            }, size: 18),
            title: Text(
              switch (l.kind) {
                PromoLayerKind.text => l.text.isEmpty ? 'نص' : l.text,
                PromoLayerKind.price =>
                  '${l.price?.toStringAsFixed(2) ?? ''} ${l.linkedProductId == null ? '' : '• ${_productById(l.linkedProductId!)?.name ?? ''}'}',
                PromoLayerKind.image => 'صورة / شارة',
              },
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12),
            ),
            onTap: () => setState(() {
              _selectedLayerId = l.id;
              _selectedProductId = null;
              _selectedIds.clear();
              _inspectorTab = 2;
            }),
            trailing: IconButton(
              visualDensity: VisualDensity.compact,
              onPressed: () => _deleteLayer(l.id),
              icon: const Icon(Icons.close_rounded, size: 16),
            ),
          ),
      ],
      const Divider(height: 22),
      const Text(
        'بوستر جاهز (أسعار فقط)',
        style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
      ),
      const SizedBox(height: 6),
      FilledButton.icon(
        key: const Key('studio-add-artwork'),
        onPressed: _busy ? null : () => unawaited(_addArtworkPages()),
        icon: const Icon(Icons.picture_as_pdf_outlined, size: 18),
        label: const Text('+ بوستر جاهز (أسعار فقط)'),
      ),
      const SizedBox(height: 4),
      Text(
        'لملفات الموردين المرسوم فيها الأصناف بالفعل: كل صفحة PDF تصبح صفحة مستقلة وتضع عليها الأسعار فقط. '
        'لوضع خلفية شركة على صفحة أصناف عادية استخدم «خلفية الشركة / إطار الصفحة» في تبويب الصفحة.',
        style: TextStyle(fontSize: 11, color: context.palette.muted),
      ),
      _sectionTitle('سحب الأسعار من صفحة أصناف (بدون أخطاء كتابة)'),
      SwitchListTile(
        key: const Key('stamp-transfer-toggle'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: const Text(
          'إزالة الأصناف المنقولة من الصفحة الأصلية تلقائياً',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
        ),
        subtitle: const Text(
          'الصنف يختفي من صفحته ومن التصدير، ويرجع بحذف السعر أو Ctrl+Z',
          style: TextStyle(fontSize: 10.5),
        ),
        value: _stampTransfer,
        onChanged: (v) => setState(() => _stampTransfer = v),
      ),
      if (_stampProductId != null)
        Container(
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: const Color(0xFFEFF6FF),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0xFF93C5FD)),
          ),
          child: Row(
            children: [
              const Icon(Icons.ads_click_rounded,
                  size: 18, color: Color(0xFF2563EB)),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'اضغط على الصفحة لوضع سعر: ${_productById(_stampProductId!)?.name ?? ''}',
                  style: const TextStyle(fontSize: 11),
                ),
              ),
              TextButton(
                onPressed: () => setState(() => _stampProductId = null),
                child: const Text('إيقاف'),
              ),
            ],
          ),
        ),
      if (src == null || src >= pages.length) ...[
        TextField(
          key: const Key('stamp-page-search'),
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search_rounded, size: 18),
            hintText: 'ابحث عن صفحة بالاسم أو الرقم أو اسم صنف...',
            isDense: true,
            border: OutlineInputBorder(),
          ),
          onChanged: (v) => setState(() => _stampPageQuery = v),
        ),
        const SizedBox(height: 6),
        if (pageMatches.isEmpty)
          Text(
            'لا توجد صفحات أصناف مطابقة',
            style: TextStyle(fontSize: 11, color: context.palette.muted),
          ),
        for (final i in pageMatches.take(80)) _stampPageTile(pages, i, moved),
      ] else ...[
        Row(
          children: [
            IconButton(
              key: const Key('stamp-source-back'),
              tooltip: 'كل الصفحات',
              visualDensity: VisualDensity.compact,
              onPressed: () => setState(() {
                _stampSourcePage = null;
                _stampChecked.clear();
                _stampQuery = '';
              }),
              icon: const Icon(Icons.arrow_forward_rounded, size: 18),
            ),
            Expanded(
              child: Text(
                _stampPageTitle(pages, src),
                style: const TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w900),
              ),
            ),
          ],
        ),
        TextField(
          key: const Key('stamp-item-search'),
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search_rounded, size: 18),
            hintText: 'بحث بالاسم أو الباركود',
            isDense: true,
            border: OutlineInputBorder(),
          ),
          onChanged: (v) => setState(() => _stampQuery = v),
        ),
        const SizedBox(height: 6),
        Text(
          'تم وضع ${candidates.length - remaining} • متبقي $remaining',
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
        ),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton.icon(
              key: const Key('stamp-check-all'),
              onPressed: () => setState(() {
                final open = [
                  for (final p in candidates)
                    if (!placed.contains(p.id)) p.id,
                ];
                if (open.every(_stampChecked.contains)) {
                  _stampChecked.removeAll(open);
                } else {
                  _stampChecked.addAll(open);
                }
              }),
              icon: const Icon(Icons.checklist_rounded, size: 16),
              label: const Text('تحديد كل أصناف الصفحة'),
            ),
            FilledButton.icon(
              key: const Key('stamp-drop-checked'),
              onPressed: _stampChecked.isEmpty
                  ? null
                  : () => _dropCheckedStamps(candidates),
              icon: const Icon(Icons.download_rounded, size: 16),
              label: Text('إنزال المحدد للديزاين (${_stampChecked.length})'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        for (final p in candidates.take(120))
          _stampRow(p, placed.contains(p.id), checkable: true),
        if (candidates.length > 120)
          Text('… ${candidates.length - 120} صنف آخر — استخدم البحث',
              style: const TextStyle(fontSize: 11)),
      ],
      _sectionTitle('نمط الأسعار المختومة'),
      Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final s in PromoPriceBadgeStyle.values)
            ChoiceChip(
              label: Text(s.label, style: const TextStyle(fontSize: 11)),
              selected: _stampStyle == s,
              onSelected: (_) => setState(() => _stampStyle = s),
            ),
        ],
      ),
      Row(
        children: [
          const SizedBox(width: 92, child: Text('الحجم', style: TextStyle(fontSize: 12))),
          Expanded(
            child: Slider(
              value: _stampScale.clamp(0.4, 3.0),
              min: 0.4,
              max: 3.0,
              onChanged: (v) => setState(() => _stampScale = v),
            ),
          ),
        ],
      ),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          OutlinedButton.icon(
            onPressed: _applyStampStyleToPage,
            icon: const Icon(Icons.format_paint_outlined, size: 16),
            label: const Text('تطبيق النمط على كل أسعار الصفحة'),
          ),
          OutlinedButton.icon(
            onPressed: _refreshLinkedPrices,
            icon: const Icon(Icons.sync_rounded, size: 16),
            label: const Text('تحديث الأسعار المرتبطة'),
          ),
          if (src != null && src < pages.length)
            OutlinedButton.icon(
              onPressed: () => _toggleHiddenPage(src),
              icon: Icon(
                _hiddenPages.contains(src)
                    ? Icons.visibility_rounded
                    : Icons.visibility_off_outlined,
                size: 16,
              ),
              label: Text(_hiddenPages.contains(src)
                  ? 'إظهار صفحة الأصناف الأصلية'
                  : 'إخفاء صفحة الأصناف الأصلية من المجلة'),
            ),
        ],
      ),
    ];
  }

  Widget _stampPageTile(
    List<_FlyerPageModel> pages,
    int i,
    Map<String, int> moved,
  ) {
    final items = _pageItems(i, pages[i]);
    final left = items.where((p) => !moved.containsKey(p.id)).length;
    final origin = _programOriginFor(pages, i);
    final allMoved = _autoHidden(i, pages, moved);
    return Card(
      key: Key('stamp-page-$i'),
      margin: const EdgeInsets.only(bottom: 4),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: Color(0xFFE5E7EB)),
      ),
      child: ListTile(
        dense: true,
        visualDensity: VisualDensity.compact,
        leading: CircleAvatar(
          radius: 14,
          backgroundColor: const Color(0xFFEFF6FF),
          child: Text('${i + 1}', style: const TextStyle(fontSize: 11)),
        ),
        title: Text(
          _stampPageTitle(pages, i),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
        ),
        subtitle: Text(
          [
            if (origin != null && origin.isNotEmpty) origin,
            allMoved ? 'تم نقل كل الأصناف لتصميم شركة' : 'متبقي $left',
          ].join(' • '),
          style: TextStyle(
            fontSize: 10.5,
            color: allMoved ? const Color(0xFF15803D) : null,
          ),
        ),
        trailing: const Icon(Icons.chevron_left_rounded, size: 18),
        onTap: () => setState(() {
          _stampSourcePage = i;
          _stampChecked.clear();
          _stampQuery = '';
        }),
      ),
    );
  }

  Widget _stampRow(Product p, bool placed, {bool checkable = false}) {
    final prices = _stampPrices(p);
    final armed = _stampProductId == p.id;
    final row = Container(
      margin: const EdgeInsets.only(bottom: 4),
      decoration: BoxDecoration(
        color: armed ? const Color(0xFFDBEAFE) : null,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: armed ? const Color(0xFF2563EB) : const Color(0xFFE5E7EB),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => _armStamp(p.id),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Row(
            children: [
              if (checkable)
                Checkbox(
                  key: Key('stamp-check-${p.id}'),
                  visualDensity: VisualDensity.compact,
                  value: placed || _stampChecked.contains(p.id),
                  onChanged: placed
                      ? null
                      : (v) => setState(() {
                            if (v == true) {
                              _stampChecked.add(p.id);
                            } else {
                              _stampChecked.remove(p.id);
                            }
                          }),
                )
              else
                const Icon(Icons.drag_indicator_rounded,
                    size: 16, color: Color(0xFF9CA3AF)),
              SizedBox(
                width: 34,
                height: 34,
                child: ProductImage(imageUrl: p.imageUrl, iconSize: 16),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 11, fontWeight: FontWeight.w700),
                    ),
                    Text(
                      [
                        prices.price.toStringAsFixed(2),
                        if (prices.oldPrice != null)
                          'بدل ${prices.oldPrice!.toStringAsFixed(2)}',
                      ].join(' • '),
                      style: const TextStyle(
                          fontSize: 11, color: Color(0xFFB91C1C)),
                    ),
                  ],
                ),
              ),
              if (placed)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 4),
                  child: Icon(Icons.check_circle_rounded,
                      size: 18, color: Color(0xFF16A34A)),
                ),
              IconButton(
                tooltip: 'إضافة للصفحة',
                visualDensity: VisualDensity.compact,
                onPressed: () => _stampAtNextSlot(p),
                icon: const Icon(Icons.add_circle_outline_rounded, size: 18),
              ),
            ],
          ),
        ),
      ),
    );
    return Draggable<String>(
      data: '$_stampDragPrefix${p.id}',
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: Material(
        color: Colors.transparent,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: const Color(0xFFD32F2F),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            prices.price.toStringAsFixed(2),
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
      ),
      child: row,
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final pages = _pages;
    final mergedByPrimary = _mergedByPrimary;
    final productsById = <String, Product>{
      for (final product in _orderedProducts) product.id: product,
      for (final product in _manualProducts) product.id: product,
    };
    _ensureKeys();
    final pageCount = pages.length;
    final transferred = _transferredTo;
    final editingIndices = _editingIndices;
    final savedIndices = _savedIndices;
    final viewIndices = [
      for (final i in _viewerSavedOnly
          ? savedIndices
          : List<int>.generate(pageCount, (i) => i))
        if (!_skipsExport(i, pages)) i,
    ];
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

    return ValueListenableBuilder<int>(
      valueListenable: _saveTick,
      builder: (context, _, child) => PopScope(
        canPop: _exitConfirmed || !_hasUnsavedWork,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) unawaited(_confirmExit());
        },
        child: child!,
      ),
      child: KeyedSubtree(
        child: Focus(
          focusNode: _studioFocusNode,
          autofocus: true,
          onKeyEvent: _onStudioKey,
          child: Material(
            color: Colors.white,
            child: SizedBox.expand(
              child: Stack(
                children: [
                  Column(
                    children: [
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.rtl,
                          child: Row(
                            children: [
                              if (_rightCollapsed)
                                _collapsedRail()
                              else
                                RepaintBoundary(
                                  child: _buildRightRail(
                                    pages: pages,
                                    safeIndex: safeIndex,
                                    editingIndices: editingIndices,
                                    savedIndices: savedIndices,
                                    viewIndices: viewIndices,
                                    viewerCursor: viewerCursor,
                                  ),
                                ),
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
                                                  icon: const Icon(Icons
                                                      .auto_stories_rounded),
                                                  label:
                                                      const Text('عرض المجلة'),
                                                ),
                                              ],
                                            ),
                                          )
                                        : Column(
                                            children: [
                                              Expanded(
                                                child: ClipRect(
                                                  child: ColoredBox(
                                                    color:
                                                        const Color(0xFFE5E7EB),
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
                                                                child: _withLayers(
                                                                    i,
                                                                    safeIndex,
                                                                    _brandConfig(i).layout.isBrandAd
                                                                        ? _BrandAdPage(
                                                                            config:
                                                                                _brandConfig(i),
                                                                            productsById:
                                                                                productsById,
                                                                            itemOverrides:
                                                                                _itemOverrides,
                                                                            mergedByPrimary:
                                                                                mergedByPrimary,
                                                                            selectedZoneId: i == safeIndex
                                                                                ? _effectiveZone(i)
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
                                                                            style:
                                                                                _style,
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
                                                                                _effectiveZoom,
                                                                            onZoneTap:
                                                                                (zoneId) {
                                                                              if (_selectedZoneId == zoneId) {
                                                                                return;
                                                                              }
                                                                              setState(() => _selectedZoneId = zoneId);
                                                                            },
                                                                            onZoneUpload:
                                                                                (zoneId) {
                                                                              setState(() => _selectedZoneId = zoneId);
                                                                              unawaited(_pickZoneBackground(i, zoneId));
                                                                            },
                                                                            onZoneClearBg:
                                                                                (zoneId) {
                                                                              setState(() => _selectedZoneId = zoneId);
                                                                              unawaited(_clearZoneBackground(i, zoneId));
                                                                            },
                                                                            onZoneAddProducts:
                                                                                (zoneId) {
                                                                              setState(() => _selectedZoneId = zoneId);
                                                                              unawaited(_pickZoneProducts(i, zoneId));
                                                                            },
                                                                            onZoneAddOverlay:
                                                                                (zoneId) {
                                                                              setState(() => _selectedZoneId = zoneId);
                                                                              _addZoneOverlay(i, zoneId);
                                                                            },
                                                                            onProductTap:
                                                                                (zoneId, product) {
                                                                              _selectedZoneId = zoneId;
                                                                              _onProductTap(product);
                                                                            },
                                                                            onPlacementMoved: (zoneId,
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
                                                                            onPlacementScaled: (_,
                                                                                productId,
                                                                                factor) {
                                                                              _commitGroupCardScale(productId, factor);
                                                                            },
                                                                            onOverlayMoved: (zoneId,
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
                                                                              _canvasPanLock.value = active;
                                                                            },
                                                                          )
                                                                        : _FlyerPage(
                                                                            theme:
                                                                                _theme,
                                                                            model:
                                                                                pages[i],
                                                                            products:
                                                                                _renderSlots(
                                                                              i,
                                                                              pages[i],
                                                                              transferred,
                                                                            ),
                                                                            branding:
                                                                                _branding,
                                                                            pageOverride:
                                                                                _pageOverrides[i],
                                                                            sectionLabel:
                                                                                _labelForPage(i, pages[i]),
                                                                            globalHeaderAspect:
                                                                                _globalHeaderAspect,
                                                                            globalFooterAspect:
                                                                                _globalFooterAspect,
                                                                            showDatesOnCover:
                                                                                _showDatesOnCover,
                                                                            preferDesignedCover:
                                                                                _preferDesignedCover,
                                                                            coverTitle: _coverTitleCtrl.text.trim().isEmpty
                                                                                ? 'أقوى عروض سفير ماركت'
                                                                                : _coverTitleCtrl.text.trim(),
                                                                            validity:
                                                                                _validityBanner,
                                                                            pageLabel: _showPageNumber
                                                                                ? 'صفحة ${i + 1} من $pageCount'
                                                                                : null,
                                                                            style:
                                                                                _style,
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
                                                                            snapFree:
                                                                                _snapFree,
                                                                            onImagePan:
                                                                                _panImage,
                                                                            onPriceDrag:
                                                                                _dragPrice,
                                                                            onWeightDrag:
                                                                                _dragWeight,
                                                                            onCardGestureEnd:
                                                                                _onCardGestureEnd,
                                                                            onSwap:
                                                                                _swapCards,
                                                                            onSpan:
                                                                                _setSpan,
                                                                            onFreeMove:
                                                                                _freeMove,
                                                                            frameEditing: i == safeIndex &&
                                                                                !_busy &&
                                                                                !_viewerOpen,
                                                                            selectedZone:
                                                                                _frameZone,
                                                                            onFrameSet: (f) =>
                                                                                _commitFrame(i, f),
                                                                            onZoneSelect:
                                                                                _selectFrameZone,
                                                                            onFrameDragActive: (active) =>
                                                                                _canvasPanLock.value = active,
                                                                            selectedDesignLayer:
                                                                                _designLayerId,
                                                                            onDesignSelect:
                                                                                _selectDesignLayer,
                                                                            onCardCommit:
                                                                                _commitCardMove,
                                                                            cardGuides:
                                                                                _cardGuides,
                                                                            cardDrag:
                                                                                _cardDrag,
                                                                            cardRectDrag:
                                                                                _cardRectDrag,
                                                                            onCardRectCommit:
                                                                                _commitCardRects,
                                                                            onCardResize:
                                                                                _commitCardResize,
                                                                            designDrag:
                                                                                _designDrag,
                                                                            framePreview: i == safeIndex
                                                                                ? _framePreview
                                                                                : null,
                                                                            contentBgSelected:
                                                                                i == safeIndex && _contentBgSelected,
                                                                            onContentBgSelect:
                                                                                _selectContentBg,
                                                                          )),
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
                              if (!_viewerOpen) ...[
                                VerticalDivider(
                                    width: 1, color: palette.border),
                                RepaintBoundary(child: _buildInspector()),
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
    this.pageLabel,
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
    this.snapFree = true,
    this.onImagePan,
    this.onPriceDrag,
    this.onWeightDrag,
    this.onCardGestureEnd,
    this.onSwap,
    this.onSpan,
    this.onFreeMove,
    this.frameEditing = false,
    this.selectedZone,
    this.onFrameSet,
    this.onZoneSelect,
    this.onFrameDragActive,
    this.selectedDesignLayer,
    this.onDesignSelect,
    this.onCardCommit,
    this.cardGuides,
    this.cardDrag,
    this.designDrag,
    this.framePreview,
    this.contentBgSelected = false,
    this.onContentBgSelect,
    this.cardRectDrag,
    this.onCardRectCommit,
    this.onCardResize,
  });

  /// Live box of the card being moved / resized (page pixels).
  final ValueNotifier<PromoCardRectDrag?>? cardRectDrag;

  /// Move released: final box of every moved card (one undo step).
  final void Function(Map<String, Rect> rects)? onCardRectCommit;

  /// Corner resize released: final box and reference box (page pixels).
  final void Function(String id, Rect rect, Size ref)? onCardResize;

  /// «خلفية منطقة الأصناف» picked (dashed, non-printable highlight).
  final bool contentBgSelected;

  /// Click on empty middle space (no card / design image under it).
  final VoidCallback? onContentBgSelect;

  /// Current page in the editor: safe-area guides, split handles and the
  /// selected zone outline (never printed).
  final bool frameEditing;

  /// Selected design image (move / resize box, current page only).
  final String? selectedDesignLayer;
  final ValueChanged<String?>? onDesignSelect;

  /// «✥» card drag released: final card offset in page pixels (one undo
  /// step). While dragging only [cardDrag] / [cardGuides] change.
  final void Function(String id, Offset offsetPx)? onCardCommit;
  final ValueNotifier<List<PromoSnapGuide>>? cardGuides;
  final ValueNotifier<PromoCardDrag?>? cardDrag;

  /// Live move / resize / opacity of one design image (not yet committed).
  final ValueNotifier<PromoDesignLayer?>? designDrag;

  /// Live safe-area insets (guide drag or sidebar slider), drawn by the
  /// guide overlay only; the grid reflows once on commit.
  final ValueNotifier<PromoPageFrame?>? framePreview;
  final int? selectedZone;

  /// Guide / divider / design drag released: the final frame (one undo step).
  final ValueChanged<PromoPageFrame>? onFrameSet;
  final ValueChanged<int>? onZoneSelect;
  final ValueChanged<bool>? onFrameDragActive;

  final bool snapFree;

  /// Selected card: drag the weight badge (card pixels).
  final void Function(String id, Offset delta)? onWeightDrag;

  /// Selected card: drag moves the photo inside the card (photo fractions).
  final void Function(String id, Offset fractionDelta)? onImagePan;

  /// Selected card: drag the price tag (card pixels).
  final void Function(String id, Offset delta)? onPriceDrag;
  final VoidCallback? onCardGestureEnd;

  /// Bento: drop card [a] on card [b].
  final void Function(String a, String b)? onSwap;
  final void Function(String id, int w, int h)? onSpan;
  final void Function(String id, Rect rect)? onFreeMove;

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

  /// «صفحة X من Y»; null (the default) renders nothing and reserves no space.
  final String? pageLabel;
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

  _WeightBadgeDefaults get _weightDefaults => _weightDefaultsFor(pageOverride);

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
    final frame = pageOverride?.frame;
    final chrome = !(frame?.hideDefaultHeaderFooter ?? false);
    final label = pageLabel;
    // Header / section pill / middle / label / footer. The ghost copy (chrome
    // invisible, no pill or label) places «خلفية منطقة الأصناف» flush from the
    // header to the footer, under the design images.
    Widget column(Widget middle, {bool ghost = false}) {
      Widget hide(Widget w) => ghost
          ? Visibility(
              visible: false,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              child: w,
            )
          : w;
      return Column(
        children: [
          if (chrome)
            hide(_buildHeaderBand(
              large: model.halfHero,
              customBytes: model.halfHero
                  ? (branding.coverBytes ?? headerBytes)
                  : headerBytes,
              customAspect: model.halfHero ? null : headerAspect,
            )),
          if (!ghost &&
              chrome &&
              sectionTitle != null &&
              sectionTitle.trim().isNotEmpty)
            hide(Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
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
            )),
          Expanded(child: middle),
          if (!ghost && chrome && footerBytes != null && label != null)
            hide(Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: Text(
                  label,
                  style: const TextStyle(
                    color: _titleNavy,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            )),
          if (chrome)
            hide(_buildFooterBand(
              customBytes: footerBytes,
              customAspect: footerAspect,
            )),
        ],
      );
    }

    return Directionality(
      textDirection: TextDirection.rtl,
      child: _PageRoot(
        child: SizedBox(
          width: _PromoMagazineDialogState._pageW,
          height: _PromoMagazineDialogState._pageH,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: _backgroundLayer(
                  contentBg: frame != null && frame.hasContentBg
                      ? IgnorePointer(
                          child: column(_contentBgFill(frame), ghost: true),
                        )
                      : null,
                ),
              ),
              if (frame != null) ..._designHitArea(frame),
              column(_contentArea(
                frame == null
                    ? ClipRect(child: _buildProductGrid())
                    : _framedContent(frame),
              )),
              if (_absoluteCards) Positioned.fill(child: _cardCanvas()),
              if (_sticker != PromoPageSticker.none)
                Positioned(
                  top: 16,
                  left: 12,
                  child: _PageSticker(
                    label: _sticker.label,
                    color: effectiveAccent,
                  ),
                ),
              ..._editingOverlays(frame),
            ],
          ),
        ),
      ),
    );
  }

  /// Page base: theme / company design, with [contentBg] between the base
  /// colour and the design images.
  Widget _backgroundLayer({Widget? contentBg}) {
    final frame = pageOverride?.frame;
    if (frame != null &&
        (frame.designLayers.isNotEmpty || frame.pageBaseColor != null)) {
      return _designBackground(frame, contentBg: contentBg);
    }
    final mode = themeCustom.backgroundStyle;
    final Widget base;
    if (mode == PromoPageBackgroundStyle.customImage &&
        themeCustom.backgroundBytes != null) {
      base = Image.memory(
        themeCustom.backgroundBytes!,
        fit: _bleedBoxFit,
        width: _PromoMagazineDialogState._pageW,
        height: _PromoMagazineDialogState._pageH,
      );
    } else if (mode == PromoPageBackgroundStyle.seasonalTint) {
      base = ColoredBox(color: effectivePrimary.withValues(alpha: 0.10));
    } else {
      base = const ColoredBox(color: Colors.white);
    }
    if (contentBg == null) return base;
    return Stack(
      fit: StackFit.expand,
      children: [base, contentBg],
    );
  }

  /// «خلفية منطقة الأصناف»: colour, then the image (fit / tile / opacity).
  Widget _contentBgFill(PromoPageFrame f) {
    final image = f.contentBgImage;
    Widget? picture;
    if (image != null) {
      picture = f.contentBgFit == PromoContentBgFit.tile
          ? Image.memory(
              image,
              repeat: ImageRepeat.repeat,
              fit: BoxFit.none,
              alignment: Alignment.topLeft,
              gaplessPlayback: true,
            )
          : Image.memory(
              image,
              fit: switch (f.contentBgFit) {
                PromoContentBgFit.contain => BoxFit.contain,
                PromoContentBgFit.fill => BoxFit.fill,
                _ => BoxFit.cover,
              },
              gaplessPlayback: true,
              filterQuality: FilterQuality.high,
            );
      if (f.contentBgOpacity < 1) {
        picture = Opacity(opacity: f.contentBgOpacity, child: picture);
      }
    }
    return ClipRect(
      key: const ValueKey('content-area-bg'),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (f.contentBgColor != null) ColoredBox(color: f.contentBgColor!),
          if (picture != null) picture,
        ],
      ),
    );
  }

  /// The middle band: empty clicks select «خلفية منطقة الأصناف»; the tree
  /// shape never changes so cards keep their state.
  Widget _contentArea(Widget content) {
    final select = frameEditing ? onContentBgSelect : null;
    final designs = pageOverride?.frame?.designLayers ?? const [];
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: select == null
              ? const SizedBox.shrink()
              : _ContentBgTapCatcher(designs: designs, onSelect: select),
        ),
        content,
        if (frameEditing && contentBgSelected)
          const Positioned.fill(
            child: IgnorePointer(child: _ContentBgHighlight()),
          ),
      ],
    );
  }

  /// Every card has a stored box: cards are drawn on the page canvas.
  bool get _absoluteCards =>
      products.isNotEmpty &&
      products.every((p) => itemOverrides[p.id]?.hasRect ?? false);

  Widget _buildProductGrid() {
    // Stored boxes: the cards are drawn by [_cardCanvas] on the page stack.
    if (_absoluteCards) return const SizedBox.expand();
    if (model.halfHero) {
      return _uniformGrid(
        products,
        cols: 3,
        rows: 2,
        compact: true,
        allowHeroSpan: false,
      );
    }
    final freeform = pageOverride?.freeform ?? false;
    if (_layout.isBento || freeform) {
      return _BentoGrid(
        products: products,
        cols: (pageOverride?.bentoCols ?? _layout.cols).clamp(1, 6),
        centerHero: pageOverride?.centerHero ?? false,
        freeform: freeform,
        gap: _gap,
        itemOverrides: itemOverrides,
        editable: showSelection,
        snap: snapFree,
        isSelected: (id) =>
            selectedProductId == id || selectedIds.contains(id),
        cardBuilder: (product, {required large, required compact}) =>
            _productCard(
          product,
          compact: compact,
          enlarged: large,
          allowImagePan: !freeform,
        ),
        onSwap: onSwap,
        onSpan: onSpan,
        onFreeMove: onFreeMove,
        onGestureEnd: onCardGestureEnd,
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
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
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
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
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
              child: _alignedRow(
                [
                  for (var col = 0; col < 3; col++)
                    if (row * 3 + col < tail.length)
                      (span: 1, child: _tailCard(tail, row * 3 + col)),
                ],
                cols: 3,
                gap: _gap,
                align: _lastRowAlign,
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
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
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
              child: _alignedRow(
                [
                  for (var col = 0; col < 3; col++)
                    if (row * 3 + col < tail.length)
                      (span: 1, child: _tailCard(tail, row * 3 + col)),
                ],
                cols: 3,
                gap: _gap,
                align: _lastRowAlign,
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
    return _alignedRow(
      [
        for (final cell in cells)
          (
            span: cell.flex,
            child: _productCard(
              cell.product,
              compact: compact && cell.flex == 1,
              enlarged: enlarged || cell.flex > 1,
            ),
          ),
      ],
      cols: cols,
      gap: _gap,
      align: _lastRowAlign,
    );
  }

  PromoRowAlign get _lastRowAlign =>
      pageOverride?.frame?.lastRowAlign ?? PromoRowAlign.center;

  /// One grid row: every cell has the full-row column width; an incomplete
  /// row is placed by [align] («محاذاة الصف الأخير»).
  Widget _alignedRow(
    List<({int span, Widget child})> cells, {
    required int cols,
    required double gap,
    required PromoRowAlign align,
  }) {
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth;
        if (!w.isFinite || w <= 0 || cols <= 0) {
          return const SizedBox.shrink();
        }
        // A hair under the exact width so float rounding never overflows.
        final cellW = math.max(0.0, (w - (cols - 1) * gap) / cols - 0.01);
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisAlignment: switch (align) {
            PromoRowAlign.start => MainAxisAlignment.start,
            PromoRowAlign.center => MainAxisAlignment.center,
            PromoRowAlign.end => MainAxisAlignment.end,
          },
          children: [
            for (var i = 0; i < cells.length; i++) ...[
              if (i > 0) SizedBox(width: gap),
              SizedBox(
                width: cells[i].span * cellW + (cells[i].span - 1) * gap,
                child: cells[i].child,
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _productCard(
    Product product, {
    required bool compact,
    required bool enlarged,
    bool allowImagePan = true,
    double textScale = 1,
    PromoCardSurface? surface,
  }) {
    surface ??= pageOverride?.frame?.cardSurface;
    final merged = mergedByPrimary[product.id];
    final item = itemOverrides[product.id];
    final selected = showSelection &&
        (selectedIds.contains(product.id) ||
            selectedProductId == product.id ||
            (merged?.any((entry) =>
                    selectedIds.contains(entry.id) ||
                    entry.id == selectedProductId) ??
                false));
    final single = selected && selectedIds.length <= 1;
    return _positionedCard(
      product.id,
      item,
      movable: single && !swapMode && allowImagePan,
      child: _plainOrEditableCard(
        product,
        merged: merged,
        item: item,
        selected: selected,
        single: single,
        compact: compact,
        enlarged: enlarged,
        allowImagePan: allowImagePan,
        textScale: textScale,
        surface: surface,
      ),
    );
  }

  Widget _plainOrEditableCard(
    Product product, {
    required List<Product>? merged,
    required PromoItemOverride? item,
    required bool selected,
    required bool single,
    required bool compact,
    required bool enlarged,
    required bool allowImagePan,
    required double textScale,
    required PromoCardSurface? surface,
  }) {
    final imagePan = single && allowImagePan ? onImagePan : null;
    final priceDrag = single ? onPriceDrag : null;
    final weightDrag = single ? onWeightDrag : null;
    if (imagePan != null || priceDrag != null || weightDrag != null) {
      return LayoutBuilder(
        builder: (context, box) => _cardWidget(
          product,
          merged: merged,
          item: item,
          selected: selected,
          compact: compact,
          enlarged: enlarged,
          textScale: textScale,
          surface: surface,
          onPanUpdate: imagePan == null ||
                  !box.maxWidth.isFinite ||
                  !box.maxHeight.isFinite
              ? null
              : (d) => imagePan(
                    product.id,
                    Offset(
                      d.delta.dx / box.maxWidth,
                      d.delta.dy / (box.maxHeight * 0.78),
                    ),
                  ),
          onPanEnd: imagePan == null ? null : (_) => onCardGestureEnd?.call(),
          onPriceDrag:
              priceDrag == null ? null : (delta) => priceDrag(product.id, delta),
          onWeightDrag: weightDrag == null
              ? null
              : (delta) => weightDrag(product.id, delta),
        ),
      );
    }
    return _cardWidget(
      product,
      merged: merged,
      item: item,
      selected: selected,
      compact: compact,
      enlarged: enlarged,
      textScale: textScale,
      surface: surface,
    );
  }

  Widget _cardWidget(
    Product product, {
    required List<Product>? merged,
    required PromoItemOverride? item,
    required bool selected,
    required bool compact,
    required bool enlarged,
    double textScale = 1,
    PromoCardSurface? surface,
    GestureDragUpdateCallback? onPanUpdate,
    GestureDragEndCallback? onPanEnd,
    ValueChanged<Offset>? onPriceDrag,
    ValueChanged<Offset>? onWeightDrag,
    ValueNotifier<Offset>? imagePanLive,
  }) {
    return _FlyerProductCard(
      onPanUpdate: onPanUpdate,
      onPanEnd: onPanEnd,
      imagePanLive: imagePanLive,
      onPriceDrag: onPriceDrag,
      onWeightDrag: onWeightDrag,
      weightDefaults: _weightDefaults,
      onPriceDragEnd: onCardGestureEnd,
      product: product,
      compact: compact && !enlarged,
      itemOverride: item,
      mergedProducts: merged ?? const [],
      variantOverrides: itemOverrides,
      imageScale: _imageScale,
      nameFontSize:
          (enlarged ? _nameFontSize + 2 : _nameFontSize) * textScale,
      priceBadgeScale: _badgeScale * textScale,
      surface: surface,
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
              if (pageLabel case final label?)
                Positioned(
                  top: 20,
                  left: 24,
                  child: Text(
                    label,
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
                  if (pageLabel case final label?) ...[
                    const SizedBox(width: 10),
                    Text(
                      label,
                      style: TextStyle(
                        color: Colors.white.withValues(alpha: 0.9),
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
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
    super.key,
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

/// Inspector text box with its own persistent controller. Key it by the
/// edited card / layer id: a new id builds a fresh, pre-filled controller.
/// [text] only re-syncs (undo, redo) while the field is not being typed in.
class _StudioTextField extends StatefulWidget {
  const _StudioTextField({
    super.key,
    required this.text,
    required this.onChanged,
    this.fieldKey,
    this.focusNode,
    this.hintText,
    this.labelText,
    this.maxLines = 2,
    this.prefixIcon,
  });

  final String text;
  final ValueChanged<String> onChanged;
  final Key? fieldKey;
  final FocusNode? focusNode;
  final String? hintText;
  final String? labelText;
  final int maxLines;
  final Widget? prefixIcon;

  @override
  State<_StudioTextField> createState() => _StudioTextFieldState();
}

class _StudioTextFieldState extends State<_StudioTextField> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.text);
  FocusNode? _ownFocus;

  FocusNode get _focus => widget.focusNode ?? (_ownFocus ??= FocusNode());

  @override
  void didUpdateWidget(covariant _StudioTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text &&
        widget.text != _controller.text &&
        !_focus.hasFocus) {
      _controller.value = TextEditingValue(
        text: widget.text,
        selection: TextSelection.collapsed(offset: widget.text.length),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _ownFocus?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      key: widget.fieldKey,
      controller: _controller,
      focusNode: _focus,
      minLines: 1,
      maxLines: widget.maxLines,
      decoration: InputDecoration(
        hintText: widget.hintText,
        labelText: widget.labelText,
        isDense: true,
        border: const OutlineInputBorder(),
        prefixIcon: widget.prefixIcon,
        suffixIcon: IconButton(
          tooltip: 'مسح النص',
          visualDensity: VisualDensity.compact,
          icon: const Icon(Icons.backspace_outlined, size: 16),
          onPressed: () {
            _controller.clear();
            widget.onChanged('');
            _focus.requestFocus();
          },
        ),
      ),
      onChanged: widget.onChanged,
    );
  }
}
