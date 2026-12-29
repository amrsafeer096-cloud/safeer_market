import 'dart:typed_data';

import '../../../home/domain/entities/product.dart';
import '../../data/promo_brand_ad_models.dart';
import '../../data/promo_free_layers.dart';
import '../../data/promo_magazine_studio_models.dart';
import 'promotional_magazine_generator.dart';

/// One shelf label resolved from a magazine card, a split member, or a
/// supplier-poster price stamp.
class MagazineShelfLabel {
  const MagazineShelfLabel({
    required this.id,
    required this.pageNumber,
    required this.pageName,
    required this.title,
    required this.offer,
    required this.oldPrice,
    required this.baseOffer,
    required this.baseOld,
    required this.barcode,
    required this.imageUrls,
    required this.imageBytes,
    required this.weightLabel,
    required this.weightUnit,
    required this.rounding,
    required this.weighted,
  });

  final String id;
  final int pageNumber;
  final String pageName;
  final String title;

  /// Prices already shown on the magazine card or poster stamp.
  final double offer;
  final double? oldPrice;
  final double baseOffer;
  final double? baseOld;
  final String barcode;
  final List<String> imageUrls;
  final List<Uint8List> imageBytes;
  final String? weightLabel;
  final PromoWeightUnit? weightUnit;
  final PromoPriceRounding rounding;
  final bool weighted;
}

/// Parsed magazine snapshot. [keepMerged] false expands merged cards.
class MagazineShelfSource {
  const MagazineShelfSource({
    required this.products,
    required this.orderedIds,
    required this.excludedIds,
    required this.mergeGroups,
    required this.overrides,
    required this.progPageOf,
    required this.progSub,
    required this.pageNames,
    required this.extraPages,
    required this.manualPages,
    required this.layers,
    required this.posterPages,
    required this.pageWeightHidden,
    required this.page1Layout,
    required this.itemsPerPage,
    required this.separateCategories,
    required this.flatOrder,
    required this.imageByBarcode,
  });

  final Map<String, Product> products;
  final List<String> orderedIds;
  final Set<String> excludedIds;
  final List<List<String>> mergeGroups;
  final Map<String, PromoItemOverride> overrides;
  final Map<String, int> progPageOf;
  final Map<String, int> progSub;
  final Map<int, String> pageNames;
  final List<MagazineShelfPageSeed> extraPages;
  final Map<String, ({int pageIndex, int? programPage, int subPage})> manualPages;
  final Map<int, List<PromoFreeLayer>> layers;
  final Set<int> posterPages;
  final Set<int> pageWeightHidden;
  final String page1Layout;
  final int itemsPerPage;
  final bool separateCategories;
  final bool flatOrder;

  /// Host barcode → app photo, used when the product row has no image URL.
  final Map<String, String> imageByBarcode;
}

class MagazineShelfPageSeed {
  const MagazineShelfPageSeed({
    required this.ids,
    required this.blank,
    required this.cover,
    this.label,
    this.programPage,
    this.subPage = 0,
  });

  final List<String> ids;
  final bool blank;
  final bool cover;
  final String? label;
  final int? programPage;
  final int subPage;
}

/// Reads `state_json` (`host` + `studio`) without changing it.
MagazineShelfSource magazineShelfSourceFromState(Map<String, dynamic> state) {
  final studio = state['studio'] is Map
      ? Map<String, dynamic>.from(state['studio'] as Map)
      : state;
  final host = state['host'] is Map
      ? Map<String, dynamic>.from(state['host'] as Map)
      : const <String, dynamic>{};

  final products = <String, Product>{};
  void addProducts(Object? raw) {
    if (raw is! List) return;
    for (final item in raw) {
      final product = _product(item);
      if (product != null) products[product.id] = product;
    }
  }

  addProducts(host['products']);
  addProducts(studio['products']);

  final ordered = <String>[
    for (final id in (studio['orderedProductIds'] as List? ?? const []))
      if ('$id'.trim().isNotEmpty) '$id'.trim(),
  ];
  if (ordered.isEmpty) {
    ordered.addAll(products.keys.where((id) => !_isManual(id, studio)));
  }

  final overrides = <String, PromoItemOverride>{};
  final rawOverrides = studio['itemOverrides'];
  if (rawOverrides is Map) {
    for (final e in rawOverrides.entries) {
      if (e.value is Map) {
        overrides['${e.key}'] = PromoItemOverride.fromJson(
          Map<String, dynamic>.from(e.value as Map),
        );
      }
    }
  }

  final pageNames = _programPageNames(host);

  final layers = <int, List<PromoFreeLayer>>{};
  final rawLayers = studio['pageLayers'];
  if (rawLayers is Map) {
    for (final e in rawLayers.entries) {
      final page = int.tryParse('${e.key}');
      if (page == null || e.value is! List) continue;
      layers[page] = [
        for (final raw in e.value as List)
          if (raw is Map)
            if (PromoFreeLayer.fromJson(Map<String, dynamic>.from(raw))
                case final layer?)
              layer,
      ];
    }
  }

  final posterPages = <int>{};
  final rawBrand = studio['brandPages'];
  if (rawBrand is Map) {
    for (final e in rawBrand.entries) {
      final page = int.tryParse('${e.key}');
      if (page == null || e.value is! Map) continue;
      final config = PromoBrandPageConfig.fromJson(
        Map<String, dynamic>.from(e.value as Map),
      );
      if (config.layout == PromoBrandPageLayout.fullBrand) {
        posterPages.add(page);
      }
    }
  }

  final weightHidden = <int>{};
  final rawPages = studio['pageOverrides'];
  if (rawPages is Map) {
    for (final e in rawPages.entries) {
      final page = int.tryParse('${e.key}');
      if (page == null || e.value is! Map) continue;
      if ((e.value as Map)['showWeights'] == false) weightHidden.add(page);
    }
  }

  final manuals = <String, ({int pageIndex, int? programPage, int subPage})>{};
  final rawManual = studio['manualPages'];
  if (rawManual is Map) {
    for (final e in rawManual.entries) {
      if (e.value is! Map) continue;
      final map = e.value as Map;
      final page = int.tryParse('${map['pageIndex'] ?? ''}');
      if (page == null) continue;
      manuals['${e.key}'] = (
        pageIndex: page,
        programPage: int.tryParse('${map['programPage'] ?? ''}'),
        subPage: int.tryParse('${map['subPage'] ?? ''}') ?? 0,
      );
    }
  }

  return MagazineShelfSource(
    products: products,
    orderedIds: ordered,
    excludedIds: {
      for (final id in (studio['excludedIds'] as List? ?? const [])) '$id',
    },
    mergeGroups: [
      for (final group in (studio['mergeGroups'] as List? ?? const []))
        if (group is List)
          [for (final id in group) '$id'],
    ],
    overrides: overrides,
    progPageOf: _intMap(studio['progPageOf']).isNotEmpty
        ? _intMap(studio['progPageOf'])
        : (_intMap(host['programPageOf']).isNotEmpty
            ? _intMap(host['programPageOf'])
            : _programPageOf(host)),
    progSub: _intMap(studio['progSub']),
    pageNames: pageNames,
    extraPages: [
      for (final raw in (studio['extraPages'] as List? ?? const []))
        if (_pageSeed(raw) case final page?) page,
    ],
    manualPages: manuals,
    layers: layers,
    posterPages: posterPages,
    pageWeightHidden: weightHidden,
    page1Layout: '${studio['page1Layout'] ?? 'fullCover'}',
    itemsPerPage: int.tryParse('${studio['itemsPerPage'] ?? 16}') ?? 16,
    separateCategories: studio['separateCategoriesByPage'] == true,
    flatOrder: studio['flatOrder'] == true,
    imageByBarcode: {
      for (final e in (host['imageUrls'] is Map
              ? Map<String, dynamic>.from(host['imageUrls'] as Map)
              : const <String, dynamic>{})
          .entries)
        if ('${e.value}'.trim().isNotEmpty) e.key: '${e.value}'.trim(),
    },
  );
}

/// Magazine cards → shelf labels. Cover and empty pages are skipped.
List<MagazineShelfLabel> magazineShelfLabels(
  MagazineShelfSource source, {
  required bool keepMerged,
}) {
  final pages = _pagesOf(source);
  final claimed = <String>{
    for (final layers in source.layers.values)
      for (final layer in layers)
        if (layer.kind == PromoLayerKind.price &&
            (layer.linkedProductId ?? '').isNotEmpty)
          layer.linkedProductId!,
  };
  final transferred = <String, int>{
    for (final e in source.layers.entries)
      for (final layer in e.value)
        if (layer.transferred && (layer.linkedProductId ?? '').isNotEmpty)
          layer.linkedProductId!: e.key,
  };

  final out = <MagazineShelfLabel>[];
  final stamped = <String>{};
  for (var i = 0; i < pages.length; i++) {
    final page = pages[i];
    if (page.cover) continue;
    final pageNumber = i + 1;
    final pageName = _pageName(source, page, pageNumber);
    final before = out.length;

    for (final layer in source.layers[i] ?? const <PromoFreeLayer>[]) {
      if (layer.kind != PromoLayerKind.price) continue;
      final id = layer.linkedProductId?.trim() ?? '';
      final product = source.products[id];
      if (product == null) continue;
      stamped.add(id);
      out.add(_stampLabel(
        source,
        product,
        layer,
        pageNumber: pageNumber,
        pageName: pageName,
      ));
    }

    for (final e in transferred.entries) {
      if (e.value != i || stamped.contains(e.key)) continue;
      final product = source.products[e.key];
      if (product == null || source.excludedIds.contains(e.key)) continue;
      stamped.add(e.key);
      out.add(_cardLabel(
        source,
        product,
        [product],
        pageIndex: i,
        pageNumber: pageNumber,
        pageName: pageName,
      ));
    }

    for (final primary in _slots(source, page)) {
      final members = _members(source, primary.id);
      if (members.isEmpty) continue;
      final manual = members.every((m) => _isManualProduct(source, m));
      if (source.posterPages.contains(i) && !manual) continue;
      if (members.every((m) => claimed.contains(m.id))) continue;
      if (members.every((m) {
        final to = transferred[m.id];
        return to != null && to != i;
      })) {
        continue;
      }
      if (keepMerged || members.length == 1) {
        out.add(_cardLabel(
          source,
          primary,
          members,
          pageIndex: i,
          pageNumber: pageNumber,
          pageName: pageName,
        ));
      } else {
        for (final member in members) {
          if (claimed.contains(member.id)) continue;
          out.add(_cardLabel(
            source,
            member,
            [member],
            pageIndex: i,
            pageNumber: pageNumber,
            pageName: pageName,
            split: true,
          ));
        }
      }
    }

    if (out.length == before && page.blank) continue;
  }
  return out;
}

List<_BuiltPage> _pagesOf(MagazineShelfSource source) {
  final manuals = [
    for (final id in source.manualPages.keys)
      if (source.products[id] != null && !source.excludedIds.contains(id))
        source.products[id]!,
  ];
  final visible = <Product>[
    for (final id in source.orderedIds)
      if (source.products[id] != null &&
          !source.excludedIds.contains(id) &&
          !_secondary(source, id) &&
          !_isManualProduct(source, source.products[id]!))
        source.products[id]!,
  ];

  final pages = <_BuiltPage>[];
  if (source.progPageOf.isNotEmpty) {
    if (source.page1Layout == 'fullCover') {
      pages.add(const _BuiltPage.cover());
    }
    pages.addAll(_programPages(source, visible));
  } else if (visible.isNotEmpty) {
    pages.addAll(_loosePages(source, visible));
  } else if (manuals.isNotEmpty) {
    if (source.page1Layout == 'fullCover') pages.add(const _BuiltPage.cover());
    pages.add(const _BuiltPage(ids: []));
  }
  pages.addAll([
    for (final extra in source.extraPages)
      _BuiltPage(
        ids: extra.ids,
        blank: extra.blank,
        cover: extra.cover,
        label: extra.label,
        programPage: extra.programPage,
        subPage: extra.subPage,
      ),
  ]);

  for (final product in manuals) {
    final bind = source.manualPages[product.id];
    if (bind == null) continue;
    var index = -1;
    if (bind.programPage != null) {
      index = pages.indexWhere((p) =>
          !p.cover &&
          p.programPage == bind.programPage &&
          p.subPage == bind.subPage);
    }
    if (index < 0 &&
        bind.pageIndex >= 0 &&
        bind.pageIndex < pages.length &&
        !pages[bind.pageIndex].cover) {
      index = bind.pageIndex;
    }
    if (index < 0) continue;
    if (!pages[index].ids.contains(product.id)) {
      pages[index] = pages[index].add(product.id);
    }
  }
  return pages;
}

List<_BuiltPage> _programPages(MagazineShelfSource source, List<Product> items) {
  var last = 1;
  for (final page in source.progPageOf.values) {
    if (page > last) last = page;
  }
  for (final page in source.pageNames.keys) {
    if (page > last) last = page;
  }
  final byPage = <int, Map<int, List<String>>>{};
  for (final p in items) {
    final page = source.progPageOf[p.id] ?? 1;
    ((byPage[page] ??= {})[source.progSub[p.id] ?? 0] ??= []).add(p.id);
  }
  final out = <_BuiltPage>[];
  for (var page = 1; page <= last; page++) {
    final subs = byPage[page];
    if (subs == null || subs.isEmpty) {
      out.add(_BuiltPage(
        ids: const [],
        blank: true,
        label: 'صفحة $page',
        programPage: page,
      ));
      continue;
    }
    final keys = subs.keys.toList()..sort();
    for (final sub in keys) {
      out.add(_BuiltPage(
        ids: subs[sub]!,
        programPage: page,
        subPage: sub,
      ));
    }
  }
  return out;
}

List<_BuiltPage> _loosePages(MagazineShelfSource source, List<Product> items) {
  final pages = <_BuiltPage>[];
  var remaining = items;
  switch (source.page1Layout) {
    case 'fullCover':
      pages.add(const _BuiltPage.cover());
    case 'halfCover':
      final take = items.length < 6 ? items.length : 6;
      pages.add(_BuiltPage(ids: [for (final p in items.take(take)) p.id]));
      remaining = items.sublist(take);
    default:
      break;
  }
  final per = source.itemsPerPage < 1 ? 16 : source.itemsPerPage;
  if (source.separateCategories && !source.flatOrder) {
    final groups = <String, List<Product>>{};
    final order = <String>[];
    for (final p in remaining) {
      final key = (p.category ?? '').trim().isEmpty ? 'أخرى' : p.category!.trim();
      if (!groups.containsKey(key)) order.add(key);
      (groups[key] ??= []).add(p);
    }
    for (final key in order) {
      final group = groups[key]!;
      for (var i = 0; i < group.length; i += per) {
        final end = i + per > group.length ? group.length : i + per;
        pages.add(_BuiltPage(
          ids: [for (final p in group.sublist(i, end)) p.id],
          label: key,
        ));
      }
    }
    return pages;
  }
  for (var i = 0; i < remaining.length; i += per) {
    final end = i + per > remaining.length ? remaining.length : i + per;
    pages.add(_BuiltPage(
      ids: [for (final p in remaining.sublist(i, end)) p.id],
    ));
  }
  return pages;
}

List<Product> _slots(MagazineShelfSource source, _BuiltPage page) => [
      for (final id in page.ids)
        if (source.products[id] != null &&
            !source.excludedIds.contains(id) &&
            !_secondary(source, id))
          source.products[id]!,
    ];

List<Product> _members(MagazineShelfSource source, String primary) {
  final group = _groupOf(source, primary);
  return [
    for (final id in group ?? [primary])
      if (source.products[id] != null && !source.excludedIds.contains(id))
        source.products[id]!,
  ];
}

List<String>? _groupOf(MagazineShelfSource source, String id) {
  for (final group in source.mergeGroups) {
    if (group.contains(id) && group.length >= 2) return group;
  }
  return null;
}

bool _secondary(MagazineShelfSource source, String id) {
  final group = _groupOf(source, id);
  return group != null && group.first != id;
}

MagazineShelfLabel _cardLabel(
  MagazineShelfSource source,
  Product primary,
  List<Product> members, {
  required int pageIndex,
  required int pageNumber,
  required String pageName,
  bool split = false,
}) {
  final override = source.overrides[primary.id];
  final prices = _prices(primary, override);
  final merged = !split && members.length > 1;
  final customTitle = override?.displayName?.trim() ?? '';
  final title = customTitle.isNotEmpty
      ? customTitle
      : merged
          ? mergedMagazineTitle([for (final m in members) m.name])
          : primary.name;
  final images = _images(source, primary, members, override, split: split);
  final barcode = _barcode(primary, members, merged: merged);
  return MagazineShelfLabel(
    id: merged ? 'mag:$pageNumber:${primary.id}' : 'mag:$pageNumber:${primary.id}${split ? ':split' : ''}',
    pageNumber: pageNumber,
    pageName: pageName,
    title: title,
    offer: prices.offer,
    oldPrice: override?.hideOldPrice == true ? null : prices.list,
    baseOffer: _baseOffer(primary, override),
    baseOld: override?.baseOriginalPrice ?? _listPrice(primary),
    barcode: barcode,
    imageUrls: images.urls,
    imageBytes: images.bytes,
    weightLabel: _weightLabel(source, pageIndex, primary, override),
    weightUnit: override?.weightDisplayUnit,
    rounding: override?.weightPriceRounding ?? PromoPriceRounding.none,
    weighted: override?.weightDisplayUnit != null || primary.isWeightBased,
  );
}

MagazineShelfLabel _stampLabel(
  MagazineShelfSource source,
  Product product,
  PromoFreeLayer layer, {
  required int pageNumber,
  required String pageName,
}) {
  final override = source.overrides[product.id];
  final card = _prices(product, override);
  final offer = layer.price ?? card.offer;
  final old = layer.oldPrice ??
      (override?.hideOldPrice == true ? null : card.list);
  final images = _images(source, product, [product], override, split: false);
  return MagazineShelfLabel(
    id: 'poster:$pageNumber:${layer.id}',
    pageNumber: pageNumber,
    pageName: pageName,
    title: (override?.displayName?.trim().isNotEmpty ?? false)
        ? override!.displayName!.trim()
        : product.name,
    offer: offer,
    oldPrice: old != null && old > offer + 0.009 ? old : null,
    baseOffer: offer,
    baseOld: old,
    barcode: product.barcode?.trim() ?? '',
    imageUrls: images.urls,
    imageBytes: images.bytes,
    weightLabel: _weightLabel(source, pageNumber - 1, product, override),
    weightUnit: null,
    rounding: PromoPriceRounding.none,
    weighted: product.isWeightBased,
  );
}

({List<String> urls, List<Uint8List> bytes}) _images(
  MagazineShelfSource source,
  Product primary,
  List<Product> members,
  PromoItemOverride? override, {
  required bool split,
}) {
  if (!split) {
    final custom = override?.cardImages ?? const <Uint8List>[];
    if (custom.isNotEmpty) return (urls: const [], bytes: custom);
    final linked = override?.imageUrl?.trim() ?? '';
    if (linked.isNotEmpty) return (urls: [linked], bytes: const []);
  }
  final hidden = override?.hiddenVariantIds ?? const <String>[];
  var shown = [
    for (final m in members)
      if (split || !hidden.contains(m.id)) m,
  ];
  if (shown.isEmpty && members.isNotEmpty) shown = [members.first];
  return (
    urls: [
      for (final m in shown)
        if (_photoUrl(source, m) case final url?) url,
    ],
    bytes: const [],
  );
}

String? _photoUrl(MagazineShelfSource source, Product product) {
  if (product.hasValidImageUrl) return product.imageUrl!.trim();
  final barcode = product.barcode?.trim() ?? '';
  final mapped = barcode.isEmpty ? null : source.imageByBarcode[barcode];
  if (mapped != null && mapped.trim().isNotEmpty) return mapped.trim();
  return null;
}

String _barcode(Product primary, List<Product> members, {required bool merged}) {
  final code = primary.barcode?.trim() ?? '';
  if (!merged || members.length < 2) return code;
  final extra = members.length - 1;
  return code.isEmpty ? '(+$extra)' : '$code (+$extra)';
}

String? _weightLabel(
  MagazineShelfSource source,
  int pageIndex,
  Product product,
  PromoItemOverride? override,
) {
  if (override?.hideWeightPill == true) return null;
  final pageHidden = source.pageWeightHidden.contains(pageIndex);
  final visible = override?.showWeightBadge ?? !pageHidden;
  if (!visible) return null;
  final unit = override?.weightDisplayUnit;
  if (unit != null) return unit.label;
  final custom = override?.weightText?.trim() ?? '';
  if (custom.isNotEmpty) return custom;
  return _packLabel(product);
}

String? _packLabel(Product product) {
  if (product.isWeightBased) return '1 كجم';
  if (product.effectivePieces > 1) return '${product.effectivePieces} قطعة';
  final grams = RegExp(r'(\d+)\s*(g|gm|جم|جرام)', caseSensitive: false)
      .firstMatch(product.name);
  if (grams != null) return '${grams.group(1)} جم';
  final kilos =
      RegExp(r'(\d+(?:[.,]\d+)?)\s*(kg|كجم|كيلو)', caseSensitive: false)
          .firstMatch(product.name);
  if (kilos != null) return '${kilos.group(1)} كجم';
  final unit = product.unit.trim();
  if (unit.contains('علبة') || unit.contains('كرتون')) return unit;
  if (unit == Product.defaultUnit || unit == 'قطعة') return 'قطعة';
  if (unit.isNotEmpty) return unit;
  return null;
}

({double offer, double? list}) _prices(Product product, PromoItemOverride? o) {
  final offer = _offerPrice(product);
  final list = _listPrice(product);
  final unit = o?.weightDisplayUnit;
  if (o == null || unit == null) return (offer: offer, list: list);
  final baseList = o.baseOriginalPrice ?? list;
  return (
    offer: promoWeightPrice(o.baseOfferPrice ?? offer, unit, o.weightPriceRounding),
    list: baseList == null
        ? null
        : promoWeightPrice(baseList, unit, o.weightPriceRounding),
  );
}

double _baseOffer(Product product, PromoItemOverride? o) =>
    o?.baseOfferPrice ?? _offerPrice(product);

double _offerPrice(Product product) {
  final discount = product.discountPrice;
  if (discount != null && discount > 0 && discount < product.price) {
    return discount;
  }
  return product.effectivePrice;
}

double? _listPrice(Product product) {
  final discount = product.discountPrice;
  if (discount != null && discount > 0 && discount < product.price) {
    return product.price;
  }
  return product.oldPrice;
}

String _pageName(MagazineShelfSource source, _BuiltPage page, int pageNumber) {
  final named = page.programPage == null
      ? ''
      : (source.pageNames[page.programPage!] ?? '').trim();
  if (named.isNotEmpty) return named;
  final label = page.label?.trim() ?? '';
  if (label.isNotEmpty) return label;
  if (page.programPage != null) return 'صفحة ${page.programPage}';
  return 'صفحة $pageNumber';
}

bool _isManual(String id, Map studio) {
  if (id.startsWith('manual_')) return true;
  final overrides = studio['itemOverrides'];
  if (overrides is Map && overrides[id] is Map) {
    return (overrides[id] as Map)['isManualItem'] == true;
  }
  return false;
}

bool _isManualProduct(MagazineShelfSource source, Product product) {
  if (product.id.startsWith('manual_')) return true;
  return source.overrides[product.id]?.isManualItem == true;
}

Product? _product(Object? raw) {
  if (raw is! Map) return null;
  final id = raw['id']?.toString();
  if (id == null || id.isEmpty) return null;
  double? num_(Object? v) => v == null ? null : double.tryParse('$v');
  return Product(
    id: id,
    name: '${raw['name'] ?? ''}',
    price: num_(raw['price']) ?? 0,
    imageUrl: raw['imageUrl']?.toString(),
    unit: '${raw['unit'] ?? Product.defaultUnit}',
    category: raw['category']?.toString(),
    barcode: raw['barcode']?.toString(),
    discountPrice: num_(raw['discountPrice']),
    pieces: int.tryParse('${raw['pieces'] ?? ''}') ?? 1,
    posItemEan: raw['posItemEan']?.toString(),
    isWeightBased: raw['isWeightBased'] is bool
        ? raw['isWeightBased'] as bool
        : null,
  );
}

/// Magazine program page names, laid out in host program order.
Map<int, String> _programPageNames(Map<String, dynamic> host) {
  final names = <int, String>{};
  final programs = host['programs'];
  if (programs is List) {
    var offset = 0;
    for (final raw in programs) {
      if (raw is! Map) continue;
      final local = _intNames(raw['pageNames']);
      for (final e in local.entries) {
        if (e.value.trim().isNotEmpty) names[offset + e.key] = e.value.trim();
      }
      offset += _programSpan(raw);
    }
  }
  names.addAll(_intNames(host['programPageNames']));
  return names;
}

Map<String, int> _programPageOf(Map<String, dynamic> host) {
  final programs = host['programs'];
  if (programs is! List) return {};
  final pageOf = <String, int>{};
  var offset = 0;
  for (final raw in programs) {
    if (raw is! Map) continue;
    final lines = raw['lines'];
    if (lines is List) {
      for (final line in lines) {
        if (line is! Map) continue;
        final id = '${line['product_id'] ?? line['barcode'] ?? ''}'.trim();
        final page = int.tryParse('${line['page_number'] ?? ''}');
        if (id.isEmpty || page == null || pageOf.containsKey(id)) continue;
        pageOf[id] = offset + page;
      }
    }
    offset += _programSpan(raw);
  }
  return pageOf;
}

int _programSpan(Map raw) {
  var last = int.tryParse('${raw['pageCount'] ?? 1}') ?? 1;
  if (last < 1) last = 1;
  final lines = raw['lines'];
  if (lines is List) {
    for (final line in lines) {
      if (line is! Map) continue;
      final page = int.tryParse('${line['page_number'] ?? ''}');
      if (page != null && page > last) last = page;
    }
  }
  for (final page in [
    ..._intNames(raw['pageNames']).keys,
    ..._intNames(raw['pageNotes']).keys,
  ]) {
    if (page > last) last = page;
  }
  return last;
}

MagazineShelfPageSeed? _pageSeed(Object? raw) {
  if (raw is! Map) return null;
  return MagazineShelfPageSeed(
    ids: [
      for (final id in (raw['ids'] as List? ?? const [])) '$id',
    ],
    blank: raw['blank'] == true,
    cover: raw['cover'] == true,
    label: raw['label']?.toString(),
    programPage: int.tryParse('${raw['programPage'] ?? ''}'),
    subPage: int.tryParse('${raw['subPage'] ?? ''}') ?? 0,
  );
}

Map<int, String> _intNames(Object? raw) {
  if (raw is! Map) return {};
  return {
    for (final e in raw.entries)
      if (int.tryParse('${e.key}') != null) int.parse('${e.key}'): '${e.value}',
  };
}

Map<String, int> _intMap(Object? raw) {
  if (raw is! Map) return {};
  return {
    for (final e in raw.entries)
      if (int.tryParse('${e.value}') != null) '${e.key}': int.parse('${e.value}'),
  };
}

class _BuiltPage {
  const _BuiltPage({
    required this.ids,
    this.blank = false,
    this.cover = false,
    this.label,
    this.programPage,
    this.subPage = 0,
  });

  const _BuiltPage.cover()
      : ids = const [],
        blank = false,
        cover = true,
        label = null,
        programPage = null,
        subPage = 0;

  final List<String> ids;
  final bool blank;
  final bool cover;
  final String? label;
  final int? programPage;
  final int subPage;

  _BuiltPage add(String id) => _BuiltPage(
        ids: [...ids, id],
        blank: false,
        cover: cover,
        label: label,
        programPage: programPage,
        subPage: subPage,
      );
}
