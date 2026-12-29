part of 'promotional_magazine_generator.dart';

/// «حفظ واستكمال مشاريع المجلة»: the studio as JSON and back.
///
/// `state_json` = {version, host, studio, last_active_page_index,
/// pages_index}. `host` is what the programs host needs to rebuild the exact
/// product list without fetching (programs with their lines, photo urls);
/// `studio` is every editable field of [_PromoMagazineDialogState].
/// Images are `…B64` keys, swapped for asset refs by [MagazineAssetCodec].
const _projectStateVersion = 1;

T? _enumByName<T extends Enum>(List<T> values, Object? raw) {
  final name = raw?.toString();
  if (name == null) return null;
  for (final v in values) {
    if (v.name == name) return v;
  }
  return null;
}

double? _jsonDouble(Object? raw) {
  if (raw is num) return raw.isFinite ? raw.toDouble() : null;
  return double.tryParse('${raw ?? ''}');
}

int? _jsonInt(Object? raw) {
  if (raw is num) return raw.toInt();
  return int.tryParse('${raw ?? ''}');
}

DateTime? _jsonDate(Object? raw) =>
    raw == null ? null : DateTime.tryParse('$raw')?.toLocal();

Color? _jsonColor(Object? raw) => raw is num ? Color(raw.toInt()) : null;

Uint8List? _jsonBytes(Object? raw) {
  var s = raw?.toString() ?? '';
  if (s.isEmpty || s.startsWith(MagazineAssetCodec.refPrefix)) return null;
  final comma = s.startsWith('data:') ? s.indexOf(',') : -1;
  if (comma >= 0) s = s.substring(comma + 1);
  try {
    return base64Decode(s);
  } catch (_) {
    return null;
  }
}

Map<String, dynamic> _jsonMap(Object? raw) =>
    raw is Map ? Map<String, dynamic>.from(raw) : <String, dynamic>{};

// ─────────────────────────── products / programs ───────────────────────────

Map<String, dynamic> _productJson(Product p) => {
      'id': p.id,
      'name': p.name,
      'price': p.price,
      if (p.imageUrl != null) 'imageUrl': p.imageUrl,
      'unit': p.unit,
      if (p.description != null) 'description': p.description,
      if (p.categoryId != null) 'categoryId': p.categoryId,
      if (p.category != null) 'category': p.category,
      if (p.subCategory != null) 'subCategory': p.subCategory,
      'stockQuantity': p.stockQuantity,
      if (p.barcode != null) 'barcode': p.barcode,
      if (p.discountPrice != null) 'discountPrice': p.discountPrice,
      if (p.offerStartDate != null)
        'offerStartDate': p.offerStartDate!.toIso8601String(),
      if (p.offerEndDate != null)
        'offerEndDate': p.offerEndDate!.toIso8601String(),
      'isActive': p.isActive,
      'pieces': p.pieces,
      if (p.posItemEan != null) 'posItemEan': p.posItemEan,
      if (p.lastCost != null) 'lastCost': p.lastCost,
      'isWeightBased': p.isWeightBased,
    };

Product? _productFromJson(Object? raw) {
  if (raw is! Map) return null;
  final id = raw['id']?.toString();
  if (id == null || id.isEmpty) return null;
  return Product(
    id: id,
    name: '${raw['name'] ?? ''}',
    price: _jsonDouble(raw['price']) ?? 0,
    imageUrl: raw['imageUrl']?.toString(),
    unit: '${raw['unit'] ?? Product.defaultUnit}',
    description: raw['description']?.toString(),
    categoryId: raw['categoryId']?.toString(),
    category: raw['category']?.toString(),
    subCategory: raw['subCategory']?.toString(),
    stockQuantity:
        _jsonInt(raw['stockQuantity']) ?? Product.defaultStockQuantity,
    barcode: raw['barcode']?.toString(),
    discountPrice: _jsonDouble(raw['discountPrice']),
    offerStartDate: _jsonDate(raw['offerStartDate']),
    offerEndDate: _jsonDate(raw['offerEndDate']),
    isActive: raw['isActive'] != false,
    pieces: _jsonInt(raw['pieces']) ?? 1,
    posItemEan: raw['posItemEan']?.toString(),
    lastCost: _jsonDouble(raw['lastCost']),
    isWeightBased: raw['isWeightBased'] is bool
        ? raw['isWeightBased'] as bool
        : null,
  );
}

/// Same product with refreshed prices (everything else untouched).
Product _productWithPrices(Product p, double price, double? discount) =>
    Product(
      id: p.id,
      name: p.name,
      price: price,
      imageUrl: p.imageUrl,
      unit: p.unit,
      description: p.description,
      categoryId: p.categoryId,
      category: p.category,
      subCategory: p.subCategory,
      stockQuantity: p.stockQuantity,
      barcode: p.barcode,
      discountPrice: discount,
      offerStartDate: p.offerStartDate,
      offerEndDate: p.offerEndDate,
      isActive: p.isActive,
      createdAt: p.createdAt,
      pieces: p.pieces,
      posItemEan: p.posItemEan,
      lastCost: p.lastCost,
      isWeightBased: p.isWeightBased,
    );

Map<String, dynamic> _programJson(MagazineProgramSource p) => {
      'id': p.id,
      'description': p.description,
      if (p.fujitsuPromId != null) 'fujitsuPromId': p.fujitsuPromId,
      'pageCount': p.pageCount,
      'pageNotes': PromoProgramPages.notesToJson(p.pageNotes),
      'pageNames': PromoProgramPages.notesToJson(p.pageNames),
      if (p.startAt != null) 'startAt': p.startAt!.toIso8601String(),
      if (p.endAt != null) 'endAt': p.endAt!.toIso8601String(),
      'lines': [for (final l in p.lines) l.toDraftJson()],
    };

MagazineProgramSource? _programFromJson(Object? raw) {
  if (raw is! Map) return null;
  final id = raw['id']?.toString();
  if (id == null || id.isEmpty) return null;
  return MagazineProgramSource(
    id: id,
    description: '${raw['description'] ?? ''}',
    fujitsuPromId: _jsonInt(raw['fujitsuPromId']),
    pageCount: _jsonInt(raw['pageCount']) ?? 1,
    pageNotes: PromoProgramPages.notesFromJson(raw['pageNotes']),
    pageNames: PromoProgramPages.notesFromJson(raw['pageNames']),
    startAt: _jsonDate(raw['startAt']),
    endAt: _jsonDate(raw['endAt']),
    lines: [
      for (final line in (raw['lines'] as List? ?? const []))
        if (line is Map)
          PromoProgramLine.fromJson(Map<String, dynamic>.from(line)),
    ],
  );
}

/// What the programs host keeps in `state_json.host`.
class _MagazineHostState {
  const _MagazineHostState({
    this.programs = const [],
    this.imageUrls = const {},
    this.products = const [],
    this.initialStart,
    this.initialEnd,
    this.programPageOf = const {},
    this.programPageNotes = const {},
    this.programPageNames = const {},
  });

  factory _MagazineHostState.fromJson(Map<String, dynamic> json) {
    return _MagazineHostState(
      programs: [
        for (final raw in (json['programs'] as List? ?? const []))
          if (_programFromJson(raw) case final p?) p,
      ],
      imageUrls: {
        for (final e in _jsonMap(json['imageUrls']).entries)
          e.key: '${e.value}',
      },
      products: [
        for (final raw in (json['products'] as List? ?? const []))
          if (_productFromJson(raw) case final p?) p,
      ],
      initialStart: _jsonDate(json['initialStart']),
      initialEnd: _jsonDate(json['initialEnd']),
      programPageOf: {
        for (final e in _jsonMap(json['programPageOf']).entries)
          if (_jsonInt(e.value) case final page?) e.key: page,
      },
      programPageNotes:
          PromoProgramPages.notesFromJson(json['programPageNotes']),
      programPageNames:
          PromoProgramPages.notesFromJson(json['programPageNames']),
    );
  }

  final List<MagazineProgramSource> programs;
  final Map<String, String> imageUrls;

  /// Loose products (magazine opened without programs).
  final List<Product> products;
  final DateTime? initialStart;
  final DateTime? initialEnd;
  final Map<String, int> programPageOf;
  final Map<int, String> programPageNotes;
  final Map<int, String> programPageNames;

  Map<String, dynamic> toJson() => {
        'programs': [for (final p in programs) _programJson(p)],
        'imageUrls': imageUrls,
        if (programs.isEmpty)
          'products': [for (final p in products) _productJson(p)],
        if (initialStart != null)
          'initialStart': initialStart!.toIso8601String(),
        if (initialEnd != null) 'initialEnd': initialEnd!.toIso8601String(),
        if (programPageOf.isNotEmpty) 'programPageOf': programPageOf,
        if (programPageNotes.isNotEmpty)
          'programPageNotes': PromoProgramPages.notesToJson(programPageNotes),
        if (programPageNames.isNotEmpty)
          'programPageNames': PromoProgramPages.notesToJson(programPageNames),
      };
}

// ─────────────────────────────── pages ───────────────────────────────

Map<String, dynamic> _pageOverrideJson(PageCustomOverride o) => {
      if (o.headerBytes != null) 'headerB64': base64Encode(o.headerBytes!),
      if (o.headerAspect != null) 'headerAspect': o.headerAspect,
      if (o.footerBytes != null) 'footerB64': base64Encode(o.footerBytes!),
      if (o.footerAspect != null) 'footerAspect': o.footerAspect,
      if (o.sectionTitle != null) 'sectionTitle': o.sectionTitle,
      if (o.categoryId != null) 'categoryId': o.categoryId,
      if (o.layout != null) 'layout': o.layout!.name,
      'sticker': o.sticker.name,
      if (o.sectionPillColor != null)
        'sectionPillColor': o.sectionPillColor!.toARGB32(),
      if (o.imageScale != null) 'imageScale': o.imageScale,
      if (o.nameFontSize != null) 'nameFontSize': o.nameFontSize,
      if (o.priceBadgeScale != null) 'priceBadgeScale': o.priceBadgeScale,
      if (o.gridGap != null) 'gridGap': o.gridGap!.name,
      if (o.priceBadgeStyle != null) 'priceBadgeStyle': o.priceBadgeStyle!.name,
      if (o.bentoCols != null) 'bentoCols': o.bentoCols,
      if (o.centerHero) 'centerHero': true,
      if (o.freeform) 'freeform': true,
      if (o.showWeights != null) 'showWeights': o.showWeights,
      if (o.weightShape != null) 'weightShape': o.weightShape!.name,
      if (o.weightCorner != null) 'weightCorner': o.weightCorner!.name,
      if (o.weightScale != null) 'weightScale': o.weightScale,
      if (o.weightColor != null) 'weightColor': o.weightColor!.toARGB32(),
      if (o.frame != null && !o.frame!.isEmpty) 'frame': o.frame!.toJson(),
    };

PageCustomOverride _pageOverrideFromJson(Map<String, dynamic> j) {
  return PageCustomOverride(
    headerBytes: _jsonBytes(j['headerB64']),
    headerAspect: _jsonDouble(j['headerAspect']),
    footerBytes: _jsonBytes(j['footerB64']),
    footerAspect: _jsonDouble(j['footerAspect']),
    sectionTitle: j['sectionTitle']?.toString(),
    categoryId: j['categoryId']?.toString(),
    layout: _enumByName(PromoFlyerLayout.values, j['layout']),
    sticker: _enumByName(PromoPageSticker.values, j['sticker']) ??
        PromoPageSticker.none,
    sectionPillColor: _jsonColor(j['sectionPillColor']),
    imageScale: _jsonDouble(j['imageScale']),
    nameFontSize: _jsonDouble(j['nameFontSize']),
    priceBadgeScale: _jsonDouble(j['priceBadgeScale']),
    gridGap: _enumByName(PromoGridGap.values, j['gridGap']),
    priceBadgeStyle: j['priceBadgeStyle'] == null
        ? null
        : PromoPriceBadgeStyle.parse(j['priceBadgeStyle']?.toString()),
    bentoCols: _jsonInt(j['bentoCols']),
    centerHero: j['centerHero'] == true,
    freeform: j['freeform'] == true,
    showWeights: j['showWeights'] is bool ? j['showWeights'] as bool : null,
    weightShape: _enumByName(PromoWeightBadgeShape.values, j['weightShape']),
    weightCorner:
        _enumByName(PromoWeightBadgeCorner.values, j['weightCorner']),
    weightScale: _jsonDouble(j['weightScale']),
    weightColor: _jsonColor(j['weightColor']),
    frame: j['frame'] is Map
        ? PromoPageFrame.fromJson(Map<String, dynamic>.from(j['frame'] as Map))
        : null,
  );
}

Map<String, dynamic> _flyerPageJson(_FlyerPageModel p) => {
      if (p.isCover) 'cover': true,
      if (p.isPromoBlank) 'blank': true,
      if (!p.isCover && !p.isPromoBlank)
        'ids': [for (final product in p.products) product.id],
      if (p.halfHero) 'halfHero': true,
      if (p.categoryLabel != null) 'label': p.categoryLabel,
      if (p.programPage != null) 'programPage': p.programPage,
      if (p.subPage != 0) 'subPage': p.subPage,
    };

_FlyerPageModel? _flyerPageFromJson(
  Object? raw,
  Map<String, Product> byId,
) {
  if (raw is! Map) return null;
  if (raw['cover'] == true) return const _FlyerPageModel.cover();
  final label = raw['label']?.toString();
  final programPage = _jsonInt(raw['programPage']);
  if (raw['blank'] == true) {
    return _FlyerPageModel.promoBlank(
      categoryLabel: label,
      programPage: programPage,
    );
  }
  return _FlyerPageModel.products(
    [
      for (final id in (raw['ids'] as List? ?? const []))
        if (byId['$id'] case final p?) p,
    ],
    halfHero: raw['halfHero'] == true,
    categoryLabel: label,
    programPage: programPage,
    subPage: _jsonInt(raw['subPage']) ?? 0,
  );
}

Map<String, dynamic> _intKeyed<T>(
  Map<int, T> map,
  Object? Function(T value) encode,
) =>
    {for (final e in map.entries) '${e.key}': encode(e.value)};

Map<int, T> _intKeyedFrom<T>(
  Object? raw,
  T? Function(Object? value) decode,
) {
  final out = <int, T>{};
  for (final e in _jsonMap(raw).entries) {
    final key = int.tryParse(e.key);
    final value = decode(e.value);
    if (key != null && value != null) out[key] = value;
  }
  return out;
}

// ─────────────────────────────── studio ───────────────────────────────

extension _MagazineProjectState on _PromoMagazineDialogState {
  /// Every editable studio field (see `_captureHistory`, plus page weight
  /// defaults, category header, stamp settings).
  Map<String, dynamic> _studioStateJson() {
    return {
      'theme': _theme.name,
      'themeCustom': _themeCustom.toJson(),
      'style': _style.toJson(),
      'itemsPerPage': _itemsPerPage,
      'page1Layout': _page1Layout.name,
      'showDatesOnCover': _showDatesOnCover,
      'showPageNumberOnCanvas': _showPageNumber,
      'preferDesignedCover': _preferDesignedCover,
      'separateCategoriesByPage': _separateCategoriesByPage,
      'showCategoryHeader': _showCategoryHeader,
      'coverTitle': _coverTitleCtrl.text,
      if (_start != null) 'start': _start!.toIso8601String(),
      if (_end != null) 'end': _end!.toIso8601String(),
      'untilStock': _untilStock,
      'flatOrder': _flatOrder,
      'products': [
        for (final p in _orderedProducts) _productJson(p),
        for (final p in _manualProducts) _productJson(p),
      ],
      'orderedProductIds': [for (final p in _orderedProducts) p.id],
      if (_manualBind.isNotEmpty)
        'manualPages': {
          for (final e in _manualBind.entries) e.key: e.value.toJson(),
        },
      'excludedIds': _excludedIds.toList(),
      'mergeGroups': [for (final g in _mergeGroups) List<String>.from(g)],
      'itemOverrides': {
        for (final e in _itemOverrides.entries) e.key: e.value.toJson(),
      },
      'pageOverrides': _intKeyed(_pageOverrides, _pageOverrideJson),
      'brandPages': _intKeyed(_brandPages, (c) => c.toJson()),
      'extraPages': [for (final p in _extraPages) _flyerPageJson(p)],
      'savedPageKeys': _savedPageKeys.toList(),
      'branding': {
        if (_branding.headerBytes != null)
          'headerB64': base64Encode(_branding.headerBytes!),
        if (_branding.footerBytes != null)
          'footerB64': base64Encode(_branding.footerBytes!),
        if (_branding.coverBytes != null)
          'coverB64': base64Encode(_branding.coverBytes!),
      },
      'pageLayers': _intKeyed(
        _pageLayers,
        (layers) => [for (final l in layers) l.toJson()],
      ),
      'hiddenPages': _hiddenPages.toList(),
      'progPageOf': Map<String, int>.from(_progPageOf),
      'progSub': Map<String, int>.from(_progSub),
      'pageWeightUnit': _pageWeightUnit.name,
      'pageWeightRounding': _pageWeightRounding.name,
      'weightPricingOpen': _weightPricingOpen.toList(),
      'stampStyle': _stampStyle.name,
      'stampScale': _stampScale,
      if (!_stampTag.isDefault) 'stampTagStyle': _stampTag.toJson(),
      'stampAutoRemoveFromSource': _stampTransfer,
      'pageIndex': _pageIndex,
    };
  }

  /// Read-only page summary stored next to the state (for inspection / the
  /// launcher); restore never reads it.
  List<Map<String, dynamic>> _pagesIndexJson() {
    final pages = _pages;
    return [
      for (var i = 0; i < pages.length; i++)
        {
          'page_number': i + 1,
          if (_programPageNameFor(pages, i) case final name?) 'page_name': name,
          if (pages[i].programPage case final page?)
            if (_progSources[page] case final id?)
              'source_program_id': id,
          if (_designerNoteFor(pages, i) case final note?)
            'designer_note': note,
          'is_saved_page': _savedPageKeys.contains(_pageSignature(i)),
          'is_hidden_from_export': _skipsExport(i, pages),
          if (_autoHidden(i, pages)) 'all_items_transferred': true,
          'layout_mode': _pageOverrides[i]?.freeform == true
              ? 'freeform'
              : (_pageOverrides[i]?.layout ?? _style.layout).isBento
                  ? 'bento'
                  : 'grid',
          'grid_preset': (_pageOverrides[i]?.layout ?? _style.layout).name,
          'card_count': pages[i].products.length,
          if (_brandPages[i]?.layout == PromoBrandPageLayout.fullBrand)
            'supplier_page': true,
        },
    ];
  }

  int get _savedPagesCount {
    final pages = _pages;
    var n = 0;
    for (var i = 0; i < pages.length; i++) {
      if (_savedPageKeys.contains(_pageSignature(i))) n++;
    }
    return n;
  }

  /// Applies a saved `studio` block (called from initState, before the first
  /// frame, so nothing is regenerated or reset).
  void _restoreStudioState(Map<String, dynamic> s) {
    _theme = _enumByName(PromoMagazineTheme.values, s['theme']) ?? _theme;
    _themeCustom = PromoThemeCustomization.fromJson(_jsonMap(s['themeCustom']));
    _style = PromoStudioStyleSettings.fromJson(_jsonMap(s['style']));
    _itemsPerPage = _jsonInt(s['itemsPerPage']) ?? _style.layout.capacity;
    _page1Layout =
        _enumByName(PromoMagazinePage1Layout.values, s['page1Layout']) ??
            _page1Layout;
    _showDatesOnCover = s['showDatesOnCover'] != false;
    _showPageNumber = s['showPageNumberOnCanvas'] == true;
    _preferDesignedCover = s['preferDesignedCover'] == true;
    _separateCategoriesByPage = s['separateCategoriesByPage'] == true;
    _showCategoryHeader = s['showCategoryHeader'] == true;
    if (s['coverTitle'] is String) _coverTitleCtrl.text = s['coverTitle'];
    _start = _jsonDate(s['start']);
    _end = _jsonDate(s['end']);
    _untilStock = s['untilStock'] == true || (_start == null && _end == null);
    _flatOrder = s['flatOrder'] == true;

    final byId = <String, Product>{
      for (final p in widget.products) p.id: p,
      for (final raw in (s['products'] as List? ?? const []))
        if (_productFromJson(raw) case final p?) p.id: p,
    };
    final order = [
      for (final id in (s['orderedProductIds'] as List? ?? const []))
        if (byId['$id'] case final p?) p,
    ];
    final seen = {for (final p in order) p.id};
    _orderedProducts = [
      ...order,
      for (final p in widget.products)
        if (!seen.contains(p.id)) p,
    ];

    _excludedIds
      ..clear()
      ..addAll([for (final id in (s['excludedIds'] as List? ?? const [])) '$id']);
    _mergeGroups
      ..clear()
      ..addAll([
        for (final g in (s['mergeGroups'] as List? ?? const []))
          if (g is List && g.length > 1) [for (final id in g) '$id'],
      ]);
    _itemOverrides
      ..clear()
      ..addAll({
        for (final e in _jsonMap(s['itemOverrides']).entries)
          if (e.value is Map)
            e.key: PromoItemOverride.fromJson(
              Map<String, dynamic>.from(e.value as Map),
            ),
      });
    _pageOverrides
      ..clear()
      ..addAll(_intKeyedFrom(
        s['pageOverrides'],
        (v) => v is Map
            ? _pageOverrideFromJson(Map<String, dynamic>.from(v))
            : null,
      ));
    _brandPages
      ..clear()
      ..addAll(_intKeyedFrom(
        s['brandPages'],
        (v) => v is Map
            ? PromoBrandPageConfig.fromJson(Map<String, dynamic>.from(v))
            : null,
      ));
    _extraPages
      ..clear()
      ..addAll([
        for (final raw in (s['extraPages'] as List? ?? const []))
          if (_flyerPageFromJson(raw, byId) case final p?) p,
      ]);
    _savedPageKeys = {
      for (final k in (s['savedPageKeys'] as List? ?? const [])) '$k',
    };
    final branding = _jsonMap(s['branding']);
    _branding = PromoMagazineBranding(
      headerBytes: _jsonBytes(branding['headerB64']),
      footerBytes: _jsonBytes(branding['footerB64']),
      coverBytes: _jsonBytes(branding['coverB64']),
    );
    _pageLayers
      ..clear()
      ..addAll(_intKeyedFrom(
        s['pageLayers'],
        (v) => v is List
            ? [
                for (final raw in v)
                  if (raw is Map)
                    if (PromoFreeLayer.fromJson(Map<String, dynamic>.from(raw))
                        case final layer?)
                      layer,
              ]
            : null,
      ));
    _hiddenPages
      ..clear()
      ..addAll([
        for (final i in (s['hiddenPages'] as List? ?? const []))
          if (_jsonInt(i) case final page?) page,
      ]);
    final progPageOf = {
      for (final e in _jsonMap(s['progPageOf']).entries)
        if (_jsonInt(e.value) case final page?) e.key: page,
    };
    if (progPageOf.isNotEmpty) {
      _progPageOf
        ..clear()
        ..addAll(progPageOf);
    }
    _progSub
      ..clear()
      ..addAll({
        for (final e in _jsonMap(s['progSub']).entries)
          if (_jsonInt(e.value) case final sub?) e.key: sub,
      });
    _pageWeightUnit =
        PromoWeightUnit.tryParse(s['pageWeightUnit']) ?? _pageWeightUnit;
    _pageWeightRounding = PromoPriceRounding.parse(s['pageWeightRounding']);
    _weightPricingOpen
      ..clear()
      ..addAll([
        for (final id in (s['weightPricingOpen'] as List? ?? const [])) '$id',
      ]);
    _stampStyle = s['stampStyle'] == null
        ? _stampStyle
        : PromoPriceBadgeStyle.parse(s['stampStyle']?.toString());
    _stampScale = (_jsonDouble(s['stampScale']) ?? 1).clamp(0.3, 4.0);
    _stampTag = PromoPriceTagStyle.fromJson(s['stampTagStyle']) ??
        PromoPriceTagStyle.none;
    _stampTransfer = s['stampAutoRemoveFromSource'] != false;
    _pageIndex = _jsonInt(s['pageIndex']) ?? 0;
    _manualProducts.clear();
    _manualBind.clear();
    final savedBinds = _jsonMap(s['manualPages']);
    _orderedProducts = [
      for (final p in _orderedProducts)
        if (!(p.id.startsWith('manual_') ||
            (_itemOverrides[p.id]?.isManualItem ?? false)))
          p
        else
          () {
            _manualProducts.add(p);
            return p;
          }(),
    ]..removeWhere((p) =>
        p.id.startsWith('manual_') ||
        (_itemOverrides[p.id]?.isManualItem ?? false));
    for (final raw in (s['products'] as List? ?? const [])) {
      final p = _productFromJson(raw);
      if (p == null) continue;
      final manual = p.id.startsWith('manual_') ||
          (_itemOverrides[p.id]?.isManualItem ?? false);
      if (!manual) continue;
      if (_manualProducts.every((m) => m.id != p.id)) _manualProducts.add(p);
    }
    for (final p in _manualProducts) {
      final bind = _ManualBind.fromJson(savedBinds[p.id]);
      if (bind != null) _manualBind[p.id] = bind;
    }
    _ensureKeys();
    _clampPageIndex();
  }
}
