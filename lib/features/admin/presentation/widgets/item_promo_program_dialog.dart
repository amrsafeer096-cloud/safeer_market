import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../../core/theme/app_palette.dart';
import '../../../catalog/domain/main_categories.dart';
import '../../../home/data/models/product_model.dart';
import '../../../home/domain/entities/product.dart';
import '../../data/products_local_cache.dart';
import '../../data/promo_program_service.dart';
import '../../domain/product_search_filter.dart';
import '../providers/phone_order_providers.dart';
import 'promotional_magazine_generator.dart';

Future<void> showItemPromoProgramDialog(
  BuildContext context, {
  List<Map<String, dynamic>> selectedProducts = const [],
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => ItemPromoProgramDialog(
        selectedProducts: selectedProducts,
      ),
    ),
  );
}

enum PromoOfferRound { none, ending95, ending50, wholePound }

enum _PopoverKind { filter, category }

const _tierPastels = <Color>[
  Color(0xFFF0F9FF),
  Color(0xFFF0FDF4),
  Color(0xFFFAF5FF),
  Color(0xFFFFFBEB),
];

const _programCols = <_Col>[
  _Col('الصنف', flex: 3),
  _Col('البيع'),
  _Col('التكلفة'),
  _Col('العرض', width: 96),
  _Col('%'),
  _Col('الربح'),
  _Col('', width: 40),
];

String _priceCostKey(double price, double? cost) =>
    '${price.toStringAsFixed(2)}|${cost?.toStringAsFixed(2) ?? ''}';

Map<String, Color> _tierColors(List<Product> products) {
  final counts = <String, int>{};
  final order = <String>[];
  for (final product in products) {
    final key = _priceCostKey(product.price, product.lastCost);
    if (!counts.containsKey(key)) order.add(key);
    counts[key] = (counts[key] ?? 0) + 1;
  }
  final colors = <String, Color>{};
  var slot = 0;
  for (final key in order) {
    if ((counts[key] ?? 0) < 2) continue;
    colors[key] = _tierPastels[slot % _tierPastels.length];
    slot++;
  }
  return colors;
}

/// Offer after a percent discount, then optional psychological rounding.
double promoRoundedOffer(
  double retail,
  double discountPercent,
  PromoOfferRound round,
) {
  if (retail <= 0 || discountPercent <= 0 || discountPercent >= 100) return 0;
  final raw = retail * (1 - discountPercent / 100);
  final rounded = switch (round) {
    PromoOfferRound.none => raw,
    PromoOfferRound.ending95 => _roundDownToEnding(raw, 0.95),
    PromoOfferRound.ending50 => _roundDownToEnding(raw, 0.50),
    PromoOfferRound.wholePound => raw.roundToDouble(),
  };
  final price = double.parse(rounded.toStringAsFixed(2));
  if (price <= 0 || price >= retail) {
    final fallback = double.parse((retail - 0.05).toStringAsFixed(2));
    return fallback > 0 ? fallback : 0;
  }
  return price;
}

double _roundDownToEnding(double value, double ending) {
  if (value <= ending) return value;
  final base = value.floorToDouble();
  var candidate = base + ending;
  if (candidate > value + 0.001) candidate = base - 1 + ending;
  return candidate > 0 ? candidate : value;
}

class ItemPromoProgramDialog extends ConsumerStatefulWidget {
  const ItemPromoProgramDialog({
    super.key,
    this.selectedProducts = const [],
  });

  final List<Map<String, dynamic>> selectedProducts;

  @override
  ConsumerState<ItemPromoProgramDialog> createState() =>
      _ItemPromoProgramDialogState();
}

class _ItemPromoProgramDialogState extends ConsumerState<ItemPromoProgramDialog>
    with SingleTickerProviderStateMixin {
  final _service = PromoProgramService();
  final _descCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();
  final _bulkPriceCtrl = TextEditingController();
  final _bulkPctCtrl = TextEditingController();
  final _bulkPriceFocus = FocusNode();
  final _lines = <PromoProgramLine>[];
  final _offerCtrls = <String, TextEditingController>{};
  final _lineFocus = <String, FocusNode>{};
  final _checked = <String>{};

  late final TabController _tabs;
  Timer? _searchDebounce;
  DateTime _startDate = DateTime.now();
  TimeOfDay _startTime = const TimeOfDay(hour: 0, minute: 0);
  DateTime _endDate = DateTime.now().add(const Duration(days: 7));
  TimeOfDay _endTime = const TimeOfDay(hour: 23, minute: 59);

  int? _nextPromId;
  String? _savedProgramId;
  int? _confirmedPromId;
  String _statusLabel = 'غير مستخدم (بانتظار الاعتماد)';
  ProductSearchFilterMode _stock = ProductSearchFilterMode.inStock;
  var _offersOnly = false;
  String _unitFilter = 'الكل';
  String? _categoryId;
  PromoOfferRound _round = PromoOfferRound.none;
  var _headerCollapsed = false;
  OverlayEntry? _popover;
  _PopoverKind? _popoverKind;
  final _filterLink = LayerLink();
  final _categoryLink = LayerLink();
  final Object _popoverGroup = Object();
  bool _busy = false;
  bool _searching = false;
  bool _allowEmptyQuery = false;
  bool _mixedAck = false;
  String? _banner;
  String? _searchNote;
  List<Product> _searchHits = [];
  List<Map<String, dynamic>> _savedPrograms = [];

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    _searchCtrl.addListener(_scheduleSearch);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadMeta();
      _warmCache();
      _importSelected(widget.selectedProducts);
    });
  }

  @override
  void dispose() {
    _closePopover();
    _searchDebounce?.cancel();
    _tabs.dispose();
    _descCtrl.dispose();
    _searchCtrl.dispose();
    _bulkPriceCtrl.dispose();
    _bulkPctCtrl.dispose();
    _bulkPriceFocus.dispose();
    for (final c in _offerCtrls.values) {
      c.dispose();
    }
    for (final node in _lineFocus.values) {
      node.dispose();
    }
    super.dispose();
  }

  ProductsLocalCache get _cache => ref.read(productsLocalCacheProvider);

  Future<void> _warmCache() async {
    try {
      await _cache.ensureLoaded();
    } catch (_) {}
  }

  Future<void> _loadMeta() async {
    final next = await _service.previewNextPromId();
    if (!mounted) return;
    setState(() => _nextPromId = next);
  }

  Future<void> _loadSaved() async {
    try {
      final rows = await _service.listPrograms();
      if (!mounted) return;
      setState(() => _savedPrograms = rows);
    } catch (e) {
      _toast('تعذر تحميل البرامج: $e');
    }
  }

  /// Bumped per search; a response is applied only if it is still the latest.
  int _searchRequestId = 0;

  void _scheduleSearch() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 200), () {
      unawaited(_runSearch());
    });
  }

  void _importSelected(List<Map<String, dynamic>> rows) {
    if (rows.isEmpty) return;
    final products = <Product>[];
    for (final row in rows) {
      if ('${row['id'] ?? ''}'.isEmpty && '${row['barcode'] ?? ''}'.isEmpty) {
        continue;
      }
      final mapped = Map<String, dynamic>.from(row);
      mapped['id'] ??= mapped['barcode'] ?? '';
      products.add(_enrich(ProductModel.fromJson(mapped)));
    }
    if (products.isEmpty) return;
    unawaited(_addProducts(products, (product) => _suggestedOffer(product)));
  }

  Product _enrich(Product product) {
    if (product.lastCost != null && product.lastCost! > 0) return product;
    final barcode = product.barcode;
    if (barcode == null || barcode.isEmpty) return product;
    for (final item in _cache.products) {
      if (item.barcode == barcode) return item;
    }
    return product;
  }

  double _suggestedOffer(Product product) {
    final prev = product.discountPrice;
    if (prev != null && prev > 0 && prev < product.price) return prev;
    return double.parse((product.price * 0.9).toStringAsFixed(2));
  }

  void _rememberLine(Product product, double offer) {
    final barcode = (product.barcode ?? '').trim();
    if (barcode.isEmpty || product.price <= 0) return;
    if (_lines.any((line) => line.barcode == barcode)) return;
    if (offer <= 0 || offer >= product.price) return;
    final line = PromoProgramLine(
      barcode: barcode,
      name: product.name,
      itemEan: product.posItemEan,
      retailPrice: product.price,
      offerPrice: offer,
      previousOfferPrice: product.hasActiveOffer ? product.discountPrice : null,
      costPrice: product.lastCost,
      pieces: product.pieces,
      productId: product.id,
      lastCost: product.lastCost,
      stock: product.stockQuantity,
      unit: product.unit,
    );
    if (line.isBelowCost) line.acceptedBelowCostOffer = offer;
    _offerCtrls[barcode] = TextEditingController(
      text: offer.toStringAsFixed(2),
    );
    _lineFocus[barcode] = FocusNode();
    _lines.add(line);
  }

  Future<void> _addProducts(
    List<Product> products,
    double Function(Product product) priceOf,
  ) async {
    final ready = <({Product product, double offer})>[];
    var skipped = 0;
    for (final product in products) {
      final offer = priceOf(product);
      if ((product.barcode ?? '').isEmpty ||
          offer <= 0 ||
          offer >= product.price) {
        skipped++;
        continue;
      }
      if (_lines.any((line) => line.barcode == product.barcode)) continue;
      ready.add((product: product, offer: offer));
    }
    if (ready.isEmpty) {
      _toast(skipped > 0
          ? 'لا أصناف بسعر عرض أقل من سعر البيع'
          : 'الأصناف موجودة بالفعل في البرنامج');
      return;
    }
    final below = [
      for (final row in ready)
        if (row.product.lastCost != null &&
            row.product.lastCost! > 0 &&
            row.offer < row.product.lastCost!)
          row,
    ];
    if (below.isNotEmpty) {
      final ok = await _confirmBelowCost(below);
      if (!ok || !mounted) {
        _bulkPriceFocus.requestFocus();
        return;
      }
    }
    setState(() {
      for (final row in ready) {
        _rememberLine(row.product, row.offer);
      }
      _checked.clear();
      _mixedAck = false;
    });
    if (skipped > 0) {
      _toast('تمت الإضافة مع تخطي $skipped صنف لأن سعر العرض ليس أقل من البيع');
    }
  }

  Future<bool> _confirmBelowCost(
    List<({Product product, double offer})> rows,
  ) async {
    final preview = rows.take(6).toList();
    final more = rows.length - preview.length;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تنبيه: سعر العرض أقل من آخر سعر تكلفة!'),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final row in preview) ...[
                Text(row.product.name,
                    style: const TextStyle(fontWeight: FontWeight.w800)),
                Text(
                  'آخر سعر تكلفة من المورد: ${row.product.lastCost!.toStringAsFixed(2)} ج.م\n'
                  'سعر العرض المدخل: ${row.offer.toStringAsFixed(2)} ج.م\n'
                  'الفرق: -${(row.product.lastCost! - row.offer).toStringAsFixed(2)} ج.م',
                ),
                const SizedBox(height: 8),
              ],
              if (more > 0) Text('و $more أصناف أخرى بنفس الحالة'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('تعديل السعر'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('موافق — اعتماد السعر على أي حال'),
          ),
        ],
      ),
    );
    return accepted == true;
  }

  Future<void> _commitLinePrice(PromoProgramLine line) async {
    final ctrl = _offerCtrls[line.barcode];
    if (ctrl == null) return;
    final next = double.tryParse(ctrl.text.replaceAll(',', '')) ?? 0;
    final previous = line.offerPrice;
    if (next <= 0 || next >= line.retailPrice) {
      _toast('سعر العرض يجب أن يكون أقل من سعر البيع');
      ctrl.text = previous.toStringAsFixed(2);
      return;
    }
    final cost = line.lastCost;
    final below = cost != null && cost > 0 && next < cost;
    if (below && line.acceptedBelowCostOffer != next) {
      final ok = await _confirmBelowCost([
        (
          product: Product(
            id: line.productId ?? line.barcode,
            name: line.name,
            price: line.retailPrice,
            barcode: line.barcode,
            lastCost: cost,
          ),
          offer: next,
        ),
      ]);
      if (!mounted) return;
      if (!ok) {
        ctrl.text = previous.toStringAsFixed(2);
        _lineFocus[line.barcode]?.requestFocus();
        return;
      }
      line.acceptedBelowCostOffer = next;
    } else if (!below) {
      line.acceptedBelowCostOffer = null;
    }
    setState(() => line.offerPrice = next);
  }

  void _removeLine(String barcode) {
    setState(() {
      _lines.removeWhere((line) => line.barcode == barcode);
      _offerCtrls.remove(barcode)?.dispose();
      _lineFocus.remove(barcode)?.dispose();
    });
  }

  DateTime _combine(DateTime date, TimeOfDay time) => DateTime(
        date.year,
        date.month,
        date.day,
        time.hour,
        time.minute,
      );

  Future<void> _pickDate({required bool start}) async {
    final initial = start ? _startDate : _endDate;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2024),
      lastDate: DateTime(2035),
    );
    if (picked == null) return;
    setState(() {
      if (start) {
        _startDate = picked;
      } else {
        _endDate = picked;
      }
    });
  }

  Future<void> _pickTime({required bool start}) async {
    final initial = start ? _startTime : _endTime;
    final picked = await showTimePicker(context: context, initialTime: initial);
    if (picked == null) return;
    setState(() {
      if (start) {
        _startTime = picked;
      } else {
        _endTime = picked;
      }
    });
  }

  MainCategory? get _category {
    final id = _categoryId;
    if (id == null) return null;
    for (final category in MainCategories.all) {
      if (category.id == id) return category;
    }
    return null;
  }

  bool _matchesQuery(Product product, String trimmed, List<String> words) {
    if (words.isEmpty) return true;
    final name = product.name;
    final barcode = product.barcode ?? '';
    final ean = product.posItemEan ?? '';
    if (RegExp(r'^\d{4,}$').hasMatch(trimmed)) {
      return barcode.startsWith(trimmed) ||
          ean.startsWith(trimmed) ||
          arabicSearchContains(name, trimmed) ||
          arabicSearchContains(barcode, trimmed) ||
          arabicSearchContains(ean, trimmed);
    }
    return words.every(
      (word) =>
          arabicSearchContains(name, word) ||
          arabicSearchContains(barcode, word) ||
          arabicSearchContains(ean, word),
    );
  }

  bool _matchesUnit(Product product) {
    return switch (_unitFilter) {
      'قطعة' => product.isPieceUnit,
      'علبة' => product.isBoxUnit,
      'وزن' => product.isWeightBased,
      _ => true,
    };
  }

  bool _matchesStock(Product product) {
    final offers = _offersOnly || _stock == ProductSearchFilterMode.offers;
    if (offers && !product.hasActiveOffer) return false;
    return switch (_stock) {
      ProductSearchFilterMode.inStock =>
        product.isActive && product.stockQuantity > 0,
      ProductSearchFilterMode.outOfStock => product.stockQuantity <= 0,
      ProductSearchFilterMode.allItems ||
      ProductSearchFilterMode.offers =>
        true,
    };
  }

  bool _matchesCategory(Product product) {
    final category = _category;
    if (category == null) return true;
    final name = (product.category ?? '').trim();
    return category.subCategories.any(
      (sub) => name == sub || name == '$sub ',
    );
  }

  List<Product> _filterCatalog(List<Product> source, String trimmed) {
    final words =
        trimmed.split(RegExp(r'\s+')).where((word) => word.isNotEmpty).toList();
    final out = <Product>[];
    for (final product in source) {
      if (!_matchesStock(product) ||
          !_matchesUnit(product) ||
          !_matchesCategory(product) ||
          !_matchesQuery(product, trimmed, words)) {
        continue;
      }
      out.add(product);
      if (out.length >= 500) break;
    }
    return out;
  }

  Future<void> _runSearch() async {
    final requestId = ++_searchRequestId;
    bool stale() => !mounted || requestId != _searchRequestId;
    final trimmed = _searchCtrl.text.trim();
    final category = _category;
    final broad = _allowEmptyQuery ||
        category != null ||
        _offersOnly ||
        _stock == ProductSearchFilterMode.outOfStock ||
        _stock == ProductSearchFilterMode.allItems;
    if (trimmed.isEmpty && !broad) {
      if (!mounted) return;
      setState(() {
        _searchHits = [];
        _searchNote = null;
        _checked.clear();
      });
      return;
    }
    setState(() => _searching = true);
    try {
      List<Product> hits;
      if (_cache.isReady) {
        hits = _filterCatalog(_cache.products, trimmed);
      } else {
        hits = await _service.searchProducts(
          query: trimmed,
          stock: _stock,
          offersOnly: _offersOnly,
          unitFilter: _unitFilter,
          categories: category == null
              ? const []
              : MainCategories.querySpellingsFor(category.subCategories),
          allowEmptyQuery: broad,
        );
        hits = [for (final product in hits) if (_matchesUnit(product)) product];
      }
      if (stale()) return;
      setState(() {
        _searchHits = hits;
        _searchNote = hits.length >= 500 ? 'عرض أول 500 صنف' : null;
        _checked.removeWhere(
          (barcode) => !hits.any((product) => product.barcode == barcode),
        );
      });
    } catch (e) {
      if (!stale()) _toast('تعذر البحث: $e');
    } finally {
      if (!stale()) setState(() => _searching = false);
    }
  }

  List<Product> get _checkedProducts => [
        for (final product in _searchHits)
          if (product.barcode != null && _checked.contains(product.barcode))
            product,
      ];

  Future<void> _toggleChecked(Product product, bool selected) async {
    final barcode = product.barcode;
    if (barcode == null || barcode.isEmpty) return;
    if (!selected) {
      setState(() {
        _checked.remove(barcode);
        if (_priceSet(_checkedProducts).length <= 1) _mixedAck = false;
      });
      return;
    }
    final next = [..._checkedProducts, product];
    if (_priceSet(next).length > 1 && !_mixedAck) {
      final choice = await _askMixedPrices(next);
      if (!mounted || choice == null) return;
      setState(() {
        if (choice.frequentOnly) {
          _checked
            ..clear()
            ..addAll([
              for (final item in next)
                if (item.price == choice.frequentPrice && item.barcode != null)
                  item.barcode!,
            ]);
        } else {
          _checked.add(barcode);
          _mixedAck = true;
        }
      });
      return;
    }
    setState(() => _checked.add(barcode));
  }

  Set<double> _priceSet(List<Product> products) =>
      {for (final product in products) product.price};

  Future<void> _selectAll() async {
    final hits = _searchHits;
    if (hits.isEmpty) return;
    final prices = _priceSet(hits);
    if (prices.length <= 1) {
      setState(() {
        _checked
          ..clear()
          ..addAll([
            for (final product in hits)
              if (product.barcode != null) product.barcode!,
          ]);
        _mixedAck = false;
      });
      return;
    }
    final choice = await _askMixedPrices(hits);
    if (!mounted || choice == null) return;
    setState(() {
      _checked.clear();
      for (final product in hits) {
        final barcode = product.barcode;
        if (barcode == null) continue;
        if (!choice.frequentOnly || product.price == choice.frequentPrice) {
          _checked.add(barcode);
        }
      }
      _mixedAck = !choice.frequentOnly;
    });
  }

  Future<_MixedChoice?> _askMixedPrices(List<Product> hits) async {
    final counts = <double, int>{};
    for (final product in hits) {
      counts[product.price] = (counts[product.price] ?? 0) + 1;
    }
    final ranked = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final top = ranked.first;
    return showDialog<_MixedChoice>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('التحقق من سعر البيع'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('الأصناف المحددة ليست على سعر بيع واحد:'),
              const SizedBox(height: 8),
              for (final entry in ranked.take(8))
                Text(
                  '${entry.key.toStringAsFixed(2)} ج.م — ${entry.value} صنف',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(
              ctx,
              _MixedChoice(frequentOnly: false, frequentPrice: top.key),
            ),
            child: const Text('تحديد الكل على أي حال'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(
              ctx,
              _MixedChoice(frequentOnly: true, frequentPrice: top.key),
            ),
            child: Text(
              'تحديد الأصناف ذات السعر الأكثر تكراراً فقط '
              '(${top.key.toStringAsFixed(2)} ج.م)',
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _addChecked() async {
    final selected = _checkedProducts;
    if (selected.isEmpty) {
      _toast('حدد صنفاً واحداً على الأقل');
      return;
    }
    final fixed = double.tryParse(_bulkPriceCtrl.text.replaceAll(',', ''));
    final pct = double.tryParse(_bulkPctCtrl.text.replaceAll(',', ''));
    if ((fixed == null || fixed <= 0) && (pct == null || pct <= 0)) {
      _toast('أدخل سعر العرض الموحد أو نسبة الخصم');
      _bulkPriceFocus.requestFocus();
      return;
    }
    await _addProducts(selected, (product) {
      if (fixed != null && fixed > 0) return fixed;
      return promoRoundedOffer(product.price, pct!, _round);
    });
  }

  Future<void> _importCategory() async {
    final picked = await showDialog<MainCategory>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('استيراد من قسم كامل'),
        children: [
          for (final category in MainCategories.all)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, category),
              child: Text(category.name),
            ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _categoryId = picked.id;
      _stock = ProductSearchFilterMode.inStock;
      _offersOnly = false;
      _allowEmptyQuery = true;
      _searchCtrl.clear();
    });
    await _runSearch();
    if (!mounted || _searchHits.isEmpty) return;
    await _selectAll();
  }

  Future<void> _copyFromProgram() async {
    if (_savedPrograms.isEmpty) await _loadSaved();
    if (!mounted || _savedPrograms.isEmpty) {
      _toast('لا توجد برامج سابقة للنسخ');
      return;
    }
    final id = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('نسخ أصناف من برنامج سابق'),
        children: [
          for (final row in _savedPrograms)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, '${row['id']}'),
              child: Text(
                '${row['description']} · ${row['fujitsu_prom_id'] ?? '—'}',
              ),
            ),
        ],
      ),
    );
    if (id == null || !mounted) return;
    final program = await _service.getProgram(id);
    final items = program?['promo_program_items'];
    if (items is! List || items.isEmpty) {
      _toast('البرنامج لا يحتوي أصنافاً');
      return;
    }
    final products = <Product>[];
    final offers = <String, double>{};
    for (final raw in items) {
      if (raw is! Map) continue;
      final barcode = '${raw['barcode'] ?? ''}'.trim();
      if (barcode.isEmpty) continue;
      final offer = double.tryParse('${raw['offer_price']}') ?? 0;
      offers[barcode] = offer;
      Product? known;
      for (final product in _cache.products) {
        if (product.barcode == barcode) {
          known = product;
          break;
        }
      }
      products.add(
        known ??
            Product(
              id: barcode,
              name: '${raw['name'] ?? barcode}',
              price: double.tryParse('${raw['retail_price']}') ?? 0,
              barcode: barcode,
              lastCost: double.tryParse('${raw['cost_price'] ?? ''}'),
            ),
      );
    }
    await _addProducts(products, (product) {
      final barcode = product.barcode ?? '';
      return offers[barcode] ?? _suggestedOffer(product);
    });
  }

  void _syncOffersFromFields() {
    for (final line in _lines) {
      final raw = _offerCtrls[line.barcode]?.text ?? '';
      line.offerPrice = double.tryParse(raw.replaceAll(',', '')) ?? 0;
    }
  }

  Future<bool> _guardSavePrices() async {
    _syncOffersFromFields();
    final pending = <({Product product, double offer})>[];
    for (final line in _lines) {
      if (!line.isBelowCost) continue;
      if (line.acceptedBelowCostOffer == line.offerPrice) continue;
      pending.add((
        product: Product(
          id: line.productId ?? line.barcode,
          name: line.name,
          price: line.retailPrice,
          barcode: line.barcode,
          lastCost: line.lastCost,
        ),
        offer: line.offerPrice,
      ));
    }
    if (pending.isEmpty) return true;
    final ok = await _confirmBelowCost(pending);
    if (ok) {
      for (final line in _lines) {
        if (line.isBelowCost) line.acceptedBelowCostOffer = line.offerPrice;
      }
    } else {
      _bulkPriceFocus.requestFocus();
    }
    return ok;
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  void _copyBarcode(String barcode) {
    if (barcode.isEmpty) return;
    Clipboard.setData(ClipboardData(text: barcode));
    _toast('تم نسخ الباركود: $barcode');
  }

  String get _categoryLabel {
    for (final category in MainCategories.all) {
      if (category.id == _categoryId) return category.name;
    }
    return 'الأقسام';
  }

  bool get _filtersActive =>
      _stock != ProductSearchFilterMode.inStock ||
      _offersOnly ||
      _unitFilter != 'الكل';

  void _closePopover() {
    _popover?.remove();
    _popover = null;
    _popoverKind = null;
  }

  void _openPopover(_PopoverKind kind, LayerLink link, Widget child) {
    if (_popoverKind == kind) {
      _closePopover();
      return;
    }
    _closePopover();
    final entry = OverlayEntry(
      builder: (context) => Positioned(
        width: 300,
          child: CompositedTransformFollower(
          link: link,
          showWhenUnlinked: false,
          targetAnchor: Alignment.bottomLeft,
          followerAnchor: Alignment.topLeft,
          offset: const Offset(0, 4),
          child: TapRegion(
            groupId: _popoverGroup,
            onTapOutside: (_) => _closePopover(),
            child: Material(
              elevation: 8,
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(12),
              clipBehavior: Clip.antiAlias,
              child: child,
            ),
          ),
        ),
      ),
    );
    _popover = entry;
    _popoverKind = kind;
    Overlay.of(context).insert(entry);
  }

  Future<void> _save() async {
    if (!await _guardSavePrices()) return;
    setState(() {
      _busy = true;
      _banner = null;
    });
    try {
      final id = await _service.saveDraft(
        description: _descCtrl.text,
        startAt: _combine(_startDate, _startTime),
        endAt: _combine(_endDate, _endTime),
        items: _lines,
      );
      _toast('جاري الكتابة إلى فوجيتسو عبر الجسر المحلي…');
      final saved = await _service.waitForFujitsuSave(id);
      if (!mounted) return;
      setState(() {
        _savedProgramId = id;
        _confirmedPromId = int.tryParse('${saved['fujitsu_prom_id']}');
        _statusLabel = 'غير مستخدم (بانتظار الاعتماد)';
        _banner =
            'تم حفظ البرنامج رقم #${_confirmedPromId ?? '—'} في فوجيتسو بحالة غير مستخدم';
      });
      _toast('تم الحفظ بنجاح');
    } catch (e) {
      _toast('$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _approve({String? programId}) async {
    final id = programId ?? _savedProgramId;
    if (id == null) {
      _toast('احفظ البرنامج أولاً');
      return;
    }
    setState(() {
      _busy = true;
      _banner = null;
    });
    try {
      await _service.enqueueApprove(id);
      final approved = await _service.waitForApprove(id);
      final promNo = approved['fujitsu_prom_id'];
      if (!mounted) return;
      setState(() {
        _savedProgramId = id;
        _confirmedPromId = int.tryParse('$promNo');
        _statusLabel = 'معتمد ومنشط';
        _banner =
            'تم اعتماد وتنشيط البرنامج رقم #$promNo وتحديث التطبيق بنجاح — '
            'يرجى عمل (إرسال برامج الترويج لنقاط البيع) من داخل ريتيل فوجيتسو '
            'لتسميعه على الكاشير';
      });
      _toast('تم الاعتماد والتنشيط');
    } catch (e) {
      _toast('$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<Product> _magazineProducts() {
    _syncOffersFromFields();
    return [
      for (final line in _lines)
        if (!line.offerInvalid)
          Product(
            id: line.productId ?? line.barcode,
            name: line.name,
            price: line.retailPrice,
            barcode: line.barcode,
            discountPrice: line.offerPrice,
            stockQuantity: line.stock,
            unit: line.unit,
            posItemEan: line.itemEan,
            lastCost: line.lastCost,
            pieces: line.pieces,
          ),
    ];
  }

  Future<void> _openMagazine() async {
    final products = _magazineProducts();
    if (products.isEmpty) {
      _toast('لا توجد أصناف صالحة لفتح المجلة');
      return;
    }
    await showPromotionalMagazineGenerator(
      context,
      products: products,
      initialStart: _combine(_startDate, _startTime),
      initialEnd: _combine(_endDate, _endTime),
    );
  }

  Future<void> _openSavedInMagazine(Map<String, dynamic> row) async {
    final program = await _service.getProgram('${row['id']}');
    final items = program?['promo_program_items'];
    if (items is! List || items.isEmpty) {
      _toast('البرنامج لا يحتوي أصنافاً');
      return;
    }
    final products = <Product>[];
    for (final raw in items) {
      if (raw is! Map) continue;
      final barcode = '${raw['barcode'] ?? ''}'.trim();
      final retail = double.tryParse('${raw['retail_price']}') ?? 0;
      final offer = double.tryParse('${raw['offer_price']}') ?? 0;
      if (barcode.isEmpty || retail <= 0 || offer <= 0 || offer >= retail) {
        continue;
      }
      products.add(Product(
        id: barcode,
        name: '${raw['name'] ?? barcode}',
        price: retail,
        barcode: barcode,
        discountPrice: offer,
        lastCost: double.tryParse('${raw['cost_price'] ?? ''}'),
      ));
    }
    if (!mounted || products.isEmpty) return;
    await showPromotionalMagazineGenerator(context, products: products);
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final df = DateFormat('yyyy/MM/dd');
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: palette.background,
        body: Column(
          children: [
            _topBar(palette),
            if (_banner != null)
              Material(
                color: const Color(0xFFECFDF5),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.check_circle, color: Color(0xFF059669)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _banner!,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF065F46),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            Expanded(
              child: TabBarView(
                controller: _tabs,
                children: [
                  _buildCreator(df, palette),
                  _buildSavedList(palette),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _topBar(AppPalette palette) {
    return Material(
      color: palette.card,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 8, 12, 0),
        child: Row(
          children: [
            TextButton.icon(
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
              icon: const Icon(Icons.arrow_forward_rounded),
              label: const Text('رجوع لإدارة المنتجات'),
            ),
            const SizedBox(width: 8),
            const Text(
              'ترويج صنف',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
            ),
            const Spacer(),
            SizedBox(
              width: 360,
              child: TabBar(
                controller: _tabs,
                onTap: (index) {
                  if (index == 1) _loadSaved();
                },
                tabs: const [
                  Tab(text: 'إنشاء برنامج'),
                  Tab(text: 'برامج الترويج المحفوظة'),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCreator(DateFormat df, AppPalette palette) {
    final checked = _checkedProducts;
    final prices = _priceSet(checked);
    final uniform = checked.isNotEmpty && prices.length == 1;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: _headerCard(df, palette),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
            child: Row(
              children: [
                Expanded(flex: 55, child: _searchPane(palette, uniform, checked)),
                const VerticalDivider(width: 12),
                Expanded(flex: 45, child: _programPane(palette)),
              ],
            ),
          ),
        ),
        _footer(palette),
      ],
    );
  }

  String get _programNumber =>
      _confirmedPromId?.toString() ??
      (_nextPromId != null ? '$_nextPromId' : 'عند الحفظ');

  Widget _headerCard(DateFormat df, AppPalette palette) {
    if (_headerCollapsed) {
      final desc = _descCtrl.text.trim();
      return Material(
        color: palette.card,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: palette.border),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '#$_programNumber • ${desc.isEmpty ? '—' : desc} • من ${df.format(_startDate)} إلى ${df.format(_endDate)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: () => setState(() => _headerCollapsed = false),
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: const Text('تعديل بيانات البرنامج'),
              ),
            ],
          ),
        ),
      );
    }
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        child: Column(
          children: [
            Row(
              children: [
                _metaChip('رقم البرنامج المتوقع', _programNumber),
                _metaChip('ت. الحركة', df.format(DateTime.now())),
                _metaChip('نوع البرنامج', 'ترويج صنف'),
                _metaChip('موقف التنفيذ', _statusLabel, accent: true),
                TextButton.icon(
                  onPressed: () => setState(() => _headerCollapsed = true),
                  icon: const Icon(Icons.unfold_less_rounded, size: 18),
                  label: const Text('طي البيانات'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: _descCtrl,
                    decoration: const InputDecoration(
                      labelText: 'وصف البرنامج *',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _dateTimeField(
                  label: 'تاريخ البدء',
                  value: df.format(_startDate),
                  onTap: () => _pickDate(start: true),
                ),
                _dateTimeField(
                  label: 'ساعة البدء',
                  value: _startTime.format(context),
                  onTap: () => _pickTime(start: true),
                ),
                _dateTimeField(
                  label: 'تاريخ النهاية',
                  value: df.format(_endDate),
                  onTap: () => _pickDate(start: false),
                ),
                _dateTimeField(
                  label: 'ساعة النهاية',
                  value: _endTime.format(context),
                  onTap: () => _pickTime(start: false),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _searchPane(
    AppPalette palette,
    bool uniform,
    List<Product> checked,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Text(
              'بحث الأصناف',
              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
            ),
            const Spacer(),
            if (_searching)
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            TextButton.icon(
              onPressed: _busy ? null : _importCategory,
              icon: const Icon(Icons.category_rounded, size: 18),
              label: const Text('استيراد من قسم كامل'),
            ),
            TextButton.icon(
              onPressed: _busy ? null : _copyFromProgram,
              icon: const Icon(Icons.copy_all_rounded, size: 18),
              label: const Text('نسخ أصناف من برنامج سابق'),
            ),
          ],
        ),
        TextField(
          controller: _searchCtrl,
          decoration: InputDecoration(
            hintText: 'بحث فوري بالاسم أو الباركود أو كود الصنف',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _filterAnchor(),
                _categoryAnchor(),
                const SizedBox(width: 4),
              ],
            ),
            suffixIconConstraints:
                const BoxConstraints(minWidth: 0, minHeight: 40),
            border: const OutlineInputBorder(),
            isDense: true,
          ),
        ),
        if (checked.isNotEmpty) _bulkBar(uniform, checked),
        const SizedBox(height: 6),
        Row(
          children: [
            FilledButton.tonalIcon(
              onPressed: _searchHits.isEmpty ? null : _selectAll,
              icon: const Icon(Icons.done_all_rounded, size: 18),
              label: Text('تحديد الكل (${_searchHits.length})'),
            ),
            const SizedBox(width: 8),
            if (_searchNote != null)
              Text(_searchNote!, style: TextStyle(color: palette.muted)),
            const Spacer(),
            Text(
              '${_searchHits.length} نتيجة',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ],
        ),
        const SizedBox(height: 4),
        _tableHead(const [
          _Col(''),
          _Col('الصنف', flex: 3),
          _Col('سعر البيع'),
          _Col('آخر سعر تكلفة'),
          _Col('المخزون'),
          _Col('عرض حالي'),
        ]),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: palette.border),
              borderRadius: const BorderRadius.vertical(
                bottom: Radius.circular(8),
              ),
            ),
            child: _searchHits.isEmpty
                ? Center(
                    child: Text(
                      'اكتب للبحث، أو اختر قسماً / العروض الحالية',
                      style: TextStyle(color: palette.muted),
                    ),
                  )
                : Builder(
                    builder: (context) {
                      final tints = _tierColors(_searchHits);
                      return ListView.builder(
                        itemCount: _searchHits.length,
                        itemBuilder: (context, index) {
                          final product = _searchHits[index];
                          return _searchRow(
                            product,
                            tints[_priceCostKey(
                              product.price,
                              product.lastCost,
                            )],
                          );
                        },
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  void _setStock(ProductSearchFilterMode mode) {
    setState(() {
      _stock = mode;
      _allowEmptyQuery = mode != ProductSearchFilterMode.inStock;
    });
    unawaited(_runSearch());
  }

  void _setUnit(String unit) {
    setState(() => _unitFilter = unit);
    unawaited(_runSearch());
  }

  Widget _bulkBar(bool uniform, List<Product> checked) {
    final priceLabel = uniform
        ? 'محدد: ${checked.length} · بيع ${checked.first.price.toStringAsFixed(2)}'
        : 'محدد: ${checked.length}';
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Material(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          height: 48,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Align(
              alignment: Alignment.center,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: uniform
                        ? const Color(0xFFDCFCE7)
                        : const Color(0xFFFEF3C7),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    priceLabel,
                    style: TextStyle(
                      color: uniform
                          ? const Color(0xFF166534)
                          : const Color(0xFF92400E),
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                SizedBox(
                  width: 112,
                  child: TextField(
                    controller: _bulkPriceCtrl,
                    focusNode: _bulkPriceFocus,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                    ],
                    onSubmitted: (_) => unawaited(_addChecked()),
                    style: const TextStyle(fontSize: 13),
                    decoration: const InputDecoration(
                      hintText: 'سعر العرض',
                      isDense: true,
                      contentPadding:
                          EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                SizedBox(
                  width: 72,
                  child: TextField(
                    controller: _bulkPctCtrl,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                    ],
                    onSubmitted: (_) => unawaited(_addChecked()),
                    style: const TextStyle(fontSize: 13),
                    decoration: const InputDecoration(
                      hintText: 'خصم %',
                      isDense: true,
                      contentPadding:
                          EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                _roundPick('بدون', PromoOfferRound.none),
                _roundPick('.95', PromoOfferRound.ending95),
                _roundPick('.50', PromoOfferRound.ending50),
                _roundPick('صحيح', PromoOfferRound.wholePound),
                const SizedBox(width: 6),
                FilledButton(
                  onPressed: _busy ? null : () => unawaited(_addChecked()),
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  child: const Text('إضافة للبرنامج'),
                ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _roundPick(String label, PromoOfferRound round) {
    final selected = _round == round;
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 4),
      child: ChoiceChip(
        label: Text(label, style: const TextStyle(fontSize: 12)),
        selected: selected,
        visualDensity: VisualDensity.compact,
        showCheckmark: false,
        onSelected: (_) => setState(() => _round = round),
      ),
    );
  }

  Widget _searchRow(Product product, Color? tint) {
    final barcode = product.barcode ?? '';
    final checked = _checked.contains(barcode);
    final offer = product.hasActiveOffer ? product.discountPrice : null;
    return Material(
      color: tint ?? Colors.transparent,
      child: InkWell(
        onTap: () => _toggleChecked(product, !checked),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: Row(
            children: [
              Expanded(
                child: Checkbox(
                  value: checked,
                  onChanged: (value) => _toggleChecked(product, value == true),
                ),
              ),
              Expanded(
                flex: 3,
                child: _nameWithBarcode(product.name, barcode),
              ),
              Expanded(child: Text(product.price.toStringAsFixed(2))),
              Expanded(
                child: Text(
                  product.lastCost == null
                      ? '—'
                      : product.lastCost!.toStringAsFixed(2),
                ),
              ),
              Expanded(child: _stockPill(product.stockQuantity)),
              Expanded(
                child: Text(offer == null ? '—' : offer.toStringAsFixed(2)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _nameWithBarcode(String name, String barcode) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        if (barcode.isNotEmpty)
          Row(
            children: [
              Flexible(
                child: Text(
                  barcode,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    fontFamily: 'monospace',
                    color: Color(0xFF64748B),
                    height: 1.2,
                  ),
                ),
              ),
              InkWell(
                onTap: () => _copyBarcode(barcode),
                borderRadius: BorderRadius.circular(8),
                child: const Padding(
                  padding: EdgeInsets.all(2),
                  child: Icon(
                    Icons.copy_rounded,
                    size: 14,
                    color: Color(0xFF64748B),
                  ),
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _stockPill(int stock) {
    final low = stock < 5;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: low ? const Color(0xFFFEF2F2) : const Color(0xFFF0FDF4),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          '$stock',
          style: TextStyle(
            color: low ? const Color(0xFFDC2626) : const Color(0xFF15803D),
            fontWeight: FontWeight.w800,
            fontSize: 12,
          ),
        ),
      ),
    );
  }

  Widget _programPane(AppPalette palette) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'أصناف البرنامج (${_lines.length})',
          style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
        ),
        const SizedBox(height: 6),
        _tableHead(_programCols),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: palette.border),
              borderRadius: const BorderRadius.vertical(
                bottom: Radius.circular(8),
              ),
            ),
            child: _lines.isEmpty
                ? Center(
                    child: Text(
                      'حدد أصنافاً من البحث ثم أضفها بسعر العرض',
                      style: TextStyle(color: palette.muted),
                    ),
                  )
                : ListView.builder(
                    itemCount: _lines.length,
                    itemBuilder: (context, index) =>
                        _programRow(_lines[index], palette),
                  ),
          ),
        ),
      ],
    );
  }

  Widget _programRow(PromoProgramLine line, AppPalette palette) {
    final ctrl = _offerCtrls[line.barcode]!;
    final offer = double.tryParse(ctrl.text.replaceAll(',', '')) ?? line.offerPrice;
    line.offerPrice = offer;
    final invalid = line.offerInvalid;
    final below = line.isBelowCost;
    final profit = line.lastCost == null ? null : offer - line.lastCost!;
    final pct = line.retailPrice <= 0
        ? 0.0
        : ((line.retailPrice - offer) / line.retailPrice) * 100;
    return ColoredBox(
      color: invalid
          ? Colors.red.withValues(alpha: 0.06)
          : below
              ? const Color(0xFFFFFBEB)
              : Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: _alignedRow(_programCols, [
            Row(
              children: [
                if (below)
                  const Tooltip(
                    message: 'أقل من التكلفة',
                    child: Icon(
                      Icons.warning_amber_rounded,
                      color: Color(0xFFD97706),
                      size: 18,
                    ),
                  ),
                Expanded(child: _nameWithBarcode(line.name, line.barcode)),
              ],
            ),
            Text(line.retailPrice.toStringAsFixed(2)),
            Text(line.lastCost == null ? '—' : line.lastCost!.toStringAsFixed(2)),
            TextField(
              controller: ctrl,
              focusNode: _lineFocus[line.barcode],
              textAlign: TextAlign.center,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              ],
              maxLines: 1,
              style: const TextStyle(
                fontSize: 14,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
              decoration: const InputDecoration(
                isDense: true,
                contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                border: OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() {}),
              onEditingComplete: () => unawaited(_commitLinePrice(line)),
            ),
            Text(invalid ? '—' : '${pct.toStringAsFixed(1)}%'),
            Text(profit == null ? '—' : profit.toStringAsFixed(2)),
            IconButton(
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
              icon: const Icon(Icons.delete_outline, color: Colors.red),
              onPressed: () => _removeLine(line.barcode),
            ),
          ]),
      ),
    );
  }

  Widget _footer(AppPalette palette) {
    _syncOffersFromFields();
    final count = _lines.length;
    final valid = [for (final line in _lines) if (!line.offerInvalid) line];
    final avg = valid.isEmpty
        ? 0.0
        : valid.map((line) => line.discountPercent).reduce((a, b) => a + b) /
            valid.length;
    final below = _lines.where((line) => line.isBelowCost).length;
    return Material(
      color: palette.card,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            Text(
              'إجمالي الأصناف: $count  •  متوسط الخصم: ${avg.toStringAsFixed(1)}%  •  أصناف أقل من التكلفة: $below',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
            const Spacer(),
            if (_busy)
              const Padding(
                padding: EdgeInsetsDirectional.only(end: 8),
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            OutlinedButton.icon(
              onPressed: _busy ? null : _save,
              icon: const Icon(Icons.save_rounded),
              label: const Text('حفظ'),
            ),
            const SizedBox(width: 8),
            FilledButton.icon(
              onPressed: _busy || _savedProgramId == null ? null : () => _approve(),
              icon: const Icon(Icons.verified_rounded),
              label: const Text('اعتماد وتنشيط الترويج'),
            ),
            const SizedBox(width: 8),
            FilledButton.tonalIcon(
              onPressed: _busy || _savedProgramId == null ? null : _openMagazine,
              icon: const Icon(Icons.auto_stories_rounded),
              label: const Text('فتح في مجلة العروض'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSavedList(AppPalette palette) {
    if (_savedPrograms.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('لا برامج محفوظة بعد', style: TextStyle(color: palette.muted)),
            const SizedBox(height: 8),
            OutlinedButton(onPressed: _loadSaved, child: const Text('تحديث')),
          ],
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(12),
      itemCount: _savedPrograms.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final row = _savedPrograms[index];
        final status = '${row['status']}';
        final promId = row['fujitsu_prom_id'];
        final canApprove =
            status == 'saved_fujitsu' || status == 'pending_fujitsu';
        return ListTile(
          title: Text(
            '${row['description']}',
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          subtitle: Text(
            'رقم فوجيتسو: ${promId ?? '—'} · الحالة: $status\n'
            '${row['start_at']} → ${row['end_at']}',
          ),
          isThreeLine: true,
          trailing: Wrap(
            spacing: 8,
            children: [
              OutlinedButton(
                onPressed: _busy ? null : () => _openSavedInMagazine(row),
                child: const Text('فتح في مجلة العروض'),
              ),
              if (canApprove)
                FilledButton(
                  onPressed: _busy
                      ? null
                      : () => _approve(programId: '${row['id']}'),
                  child: const Text('اعتماد وتنشيط'),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _filterChip(
    String label,
    bool selected,
    VoidCallback onTap, {
    Color? color,
  }) {
    return FilterChip(
      label: Text(label, style: const TextStyle(fontSize: 12)),
      selected: selected,
      visualDensity: VisualDensity.compact,
      showCheckmark: false,
      selectedColor: color ?? context.palette.accent,
      labelStyle: TextStyle(
        color: selected ? Colors.white : null,
        fontWeight: FontWeight.w800,
      ),
      onSelected: (_) => onTap(),
    );
  }

  Widget _alignedRow(List<_Col> cols, List<Widget> cells) {
    return Row(
      children: [
        for (var i = 0; i < cols.length; i++)
          cols[i].width == null
              ? Expanded(flex: cols[i].flex, child: cells[i])
              : SizedBox(width: cols[i].width, child: cells[i]),
      ],
    );
  }

  Widget _tableHead(List<_Col> cols) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      decoration: const BoxDecoration(
        color: Color(0xFFF3F4F6),
        borderRadius: BorderRadius.vertical(top: Radius.circular(8)),
      ),
      child: _alignedRow(
        cols,
        [
          for (final col in cols)
            Text(
              col.label,
              textAlign: col.width == 96 ? TextAlign.center : TextAlign.start,
              style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 12),
            ),
        ],
      ),
    );
  }

  Widget _filterAnchor() {
    return CompositedTransformTarget(
      link: _filterLink,
      child: TapRegion(
        groupId: _popoverGroup,
        child: IconButton(
          tooltip: 'تصفية',
          visualDensity: VisualDensity.compact,
          onPressed: () => _openPopover(
            _PopoverKind.filter,
            _filterLink,
            _filterMenu(),
          ),
          icon: Badge(
            isLabelVisible: _filtersActive,
            smallSize: 8,
            child: const Icon(Icons.filter_list_rounded, size: 20),
          ),
        ),
      ),
    );
  }

  Widget _categoryAnchor() {
    return CompositedTransformTarget(
      link: _categoryLink,
      child: TapRegion(
        groupId: _popoverGroup,
        child: InkWell(
          onTap: () => _openPopover(
            _PopoverKind.category,
            _categoryLink,
            _CategoryMenu(
              selectedId: _categoryId,
              onPick: (id) {
                _closePopover();
                setState(() {
                  _categoryId = id;
                  _allowEmptyQuery = id != null;
                });
                unawaited(_runSearch());
              },
            ),
          ),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.category_outlined, size: 18),
                const SizedBox(width: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 108),
                  child: Text(
                    _categoryLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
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

  Widget _filterMenu() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('المخزون',
              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              _filterChip(
                'المخزون الفعلي',
                _stock == ProductSearchFilterMode.inStock,
                () {
                  _closePopover();
                  _setStock(ProductSearchFilterMode.inStock);
                },
              ),
              _filterChip(
                'كل الأصناف',
                _stock == ProductSearchFilterMode.allItems,
                () {
                  _closePopover();
                  _setStock(ProductSearchFilterMode.allItems);
                },
              ),
              _filterChip(
                'الغير متوفر',
                _stock == ProductSearchFilterMode.outOfStock,
                () {
                  _closePopover();
                  _setStock(ProductSearchFilterMode.outOfStock);
                },
                color: Colors.red.shade700,
              ),
              _filterChip(
                'العروض الحالية',
                _offersOnly,
                () {
                  _closePopover();
                  setState(() {
                    _offersOnly = !_offersOnly;
                    _allowEmptyQuery = true;
                  });
                  unawaited(_runSearch());
                },
                color: Colors.red.shade700,
              ),
            ],
          ),
          const SizedBox(height: 10),
          const Text('الوحدة',
              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final unit in const ['الكل', 'قطعة', 'علبة', 'وزن'])
                _filterChip(unit, _unitFilter == unit, () {
                  _closePopover();
                  _setUnit(unit);
                }),
            ],
          ),
        ],
      ),
    );
  }

  Widget _metaChip(String label, String value, {bool accent = false}) {
    final palette = context.palette;
    return Expanded(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 4),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: accent ? palette.accent.withValues(alpha: 0.08) : palette.card,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: accent ? palette.accent : palette.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: TextStyle(fontSize: 11, color: palette.muted)),
            Text(value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w900)),
          ],
        ),
      ),
    );
  }

  Widget _dateTimeField({
    required String label,
    required String value,
    required VoidCallback onTap,
  }) {
    return SizedBox(
      width: 150,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: InkWell(
          onTap: onTap,
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: label,
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            child: Text(value),
          ),
        ),
      ),
    );
  }
}

class _Col {
  const _Col(this.label, {this.flex = 1, this.width});
  final String label;
  final int flex;
  final double? width;
}

class _CategoryMenu extends StatefulWidget {
  const _CategoryMenu({required this.selectedId, required this.onPick});

  final String? selectedId;
  final ValueChanged<String?> onPick;

  @override
  State<_CategoryMenu> createState() => _CategoryMenuState();
}

class _CategoryMenuState extends State<_CategoryMenu> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.text.trim();
    final categories = [
      for (final category in MainCategories.all)
        if (q.isEmpty || category.name.contains(q)) category,
    ];
    return SizedBox(
      width: 300,
      height: 340,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
            child: TextField(
              controller: _query,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'بحث في الأقسام',
                isDense: true,
                prefixIcon: Icon(Icons.search, size: 18),
                border: OutlineInputBorder(),
              ),
              onChanged: (_) => setState(() {}),
            ),
          ),
          Expanded(
            child: ListView(
              children: [
                ListTile(
                  dense: true,
                  title: const Text('كل الأقسام'),
                  selected: widget.selectedId == null,
                  onTap: () => widget.onPick(null),
                ),
                for (final category in categories)
                  ListTile(
                    dense: true,
                    title: Text(category.name),
                    selected: widget.selectedId == category.id,
                    onTap: () => widget.onPick(category.id),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MixedChoice {
  const _MixedChoice({required this.frequentOnly, required this.frequentPrice});
  final bool frequentOnly;
  final double frequentPrice;
}
