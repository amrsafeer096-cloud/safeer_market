import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../../core/theme/app_palette.dart';
import '../../../../core/widgets/top_countdown_notification.dart';
import '../../../catalog/domain/main_categories.dart';
import '../../../home/data/models/product_model.dart';
import '../../../home/domain/entities/product.dart';
import '../../../profile/presentation/providers/profile_providers.dart';
import '../../data/products_local_cache.dart';
import '../../data/promo_program_service.dart';
import '../../domain/product_search_filter.dart';
import '../../domain/promo_price_audit.dart';
import '../providers/phone_order_providers.dart';
import '../providers/staff_session_providers.dart';
import '../providers/system_admin_providers.dart';
import 'promo_price_audit_dialog.dart';
import 'magazine_program_sources.dart';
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

enum _PopoverKind { filter, category, price, supplier }

enum _LeaveChoice { saveAndLeave, leave, cancel }

const _approveLockedMessage =
    'اعتماد وتنشيط الترويج متاح للمديرين أو من لديه الصلاحية فقط — '
    'يمكنك حفظ البرنامج كمسودة';

const _tierPastels = <Color>[
  Color(0xFFF0F9FF),
  Color(0xFFF0FDF4),
  Color(0xFFFAF5FF),
  Color(0xFFFFFBEB),
];

const _programCols = <_Col>[
  _Col('الصنف', flex: 3),
  _Col('المخزون'),
  _Col('البيع'),
  _Col('التكلفة'),
  _Col('العرض', width: 96),
  _Col('%'),
  _Col('الربح'),
  _Col('', width: 84),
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
  final _searchFocus = FocusNode();
  final _programScroll = ScrollController();
  final _pageTabsScroll = ScrollController();
  final _pageTabsCanScroll =
      ValueNotifier<({bool back, bool forward})>((back: false, forward: false));
  final _lines = <PromoProgramLine>[];
  final _offerCtrls = <String, TextEditingController>{};
  final _lineFocus = <String, FocusNode>{};

  /// Rows of «أصناف البرنامج» in the order last drawn (current page, or the
  /// violations list); Enter in «العرض» moves down this list.
  List<PromoProgramLine> _shownProgramLines = const [];
  final _checked = <String>{};

  late final TabController _tabs;
  Timer? _searchDebounce;
  DateTime _startDate = DateTime.now();
  TimeOfDay _startTime = const TimeOfDay(hour: 0, minute: 0);
  DateTime _endDate = DateTime.now().add(const Duration(days: 7));
  TimeOfDay _endTime = const TimeOfDay(hour: 23, minute: 59);

  int? _nextPromId;

  /// The program row this editor writes to (draft saved / resumed).
  String? _savedProgramId;
  int? _confirmedPromId;
  String _statusLabel = 'مسودة — غير مستخدم (بانتظار الاعتماد)';

  /// «صفحة 1», «صفحة 2», … — every line carries its [PromoProgramLine.pageNumber].
  int _pageCount = 1;
  int _activePage = 1;
  final _pageNotes = <int, String>{};

  /// «صفحة 1 • حلواني» — set by double-clicking a page tab.
  final _pageNames = <int, String>{};
  int? _lastTapPage;
  DateTime? _lastTapAt;

  /// «المورد» filter: chosen supplier and its barcodes.
  PromoSupplierOption? _supplier;
  Set<String>? _supplierBarcodes;
  List<PromoSupplierOption>? _supplierOptions;

  /// Unsaved edits since the last «حفظ» / resume.
  bool _isDirty = false;
  bool _loadingSnapshot = false;

  /// «عرض المخالفات فقط»: flagged lines of every page instead of one page.
  bool _violationsOnly = false;

  /// Row briefly highlighted after «الذهاب للصفحة».
  String? _highlightBarcode;
  Timer? _highlightTimer;

  /// Who last saved the open draft (shown in the price audit).
  String? _lastEditedBy;

  /// «بحث بسعر البيع»: exact retail price (±0.01), combined with the text.
  double? _priceFilter;
  final _priceLink = LayerLink();
  final _supplierLink = LayerLink();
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
    _pageTabsScroll.addListener(_updatePageTabsArrows);
    WidgetsBinding.instance
        .addPostFrameCallback((_) => _updatePageTabsArrows());
    _tabs = TabController(length: 2, vsync: this);
    _searchCtrl.addListener(_scheduleSearch);
    _descCtrl.addListener(_markDirty);
    HardwareKeyboard.instance.addHandler(_onEnterAddChecked);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadMeta();
      _warmCache();
      _importSelected(widget.selectedProducts);
    });
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onEnterAddChecked);
    _closePopover();
    _searchDebounce?.cancel();
    _tabs.dispose();
    _descCtrl.dispose();
    _searchCtrl.dispose();
    _bulkPriceCtrl.dispose();
    _bulkPctCtrl.dispose();
    _bulkPriceFocus.dispose();
    _searchFocus.dispose();
    _programScroll.dispose();
    _pageTabsScroll.removeListener(_updatePageTabsArrows);
    _pageTabsScroll.dispose();
    _pageTabsCanScroll.dispose();
    _highlightTimer?.cancel();
    for (final c in _offerCtrls.values) {
      c.dispose();
    }
    for (final node in _lineFocus.values) {
      node.dispose();
    }
    super.dispose();
  }

  /// Enter / Numpad Enter with checked items and no text field focused (e.g.
  /// right after ticking rows) → «إضافة للبرنامج». Text fields keep their own
  /// onSubmitted (search box / bulk price / line prices).
  bool _onEnterAddChecked(KeyEvent event) {
    if (!mounted || event is! KeyDownEvent) return false;
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter) {
      return false;
    }
    if (TopCountdownNotification.claimsKey(event)) return false;
    if (_checked.isEmpty || _busy || _tabs.index != 0) return false;
    if (_popover != null) return false;
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused != null &&
        (focused.widget is EditableText ||
            focused.findAncestorWidgetOfExactType<EditableText>() != null)) {
      return false;
    }
    unawaited(_addChecked());
    return true;
  }

  ProductsLocalCache get _cache => ref.read(productsLocalCacheProvider);

  void _markDirty() {
    if (_loadingSnapshot || _isDirty) return;
    setState(() => _isDirty = true);
  }

  List<PromoProgramLine> _linesOfPage(int page) => [
        for (final line in _lines)
          if (line.pageNumber == page) line
      ];

  void _selectPage(int page) {
    setState(() {
      _activePage = page.clamp(1, _pageCount);
      _violationsOnly = false;
    });
  }

  PromoAuditCheck _auditOf(PromoProgramLine line) => auditPromoPrice(
        retail: line.retailPrice,
        offer: line.offerPrice,
        lastCost: line.lastCost,
      );

  List<PromoProgramLine> get _flaggedLines {
    final flagged = [
      for (final line in _lines)
        if (_auditOf(line).flagged) line,
    ];
    flagged.sort((a, b) => comparePromoAudit(_auditOf(a), _auditOf(b)));
    return flagged;
  }

  /// Switches to [page], scrolls to [barcode]'s row, highlights it and
  /// focuses its offer field.
  void _goToLine(String? barcode, int? page) {
    setState(() {
      _violationsOnly = false;
      if (page != null) _activePage = page.clamp(1, _pageCount);
      _highlightBarcode = barcode;
    });
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _highlightBarcode = null);
    });
    if (barcode == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final index =
          _linesOfPage(_activePage).indexWhere((l) => l.barcode == barcode);
      if (index >= 0 && _programScroll.hasClients) {
        final target =
            (index * 52.0).clamp(0.0, _programScroll.position.maxScrollExtent);
        await _programScroll.animateTo(
          target,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
      if (mounted) _lineFocus[barcode]?.requestFocus();
    });
  }

  /// After a successful bulk add: clear prices / rounding / selection and
  /// the keyword (filters stay), drop stale results, focus the search box.
  void _resetBulkEntryAndFocusSearch() {
    _searchCtrl.clear();
    _searchDebounce?.cancel();
    _searchRequestId++;
    _bulkPriceCtrl.clear();
    _bulkPctCtrl.clear();
    setState(() {
      _round = PromoOfferRound.none;
      _checked.clear();
      _mixedAck = false;
      _searchHits = [];
      _searchNote = null;
      _searching = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _searchFocus.requestFocus();
      // A closing dialog may hand focus back to its opener a frame later.
      Future<void>.delayed(const Duration(milliseconds: 120), () {
        if (mounted && !_searchFocus.hasFocus) _searchFocus.requestFocus();
      });
    });
  }

  /// «+»: next sequential page, which becomes the active workspace.
  void _addPage() {
    setState(() {
      _pageCount++;
      _activePage = _pageCount;
      _isDirty = true;
    });
    _revealLastPageTab();
  }

  /// Deletes [page] (and its lines after confirmation); later pages and
  /// their notes shift down so numbering stays 1…N.
  Future<void> _deletePage(int page) async {
    if (_pageCount <= 1) return;
    final lines = _linesOfPage(page);
    if (lines.isNotEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('حذف صفحة $page؟'),
          content: Text(
            'تحتوي الصفحة على ${lines.length} صنف سيتم حذفها من البرنامج. '
            'يمكنك بدلاً من ذلك نقلها لصفحة أخرى من قائمة كل صنف.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حذف الصفحة وأصنافها'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    setState(() {
      for (final line in lines) {
        _offerCtrls.remove(line.barcode)?.dispose();
        _lineFocus.remove(line.barcode)?.dispose();
      }
      _lines.removeWhere((line) => line.pageNumber == page);
      for (final line in _lines) {
        if (line.pageNumber > page) line.pageNumber--;
      }
      Map<int, String> shift(Map<int, String> source) => {
            for (final entry in source.entries)
              if (entry.key != page)
                entry.key > page ? entry.key - 1 : entry.key: entry.value,
          };
      final notes = shift(_pageNotes);
      final names = shift(_pageNames);
      _pageNotes
        ..clear()
        ..addAll(notes);
      _pageNames
        ..clear()
        ..addAll(names);
      _pageCount--;
      if (_activePage >= page && _activePage > 1) _activePage--;
      _activePage = _activePage.clamp(1, _pageCount);
      _isDirty = true;
    });
  }

  void _moveLine(PromoProgramLine line, int page) {
    if (page == line.pageNumber) return;
    setState(() {
      line.pageNumber = page;
      _isDirty = true;
    });
    _toast('تم نقل «${line.name}» إلى صفحة $page');
  }

  /// Tab label: «صفحة 1 (5)» or «صفحة 1 • حلواني (5)».
  String _pageLabel(int page, {int? count}) {
    final name = _pageNames[page];
    final base = name == null ? 'صفحة $page' : 'صفحة $page • $name';
    return count == null ? base : '$base ($count)';
  }

  /// Double-click on a page tab (no tap delay: two pointer-downs ≤ 350ms).
  void _onPageTabPointerDown(int page) {
    final now = DateTime.now();
    final last = _lastTapAt;
    final isDouble = _lastTapPage == page &&
        last != null &&
        now.difference(last) <= const Duration(milliseconds: 350);
    _lastTapPage = isDouble ? null : page;
    _lastTapAt = isDouble ? null : now;
    if (isDouble && !_busy) unawaited(_renamePage(page));
  }

  /// Enter saves, Esc cancels, an empty name clears back to «صفحة N».
  Future<void> _renamePage(int page) async {
    final current = _pageNames[page] ?? '';
    final ctrl = TextEditingController(text: current)
      ..selection = TextSelection(baseOffset: 0, extentOffset: current.length);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('promo-page-rename-dialog'),
        title: Text('تسمية صفحة $page'),
        content: SizedBox(
          width: 320,
          child: TextField(
            key: const Key('promo-page-rename-field'),
            controller: ctrl,
            autofocus: true,
            maxLength: 40,
            decoration: const InputDecoration(
              hintText: 'مثال: حلواني، أطياب…',
              helperText: 'اتركه فارغاً للرجوع إلى «صفحة رقم»',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onSubmitted: (value) => Navigator.pop(ctx, value),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('حفظ الاسم'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (result == null || !mounted) return;
    final name = result.trim();
    if (name == (_pageNames[page] ?? '')) return;
    setState(() {
      if (name.isEmpty) {
        _pageNames.remove(page);
      } else {
        _pageNames[page] = name;
      }
      _isDirty = true;
    });
  }

  Future<void> _editPageNote(int page) async {
    final ctrl = TextEditingController(text: _pageNotes[page] ?? '');
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('ملاحظة للصفحة $page'),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: ctrl,
            autofocus: true,
            minLines: 2,
            maxLines: 5,
            decoration: const InputDecoration(
              hintText: 'مثال: الضحى تصميم خاص أو ملاحظة للمصمم...',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          if ((_pageNotes[page] ?? '').isNotEmpty)
            TextButton(
              onPressed: () => Navigator.pop(ctx, ''),
              child: const Text('مسح الملاحظة',
                  style: TextStyle(color: Colors.red)),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('حفظ الملاحظة'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (result == null || !mounted) return;
    setState(() {
      final text = result.trim();
      if (text.isEmpty) {
        _pageNotes.remove(page);
      } else {
        _pageNotes[page] = text;
      }
      _isDirty = true;
    });
  }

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

  /// [offer] 0 = «0.00» line, priced inline later (never activated as 0).
  void _rememberLine(Product product, double offer) {
    final barcode = (product.barcode ?? '').trim();
    if (barcode.isEmpty || product.price <= 0) return;
    if (_lines.any((line) => line.barcode == barcode)) return;
    if (offer < 0 || offer >= product.price) return;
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
      pageNumber: _activePage,
    );
    if (offer > 0 && line.isBelowCost) line.acceptedBelowCostOffer = offer;
    _offerCtrls[barcode] = TextEditingController(
      text: offer > 0 ? offer.toStringAsFixed(2) : '',
    );
    _lineFocus[barcode] = FocusNode();
    _lines.add(line);
  }

  /// True when at least one line was added. [zeroPrice]: add at «0.00»
  /// for inline pricing — no price check and no below-cost dialog.
  Future<bool> _addProducts(
    List<Product> products,
    double Function(Product product) priceOf, {
    bool zeroPrice = false,
  }) async {
    final ready = <({Product product, double offer})>[];
    var skipped = 0;
    var duplicates = 0;
    for (final product in products) {
      final offer = zeroPrice ? 0.0 : priceOf(product);
      if ((product.barcode ?? '').isEmpty ||
          product.price <= 0 ||
          (!zeroPrice && offer <= 0) ||
          offer >= product.price) {
        skipped++;
        continue;
      }
      if (_lines.any((line) => line.barcode == product.barcode)) {
        duplicates++;
        continue;
      }
      ready.add((product: product, offer: offer));
    }
    if (ready.isEmpty) {
      _toast(skipped > 0
          ? 'لا أصناف بسعر عرض أقل من سعر البيع'
          : 'الأصناف موجودة بالفعل في البرنامج (صنف واحد لكل البرنامج)');
      return false;
    }
    final below = [
      for (final row in ready)
        if (row.offer > 0 &&
            row.product.lastCost != null &&
            row.product.lastCost! > 0 &&
            row.offer < row.product.lastCost!)
          row,
    ];
    if (below.isNotEmpty) {
      final ok = await _confirmBelowCost(below);
      if (!ok || !mounted) {
        _bulkPriceFocus.requestFocus();
        return false;
      }
    }
    setState(() {
      for (final row in ready) {
        _rememberLine(row.product, row.offer);
      }
      _checked.clear();
      _mixedAck = false;
      _isDirty = true;
    });
    if (zeroPrice) {
      _toast('تمت إضافة ${ready.length} صنف لصفحة $_activePage بسعر عرض 0.00 — '
          'أدخل سعر كل صنف في جدول أصناف البرنامج'
          '${duplicates > 0 ? ' (تخطي $duplicates صنف موجود بالفعل)' : ''}');
    } else if (skipped > 0) {
      _toast('تمت الإضافة مع تخطي $skipped صنف لأن سعر العرض ليس أقل من البيع');
    } else if (duplicates > 0) {
      _toast('تمت الإضافة لصفحة $_activePage — تخطي $duplicates صنف موجود '
          'بالفعل في صفحة أخرى');
    }
    return true;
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

  /// Applies the typed «العرض»; false when it was rejected (row keeps focus).
  /// An empty box on a row still at 0.00 is left for later and counts as ok.
  Future<bool> _commitLinePrice(PromoProgramLine line) async {
    final ctrl = _offerCtrls[line.barcode];
    if (ctrl == null) return false;
    final previous = line.offerPrice;
    if (ctrl.text.trim().isEmpty && previous <= 0) return true;
    final next = double.tryParse(ctrl.text.replaceAll(',', '')) ?? 0;
    if (next <= 0 || next >= line.retailPrice) {
      _toast('سعر العرض يجب أن يكون أقل من سعر البيع');
      ctrl.text = previous > 0 ? previous.toStringAsFixed(2) : '';
      _selectAllOffer(line.barcode);
      return false;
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
      if (!mounted) return false;
      if (!ok) {
        ctrl.text = previous > 0 ? previous.toStringAsFixed(2) : '';
        _lineFocus[line.barcode]?.requestFocus();
        _selectAllOffer(line.barcode);
        return false;
      }
      line.acceptedBelowCostOffer = next;
    } else if (!below) {
      line.acceptedBelowCostOffer = null;
    }
    setState(() {
      line.offerPrice = next;
      _isDirty = true;
    });
    return true;
  }

  /// Enter in a row's «العرض»: apply it, then jump to the next row's
  /// «العرض» with its text selected. On the last row Enter only applies.
  Future<void> _submitLinePrice(PromoProgramLine line) async {
    if (TopCountdownNotification.suppressesSubmit) return;
    final ok = await _commitLinePrice(line);
    if (!ok || !mounted) return;
    final lines = _shownProgramLines;
    final index = lines.indexWhere((l) => l.barcode == line.barcode);
    if (index < 0 || index + 1 >= lines.length) {
      _selectAllOffer(line.barcode);
      return;
    }
    _focusOfferAt(index + 1);
  }

  void _focusOfferAt(int index) {
    final lines = _shownProgramLines;
    if (index < 0 || index >= lines.length) return;
    final barcode = lines[index].barcode;
    final node = _lineFocus[barcode];
    if (node == null) return;

    void focusAndSelect() {
      if (!mounted) return;
      node.requestFocus();
      _selectAllOffer(barcode);
      final ctx = node.context;
      if (ctx != null) {
        unawaited(Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 120),
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ));
      }
    }

    if (node.context != null) {
      focusAndSelect();
      return;
    }
    // Row not built yet (below the fold of the lazy list): scroll to it.
    if (_programScroll.hasClients) {
      _programScroll.jumpTo(
        (index * 52.0).clamp(0.0, _programScroll.position.maxScrollExtent),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => focusAndSelect());
  }

  /// Selects the whole «العرض» text now and again after focus settles
  /// (gaining focus may move the caret to the end).
  void _selectAllOffer(String barcode) {
    void select() {
      final ctrl = _offerCtrls[barcode];
      if (ctrl == null) return;
      ctrl.selection =
          TextSelection(baseOffset: 0, extentOffset: ctrl.text.length);
    }

    select();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) select();
    });
  }

  void _removeLine(String barcode) {
    setState(() {
      _lines.removeWhere((line) => line.barcode == barcode);
      _offerCtrls.remove(barcode)?.dispose();
      _lineFocus.remove(barcode)?.dispose();
      _isDirty = true;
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
      _isDirty = true;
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
      _isDirty = true;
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
    final supplierBarcodes = _supplier == null ? null : _supplierBarcodes;
    if (_supplier != null && supplierBarcodes == null) return out;
    for (final product in source) {
      if (supplierBarcodes != null &&
          !supplierBarcodes.contains(product.barcode)) {
        continue;
      }
      if (!_matchesStock(product) ||
          !_matchesUnit(product) ||
          !matchesExactPrice(product.price, _priceFilter) ||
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
        _supplier != null ||
        _priceFilter != null ||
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
      if (_cache.isReady && (_supplier == null || _supplierBarcodes != null)) {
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
          exactPrice: _priceFilter,
          supplierNo: _supplier?.supplierNo,
        );
        hits = [
          for (final product in hits)
            if (_matchesUnit(product)) product
        ];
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

  void _submitBulkFromKeyboard() {
    if (TopCountdownNotification.suppressesSubmit) return;
    unawaited(_addChecked());
  }

  Future<void> _addChecked() async {
    final selected = _checkedProducts;
    if (selected.isEmpty) {
      _toast('حدد صنفاً واحداً على الأقل');
      return;
    }
    final fixed = double.tryParse(_bulkPriceCtrl.text.replaceAll(',', ''));
    final pct = double.tryParse(_bulkPctCtrl.text.replaceAll(',', ''));
    if (_bulkPriceCtrl.text.trim().isEmpty && _bulkPctCtrl.text.trim().isEmpty) {
      // Both empty: add at 0.00 and price each line in «أصناف البرنامج».
      final added = await _addProducts(selected, (_) => 0, zeroPrice: true);
      if (added && mounted) _resetBulkEntryAndFocusSearch();
      return;
    }
    if ((fixed == null || fixed <= 0) && (pct == null || pct <= 0)) {
      _toast('أدخل سعر العرض الموحد أو نسبة الخصم');
      _bulkPriceFocus.requestFocus();
      return;
    }
    final added = await _addProducts(selected, (product) {
      if (fixed != null && fixed > 0) return fixed;
      return promoRoundedOffer(product.price, pct!, _round);
    });
    if (added && mounted) _resetBulkEntryAndFocusSearch();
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
    final program = await _service.loadSnapshot(id);
    final source = program?.lines ?? const <PromoProgramLine>[];
    if (source.isEmpty) {
      _toast('البرنامج لا يحتوي أصنافاً');
      return;
    }
    final products = <Product>[];
    final offers = <String, double>{};
    for (final line in source) {
      final barcode = line.barcode;
      if (barcode.isEmpty) continue;
      offers[barcode] = line.offerPrice;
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
              id: line.productId ?? barcode,
              name: line.name,
              price: line.retailPrice,
              barcode: barcode,
              lastCost: line.lastCost,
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

  /// Display name for the audit trail: the shift's staff member, else the
  /// signed-in account.
  String? get _actorName {
    final staff = ref.read(staffSessionProvider);
    final staffName = staff?.name.trim();
    if (staffName != null && staffName.isNotEmpty) return staffName;
    final fullName =
        ref.read(userProfileProvider).valueOrNull?.fullName?.trim();
    if (fullName != null && fullName.isNotEmpty) return fullName;
    return null;
  }

  /// Re-reads retail `price` and `last_cost` for every line (all pages)
  /// right before the audit. Returns a note for the audit dialog.
  Future<String> _refreshLivePrices() async {
    try {
      final live = await _service.fetchLivePrices(
        _lines.map((line) => line.barcode),
      );
      var changed = 0;
      for (final line in _lines) {
        final fresh = live[line.barcode];
        if (fresh == null) continue;
        var touched = false;
        if (fresh.price > 0 &&
            promoRound2(fresh.price) != promoRound2(line.retailPrice)) {
          line.retailPrice = fresh.price;
          touched = true;
        }
        if (fresh.stock != null) line.stock = fresh.stock!;
        final cost = fresh.lastCost;
        if (cost != null &&
            (line.lastCost == null ||
                promoRound2(cost) != promoRound2(line.lastCost!))) {
          line.lastCost = cost;
          line.costPrice = cost;
          touched = true;
        }
        if (touched) changed++;
      }
      if (changed > 0 && mounted) setState(() => _isDirty = true);
      return changed > 0
          ? 'تم تحديث سعر البيع / آخر تكلفة لـ $changed صنف من أحدث البيانات قبل الفحص'
          : 'تم التحقق من أحدث سعر بيع وآخر تكلفة لـ ${live.length} من ${_lines.length} صنف';
    } catch (e) {
      return 'تعذر تحديث الأسعار ($e) — تم الفحص بالأسعار المحفوظة في البرنامج';
    }
  }

  /// «المخزون» of a reopened draft / approved program: saved snapshots and
  /// item rows carry an old (or no) stock, so read it live. Not an edit.
  Future<void> _refreshLineStock() async {
    if (_lines.isEmpty) return;
    final wanted = [for (final line in _lines) line];
    try {
      final live = await _service.fetchLivePrices(
        wanted.map((line) => line.barcode),
      );
      if (!mounted) return;
      setState(() {
        for (final line in wanted) {
          final stock = live[line.barcode]?.stock;
          if (stock != null) line.stock = stock;
        }
      });
    } catch (_) {
      // Keep the saved values; the audit gate refreshes again before approval.
    }
  }

  void _applyAuditEdits(Map<String, double> edits) {
    if (edits.isEmpty) return;
    setState(() {
      for (final line in _lines) {
        final next = edits[line.barcode];
        if (next == null) continue;
        line.offerPrice = next;
        _offerCtrls[line.barcode]?.text = next.toStringAsFixed(2);
        if (!line.isBelowCost) line.acceptedBelowCostOffer = null;
      }
      _isDirty = true;
    });
  }

  Future<bool> _confirmCleanApproval() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('اعتماد وتنشيط البرنامج'),
        content: Text(
          'تم فحص ${_lines.length} صنف في $_pageCount صفحة — لا توجد أصناف '
          'أقل من التكلفة أو بخصم ≥ 50%.\n'
          'سيتم إرسال البرنامج إلى فوجيتسو (الكاشير).',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.verified_rounded),
            label: const Text('اعتماد وتنشيط العرض'),
          ),
        ],
      ),
    );
    return ok == true;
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

  bool get _canApprove => ref.read(canApprovePromotionsProvider);

  /// Whether «حفظ» may update [_savedProgramId] in place.
  String _savedStatus = 'draft';

  /// «حفظ»: a مسودة in Supabase only — partial programs welcome; nothing is
  /// sent to Fujitsu until «اعتماد وتنشيط الترويج».
  Future<bool> _save({bool quiet = false}) async {
    _syncOffersFromFields();
    setState(() {
      _busy = true;
      _banner = null;
    });
    try {
      final id = await _service.saveDraft(
        programId: _savedProgramId,
        description: _descCtrl.text,
        startAt: _combine(_startDate, _startTime),
        endAt: _combine(_endDate, _endTime),
        items: _lines,
        pageCount: _pageCount,
        pageNotes: _pageNotes,
        pageNames: _pageNames,
        editedBy: _actorName,
      );
      if (!mounted) return false;
      setState(() {
        _lastEditedBy = _actorName ?? _lastEditedBy;
        _savedProgramId = id;
        _savedStatus = 'draft';
        _statusLabel = 'مسودة — غير مستخدم (بانتظار الاعتماد)';
        _isDirty = false;
      });
      if (!quiet) {
        _toast('تم حفظ المسودة بنجاح — يمكنك إكمالها لاحقاً من '
            '"برامج الترويج المحفوظة"');
      }
      return true;
    } catch (e) {
      _toast('تعذر حفظ المسودة: $e');
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// «اعتماد وتنشيط الترويج»: saves the draft, writes its item rows and
  /// queues the one Fujitsu write. Needs [canApprovePromotionsProvider]
  /// (the server checks the same grant).
  Future<void> _approve() async {
    if (!_canApprove) {
      _toast(_approveLockedMessage);
      return;
    }
    _syncOffersFromFields();
    if (_lines.isEmpty) {
      _toast('أضف صنفاً واحداً على الأقل');
      return;
    }

    // «فحص الأسعار قبل الاعتماد»: fresh prices, then every page is audited.
    setState(() => _busy = true);
    final refreshNote = await _refreshLivePrices();
    if (!mounted) return;
    setState(() => _busy = false);

    var belowOverrides = 0;
    var extremeOverrides = 0;
    if (_flaggedLines.isEmpty) {
      if (!await _confirmCleanApproval() || !mounted) return;
    } else {
      final outcome = await showPromoPriceAuditDialog(
        context,
        lines: _lines,
        description: _descCtrl.text,
        preparedBy: _lastEditedBy,
        refreshNote: refreshNote,
      );
      if (!mounted || outcome == null) return;
      _applyAuditEdits(outcome.edits);
      switch (outcome.action) {
        case PromoAuditAction.saveOnly:
          await _save();
          return;
        case PromoAuditAction.backToEdit:
          setState(() => _violationsOnly = _flaggedLines.isNotEmpty);
          return;
        case PromoAuditAction.goToItem:
          _goToLine(outcome.barcode, outcome.page);
          return;
        case PromoAuditAction.approve:
          final remaining = _flaggedLines;
          if (remaining.any((line) => _auditOf(line).isInvalid)) {
            _toast('يوجد سعر عرض غير صالح — صححه قبل الاعتماد');
            return;
          }
          for (final line in remaining) {
            if (line.isBelowCost) line.acceptedBelowCostOffer = line.offerPrice;
          }
          belowOverrides = outcome.belowCostRemaining;
          extremeOverrides = outcome.extremeRemaining;
      }
    }
    await _submitApproval(
      belowCostOverrides: belowOverrides,
      extremeDiscountOverrides: extremeOverrides,
    );
  }

  /// Saves the draft, writes the item rows and queues the Fujitsu write —
  /// only reached past the price audit.
  Future<void> _submitApproval({
    required int belowCostOverrides,
    required int extremeDiscountOverrides,
  }) async {
    if (PromoProgramService.editableStatuses.contains(_savedStatus) ||
        _savedProgramId == null) {
      if (!await _save(quiet: true) || !mounted) return;
    }
    final id = _savedProgramId;
    if (id == null) return;
    setState(() {
      _busy = true;
      _banner = null;
    });
    try {
      await _service.approve(
        programId: id,
        description: _descCtrl.text,
        startAt: _combine(_startDate, _startTime),
        endAt: _combine(_endDate, _endTime),
        items: _lines,
        approvedBy: _actorName,
        belowCostOverrides: belowCostOverrides,
        extremeDiscountOverrides: extremeDiscountOverrides,
      );
      if (mounted) setState(() => _savedStatus = 'pending_fujitsu');
      _toast('جاري الاعتماد والكتابة إلى فوجيتسو عبر الجسر المحلي…');
      final approved = await _service.waitForApprove(id);
      final promNo = approved['fujitsu_prom_id'];
      if (!mounted) return;
      setState(() {
        _savedProgramId = id;
        _savedStatus = 'approved';
        _isDirty = false;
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
      try {
        final row = await _service.getProgram(id);
        if (mounted && row != null) {
          setState(() => _savedStatus = '${row['status'] ?? _savedStatus}');
        }
      } catch (_) {}
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// «فتح في مجلة العروض»: the editor as it is now (unsaved edits included),
  /// pre-selected as program 1; more programs can be added in the studio.
  Future<void> _openMagazine() async {
    _syncOffersFromFields();
    final source = MagazineProgramSource(
      id: _savedProgramId ?? 'current',
      description: _descCtrl.text,
      lines: List<PromoProgramLine>.from(_lines),
      fujitsuPromId: _confirmedPromId,
      pageCount: _pageCount,
      pageNotes: Map<int, String>.from(_pageNotes),
      pageNames: Map<int, String>.from(_pageNames),
      startAt: _combine(_startDate, _startTime),
      endAt: _combine(_endDate, _endTime),
    );
    if (magazineProductsFromLines(source.lines).products.isEmpty) {
      _toast('لا توجد أصناف صالحة لفتح المجلة');
      return;
    }
    await showPromotionalMagazineGenerator(
      context,
      products: const [],
      programs: [source],
    );
  }

  Future<void> _openSavedInMagazine(Map<String, dynamic> row) async {
    final program = await _service.loadSnapshot('${row['id']}');
    if (!mounted) return;
    if (program == null ||
        magazineProductsFromLines(program.lines).products.isEmpty) {
      _toast('البرنامج لا يحتوي أصنافاً صالحة');
      return;
    }
    await showPromotionalMagazineGenerator(
      context,
      products: const [],
      programs: [MagazineProgramSource.fromSnapshot(program)],
    );
  }

  void _disposeLineControllers() {
    for (final c in _offerCtrls.values) {
      c.dispose();
    }
    for (final node in _lineFocus.values) {
      node.dispose();
    }
    _offerCtrls.clear();
    _lineFocus.clear();
  }

  /// Puts [snapshot] into the editor. Non-editable programs (already sent
  /// to Fujitsu) open as a new draft copy.
  void _applySnapshot(PromoProgramSnapshot snapshot, {required bool asCopy}) {
    _loadingSnapshot = true;
    try {
      _disposeLineControllers();
      _lines
        ..clear()
        ..addAll(snapshot.lines);
      for (final line in _lines) {
        _offerCtrls[line.barcode] = TextEditingController(
          text: line.offerPrice > 0 ? line.offerPrice.toStringAsFixed(2) : '',
        );
        _lineFocus[line.barcode] = FocusNode();
      }
      _pageNotes
        ..clear()
        ..addAll(snapshot.pageNotes);
      _pageNames
        ..clear()
        ..addAll(snapshot.pageNames);
      _pageCount = snapshot.pageCount;
      _activePage = 1;
      _descCtrl.text = snapshot.description;
      _startDate = snapshot.startAt;
      _startTime = TimeOfDay.fromDateTime(snapshot.startAt);
      _endDate = snapshot.endAt;
      _endTime = TimeOfDay.fromDateTime(snapshot.endAt);
      _checked.clear();
      _savedProgramId = asCopy ? null : snapshot.id;
      _savedStatus = asCopy ? 'draft' : snapshot.status;
      _confirmedPromId = asCopy ? null : snapshot.fujitsuPromId;
      _statusLabel = asCopy || snapshot.isEditable
          ? 'مسودة — غير مستخدم (بانتظار الاعتماد)'
          : 'معتمد ومنشط';
      _banner = asCopy
          ? 'تم فتح نسخة جديدة من برنامج معتمد كمسودة — الأصل في فوجيتسو لم يتغير'
          : null;
      _isDirty = asCopy;
      _lastEditedBy = asCopy ? null : snapshot.lastEditedBy;
      _violationsOnly = false;
      _highlightBarcode = null;
    } finally {
      _loadingSnapshot = false;
    }
  }

  /// «فتح واستكمال التعديل» (or «فتح كنسخة جديدة» for sent programs).
  Future<void> _resume(Map<String, dynamic> row,
      {bool thenApprove = false}) async {
    if (_isDirty && !await _confirmLeave(discard: true)) return;
    setState(() => _busy = true);
    try {
      final snapshot = await _service.loadSnapshot('${row['id']}');
      if (!mounted) return;
      if (snapshot == null) {
        _toast('البرنامج غير موجود');
        return;
      }
      setState(() => _applySnapshot(snapshot, asCopy: !snapshot.isEditable));
      unawaited(_refreshLineStock());
      _tabs.animateTo(0);
      _toast(snapshot.isEditable
          ? 'تم فتح المسودة — ${snapshot.pageCount} صفحة • '
              '${snapshot.lines.length} صنف'
          : 'تم فتح نسخة جديدة من البرنامج');
    } catch (e) {
      _toast('تعذر فتح البرنامج: $e');
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (thenApprove && mounted) await _approve();
  }

  /// Empty editor for a new program (after confirming unsaved edits).
  Future<void> _newProgram() async {
    if (_isDirty && !await _confirmLeave(discard: true)) return;
    setState(() {
      _applySnapshot(
        PromoProgramSnapshot(
          id: '',
          description: '',
          status: 'draft',
          startAt: DateTime(
              DateTime.now().year, DateTime.now().month, DateTime.now().day),
          endAt: DateTime.now().add(const Duration(days: 7)),
          pageCount: 1,
          pageNotes: const {},
          lines: const [],
        ),
        asCopy: true,
      );
      _banner = null;
      _isDirty = false;
    });
    _tabs.animateTo(0);
  }

  /// «هل تريد حفظ التعديلات كمسودة قبل الخروج؟» — true when it is fine to
  /// continue (saved, or the user chose to discard).
  Future<bool> _confirmLeave({bool discard = false}) async {
    if (!_isDirty) return true;
    final choice = await showDialog<_LeaveChoice>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('هل تريد حفظ التعديلات كمسودة قبل الخروج؟'),
        content: Text(
          'لديك تعديلات غير محفوظة: ${_lines.length} صنف في $_pageCount صفحة.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, _LeaveChoice.cancel),
            child: const Text('إلغاء'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, _LeaveChoice.leave),
            child: const Text('خروج بدون حفظ',
                style: TextStyle(color: Colors.red)),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(ctx, _LeaveChoice.saveAndLeave),
            icon: const Icon(Icons.save_rounded),
            label: const Text('حفظ كمسودة والخروج'),
          ),
        ],
      ),
    );
    switch (choice) {
      case _LeaveChoice.saveAndLeave:
        return _save();
      case _LeaveChoice.leave:
        if (discard) setState(() => _isDirty = false);
        return true;
      case _LeaveChoice.cancel:
      case null:
        return false;
    }
  }

  Future<void> _leaveScreen() async {
    if (!await _confirmLeave() || !mounted) return;
    Navigator.of(context).pop();
  }

  Future<void> _onTabTap(int index) async {
    if (index != 1) return;
    if (_isDirty) {
      _tabs.index = 0;
      if (!await _confirmLeave() || !mounted) return;
      _tabs.animateTo(1);
    }
    await _loadSaved();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final df = DateFormat('yyyy/MM/dd');
    ref.watch(canApprovePromotionsProvider);
    return PopScope(
      canPop: !_isDirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_leaveScreen());
      },
      child: Directionality(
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
                        const Icon(Icons.check_circle,
                            color: Color(0xFF059669)),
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
              onPressed: _busy ? null : () => unawaited(_leaveScreen()),
              icon: const Icon(Icons.arrow_forward_rounded),
              label: const Text('رجوع لإدارة المنتجات'),
            ),
            const SizedBox(width: 8),
            const Text(
              'ترويج صنف',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
            ),
            if (_isDirty)
              const Padding(
                padding: EdgeInsetsDirectional.only(start: 8),
                child: Tooltip(
                  message: 'تعديلات غير محفوظة',
                  child: Icon(Icons.circle, size: 10, color: Color(0xFFF59E0B)),
                ),
              ),
            const SizedBox(width: 8),
            TextButton.icon(
              onPressed: _busy ? null : () => unawaited(_newProgram()),
              icon: const Icon(Icons.add_box_outlined, size: 18),
              label: const Text('برنامج جديد'),
            ),
            const Spacer(),
            SizedBox(
              width: 360,
              child: TabBar(
                controller: _tabs,
                onTap: (index) => unawaited(_onTabTap(index)),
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
                Expanded(
                    flex: 55, child: _searchPane(palette, uniform, checked)),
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
          key: const Key('promo-search-field'),
          controller: _searchCtrl,
          focusNode: _searchFocus,
          onSubmitted: (_) {
            if (TopCountdownNotification.suppressesSubmit) {
              _searchFocus.requestFocus();
            } else if (_checked.isNotEmpty && !_busy) {
              unawaited(_addChecked());
            } else {
              _searchFocus.requestFocus();
            }
          },
          decoration: InputDecoration(
            hintText: 'بحث فوري بالاسم أو الباركود أو كود الصنف',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _supplierAnchor(),
                _priceAnchor(),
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
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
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
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                        ],
                        onSubmitted: (_) => _submitBulkFromKeyboard(),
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
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                        ],
                        onSubmitted: (_) => _submitBulkFromKeyboard(),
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
    final flagged = _flaggedLines;
    final violationsMode = _violationsOnly && flagged.isNotEmpty;
    final pageLines = violationsMode ? flagged : _linesOfPage(_activePage);
    _shownProgramLines = pageLines;
    final note = violationsMode ? null : _pageNotes[_activePage];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              'أصناف البرنامج (${_lines.length})',
              style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
            ),
            const SizedBox(width: 8),
            if (flagged.isNotEmpty || _violationsOnly)
              FilterChip(
                key: const Key('promo-violations-only'),
                visualDensity: VisualDensity.compact,
                selected: violationsMode,
                showCheckmark: false,
                selectedColor: const Color(0xFFFEE2E2),
                avatar: Icon(
                  Icons.report_gmailerrorred_rounded,
                  size: 16,
                  color: flagged.isEmpty
                      ? const Color(0xFF15803D)
                      : const Color(0xFFB91C1C),
                ),
                label: Text(
                  'عرض المخالفات فقط (${flagged.length})',
                  style: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.w800),
                ),
                onSelected: (value) => setState(() => _violationsOnly = value),
              ),
            const Spacer(),
            Container(
              key: const Key('promo-active-page-badge'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
              decoration: BoxDecoration(
                color: palette.accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                violationsMode
                    ? 'المخالفات في كل الصفحات'
                    : 'أنت الآن في ${_pageLabel(_activePage)}',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 12,
                  color: palette.accent,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        _pageStrip(palette),
        if (note != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Material(
              color: const Color(0xFFFFFBEB),
              borderRadius: BorderRadius.circular(6),
              child: InkWell(
                key: const Key('promo-page-note-strip'),
                borderRadius: BorderRadius.circular(6),
                onTap: () => _editPageNote(_activePage),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Row(
                    children: [
                      const Icon(Icons.sticky_note_2_outlined,
                          size: 16, color: Color(0xFFB45309)),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'ملاحظة صفحة $_activePage: $note',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF92400E),
                          ),
                        ),
                      ),
                      const Icon(Icons.edit_outlined,
                          size: 14, color: Color(0xFFB45309)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        const SizedBox(height: 4),
        _tableHead(_programCols),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: palette.border),
              borderRadius: const BorderRadius.vertical(
                bottom: Radius.circular(8),
              ),
            ),
            child: pageLines.isEmpty
                ? Center(
                    child: Text(
                      'صفحة $_activePage فارغة — حدد أصنافاً من البحث ثم '
                      'أضفها بسعر العرض',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: palette.muted),
                    ),
                  )
                : ListView.builder(
                    controller: _programScroll,
                    itemCount: pageLines.length,
                    itemBuilder: (context, index) => _programRow(
                      pageLines[index],
                      palette,
                      showPage: violationsMode,
                    ),
                  ),
          ),
        ),
      ],
    );
  }

  /// «صفحة 1 (6)» tabs (scrollable, with arrows / wheel / mouse drag), the
  /// pinned «+» and «ملاحظة للصفحة».
  Widget _pageStrip(AppPalette palette) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return SizedBox(
      height: 38,
      child: Row(
        children: [
          ValueListenableBuilder<({bool back, bool forward})>(
            valueListenable: _pageTabsCanScroll,
            builder: (context, can, child) => _pageScrollArrow(
              key: const Key('promo-pages-scroll-start'),
              icon: rtl ? Icons.chevron_right_rounded : Icons.chevron_left_rounded,
              tooltip: 'الصفحات السابقة',
              enabled: can.back,
              delta: -_pageTabsScrollStep,
            ),
          ),
          Expanded(
            child: NotificationListener<ScrollMetricsNotification>(
              onNotification: (_) {
                _updatePageTabsArrows();
                return false;
              },
              child: Listener(
                onPointerSignal: _onPageTabsWheel,
                child: ScrollConfiguration(
                  behavior: ScrollConfiguration.of(context).copyWith(
                    dragDevices: const {
                      PointerDeviceKind.touch,
                      PointerDeviceKind.mouse,
                      PointerDeviceKind.trackpad,
                      PointerDeviceKind.stylus,
                    },
                    scrollbars: false,
                  ),
                  child: ListView(
                    key: const Key('promo-page-tabs'),
                    controller: _pageTabsScroll,
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (var page = 1; page <= _pageCount; page++)
                        _pageChip(page, palette),
                    ],
                  ),
                ),
              ),
            ),
          ),
          ValueListenableBuilder<({bool back, bool forward})>(
            valueListenable: _pageTabsCanScroll,
            builder: (context, can, child) => _pageScrollArrow(
              key: const Key('promo-pages-scroll-end'),
              icon: rtl ? Icons.chevron_left_rounded : Icons.chevron_right_rounded,
              tooltip: 'الصفحات التالية',
              enabled: can.forward,
              delta: _pageTabsScrollStep,
            ),
          ),
          const SizedBox(width: 4),
          Center(child: _addPageButton()),
          const SizedBox(width: 4),
          TextButton.icon(
            key: const Key('promo-page-note'),
            onPressed: _busy ? null : () => _editPageNote(_activePage),
            icon: const Icon(Icons.note_alt_outlined, size: 18),
            label: const Text('ملاحظة للصفحة'),
          ),
        ],
      ),
    );
  }

  static const _pageTabsScrollStep = 200.0;

  void _updatePageTabsArrows() {
    if (!_pageTabsScroll.hasClients) return;
    final p = _pageTabsScroll.position;
    if (!p.hasContentDimensions) return;
    final next = (
      back: p.pixels > p.minScrollExtent + 0.5,
      forward: p.pixels < p.maxScrollExtent - 0.5,
    );
    if (next != _pageTabsCanScroll.value) _pageTabsCanScroll.value = next;
  }

  void _scrollPageTabsBy(double delta) {
    if (!_pageTabsScroll.hasClients) return;
    final p = _pageTabsScroll.position;
    final target =
        (p.pixels + delta).clamp(p.minScrollExtent, p.maxScrollExtent);
    unawaited(_pageTabsScroll.animateTo(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    ));
  }

  /// Mouse wheel over the tabs scrolls them sideways (not the page).
  void _onPageTabsWheel(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_pageTabsScroll.hasClients) return;
    final p = _pageTabsScroll.position;
    if (p.maxScrollExtent <= 0) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (e) {
      final scroll = e as PointerScrollEvent;
      final delta = scroll.scrollDelta.dy != 0
          ? scroll.scrollDelta.dy
          : scroll.scrollDelta.dx;
      _pageTabsScroll.jumpTo(
        (p.pixels + delta).clamp(p.minScrollExtent, p.maxScrollExtent),
      );
    });
  }

  /// Shows the last (newly added) page tab.
  void _revealLastPageTab() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pageTabsScroll.hasClients) return;
      unawaited(_pageTabsScroll.animateTo(
        _pageTabsScroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      ));
    });
  }

  Widget _pageScrollArrow({
    required Key key,
    required IconData icon,
    required String tooltip,
    required bool enabled,
    required double delta,
  }) {
    const ink = Color(0xFF0F3D6B);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: AnimatedOpacity(
        opacity: enabled ? 1 : 0.35,
        duration: const Duration(milliseconds: 150),
        child: Tooltip(
          message: tooltip,
          child: Material(
            color: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: const BorderSide(color: Color(0xFFCBD5E1)),
            ),
            child: InkWell(
              key: key,
              borderRadius: BorderRadius.circular(8),
              hoverColor: ink.withValues(alpha: 0.08),
              mouseCursor: enabled
                  ? SystemMouseCursors.click
                  : SystemMouseCursors.basic,
              onTap: enabled ? () => _scrollPageTabsBy(delta) : null,
              child: SizedBox(
                width: 28,
                height: 28,
                child: Icon(icon, size: 20, color: ink),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Solid navy pill with explicit colors so no inherited icon/button theme
  /// can blend it into the header.
  Widget _addPageButton() {
    const navy = Color(0xFF0F3D6B);
    final enabled = !_busy;
    return Tooltip(
      message: 'إضافة صفحة جديدة',
      child: Material(
        color: enabled ? navy : navy.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: const Key('promo-add-page'),
          borderRadius: BorderRadius.circular(10),
          mouseCursor: enabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          hoverColor: Colors.white.withValues(alpha: 0.16),
          splashColor: Colors.white.withValues(alpha: 0.24),
          onTap: enabled ? _addPage : null,
          child: const SizedBox(
            width: 34,
            height: 34,
            child: Icon(Icons.add_rounded, size: 20, color: Colors.white),
          ),
        ),
      ),
    );
  }

  Widget _pageChip(int page, AppPalette palette) {
    final selected = page == _activePage;
    final count = _linesOfPage(page).length;
    final note = _pageNotes[page];
    final chip = Listener(
      onPointerDown: (_) => _onPageTabPointerDown(page),
      child: Padding(
      padding: const EdgeInsetsDirectional.only(end: 4),
      child: InputChip(
        key: ValueKey('promo-page-$page'),
        selected: selected,
        showCheckmark: false,
        visualDensity: VisualDensity.compact,
        selectedColor: palette.accent.withValues(alpha: 0.18),
        onPressed: () => _selectPage(page),
        avatar: note == null
            ? null
            : const Icon(Icons.circle, size: 9, color: Color(0xFFF59E0B)),
        label: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 220),
          child: Text(
            _pageLabel(page, count: count),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w900 : FontWeight.w700,
            ),
          ),
        ),
        onDeleted: _pageCount > 1 && !_busy ? () => _deletePage(page) : null,
        deleteIcon: const Icon(Icons.close_rounded, size: 14),
        deleteButtonTooltipMessage: 'حذف الصفحة',
      ),
      ),
    );
    return Tooltip(
      message: note == null
          ? 'دبل كليك لتسمية الصفحة'
          : '$note\n(دبل كليك لتسمية الصفحة)',
      child: chip,
    );
  }

  Widget _programRow(
    PromoProgramLine line,
    AppPalette palette, {
    bool showPage = false,
  }) {
    final ctrl = _offerCtrls[line.barcode]!;
    final offer =
        double.tryParse(ctrl.text.replaceAll(',', '')) ?? line.offerPrice;
    line.offerPrice = offer;
    // Added at 0.00 to be priced inline; still blocked by the audit gate.
    final pending = offer <= 0;
    final invalid = line.offerInvalid && !pending;
    final below = line.isBelowCost;
    final extreme = _auditOf(line).isExtreme;
    final highlighted = _highlightBarcode == line.barcode;
    final profit = line.lastCost == null ? null : offer - line.lastCost!;
    final pct = line.retailPrice <= 0
        ? 0.0
        : ((line.retailPrice - offer) / line.retailPrice) * 100;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      decoration: BoxDecoration(
        color: highlighted
            ? const Color(0xFFDBEAFE)
            : pending
                ? const Color(0xFFFFFBEB)
                : invalid
                ? Colors.red.withValues(alpha: 0.06)
                : below
                    ? const Color(0xFFFEF2F2)
                    : extreme
                        ? const Color(0xFFFFFBEB)
                        : Colors.transparent,
        border: highlighted
            ? Border.all(color: const Color(0xFF2563EB), width: 1.5)
            : null,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: _alignedRow(_programCols, [
          Row(
            children: [
              if (showPage)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 4),
                  child: ActionChip(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    label: Text('ص ${line.pageNumber}',
                        style: const TextStyle(fontSize: 11)),
                    tooltip: 'الذهاب لصفحة ${line.pageNumber}',
                    onPressed: () => _goToLine(line.barcode, line.pageNumber),
                  ),
                ),
              if (pending)
                const Tooltip(
                  message: 'أدخل سعر العرض لهذا الصنف',
                  child: Icon(
                    Icons.edit_note_rounded,
                    color: Color(0xFFD97706),
                    size: 18,
                  ),
                )
              else if (below || invalid)
                Tooltip(
                  message: invalid ? 'سعر عرض غير صالح' : 'أقل من التكلفة',
                  child: const Icon(
                    Icons.error_outline_rounded,
                    color: Color(0xFFB91C1C),
                    size: 18,
                  ),
                )
              else if (extreme)
                const Tooltip(
                  message: 'خصم غير منطقي — اشتباه خطأ إدخال (≥ 50%)',
                  child: Icon(
                    Icons.warning_amber_rounded,
                    color: Color(0xFFD97706),
                    size: 18,
                  ),
                ),
              Expanded(child: _nameWithBarcode(line.name, line.barcode)),
            ],
          ),
          _stockPill(line.stock),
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
            decoration: InputDecoration(
              isDense: true,
              hintText: '0.00',
              filled: pending,
              fillColor: const Color(0xFFFFF7ED),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              border: const OutlineInputBorder(),
              enabledBorder: pending
                  ? const OutlineInputBorder(
                      borderSide:
                          BorderSide(color: Color(0xFFF59E0B), width: 1.4),
                    )
                  : null,
            ),
            textInputAction: TextInputAction.next,
            onChanged: (_) => setState(() => _isDirty = true),
            onEditingComplete: () => unawaited(_submitLinePrice(line)),
          ),
          Text(invalid || pending ? '—' : '${pct.toStringAsFixed(1)}%'),
          Text(profit == null || pending ? '—' : profit.toStringAsFixed(2)),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              PopupMenuButton<int>(
                tooltip: 'نقل لصفحة...',
                padding: EdgeInsets.zero,
                icon: const Icon(Icons.drive_file_move_outline, size: 20),
                style: IconButton.styleFrom(
                  minimumSize: const Size(40, 36),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                enabled: _pageCount > 1,
                onSelected: (page) => _moveLine(line, page),
                itemBuilder: (_) => [
                  const PopupMenuItem<int>(
                    enabled: false,
                    child: Text('نقل لصفحة...'),
                  ),
                  for (var page = 1; page <= _pageCount; page++)
                    if (page != line.pageNumber)
                      PopupMenuItem<int>(
                        value: page,
                        child: Text(_pageLabel(page)),
                      ),
                ],
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 36),
                icon: const Icon(Icons.delete_outline, color: Colors.red),
                onPressed: () => _removeLine(line.barcode),
              ),
            ],
          ),
        ]),
      ),
    );
  }

  Widget _footer(AppPalette palette) {
    _syncOffersFromFields();
    final count = _lines.length;
    final valid = [
      for (final line in _lines)
        if (!line.offerInvalid) line
    ];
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
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'أصناف صفحة $_activePage: ${_linesOfPage(_activePage).length}'
                    '  •  إجمالي أصناف البرنامج: $count  •  عدد الصفحات: $_pageCount',
                    key: const Key('promo-footer-counts'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w900),
                  ),
                  Text(
                    'متوسط الخصم: ${avg.toStringAsFixed(1)}%  •  '
                    'أصناف أقل من التكلفة: $below',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: palette.muted),
                  ),
                ],
              ),
            ),
            if (_busy)
              const Padding(
                padding: EdgeInsetsDirectional.only(end: 8),
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            Tooltip(
              message: 'حفظ كمسودة — لا يُرسل إلى فوجيتسو قبل الاعتماد',
              child: OutlinedButton.icon(
                key: const Key('promo-save-draft'),
                onPressed: _busy ? null : () => unawaited(_save()),
                icon: const Icon(Icons.save_rounded),
                label: const Text('حفظ'),
              ),
            ),
            const SizedBox(width: 8),
            _approveButton(),
            const SizedBox(width: 8),
            FilledButton.tonalIcon(
              onPressed: _busy || _lines.isEmpty ? null : _openMagazine,
              icon: const Icon(Icons.auto_stories_rounded),
              label: const Text('فتح في مجلة العروض'),
            ),
          ],
        ),
      ),
    );
  }

  /// Locked (grey + lock, still tappable to explain) without the grant.
  Widget _approveButton() {
    final allowed = ref.watch(canApprovePromotionsProvider);
    final sent = !PromoProgramService.editableStatuses.contains(_savedStatus) &&
        _savedProgramId != null;
    if (!allowed) {
      return Tooltip(
        message: _approveLockedMessage,
        child: FilledButton.icon(
          key: const Key('promo-approve-locked'),
          style: FilledButton.styleFrom(
            backgroundColor: Colors.grey.shade400,
            foregroundColor: Colors.white,
          ),
          onPressed: () => _toast(_approveLockedMessage),
          icon: const Icon(Icons.lock_rounded),
          label: const Text('اعتماد وتنشيط الترويج'),
        ),
      );
    }
    return FilledButton.icon(
      key: const Key('promo-approve'),
      onPressed: _busy || _lines.isEmpty || sent ? null : () => _approve(),
      icon: const Icon(Icons.verified_rounded),
      label: const Text('اعتماد وتنشيط الترويج'),
    );
  }

  static String _statusText(String status) => switch (status) {
        'draft' => 'مسودة',
        'failed' => 'فشل الإرسال — مسودة',
        'pending_fujitsu' => 'قيد الاعتماد في فوجيتسو',
        'saved_fujitsu' => 'غير مستخدم في فوجيتسو',
        'approved' => 'معتمد ونشط',
        _ => status,
      };

  static int _savedItemCount(Map<String, dynamic> row) {
    final draft = row['draft_payload'];
    if (PromoProgramService.editableStatuses.contains('${row['status']}') &&
        draft is Map &&
        draft['items'] is List) {
      return (draft['items'] as List).length;
    }
    final items = row['promo_program_items'];
    if (items is List && items.isNotEmpty && items.first is Map) {
      return int.tryParse('${(items.first as Map)['count']}') ?? 0;
    }
    return 0;
  }

  /// «معتمد بتجاوز: 2 صنف أقل من التكلفة • بواسطة: عمرو» (or who approved /
  /// last edited when there was nothing to override).
  Widget? _approvalBadge(Map<String, dynamic> row) {
    final status = '${row['status']}';
    String? text(Object? v) {
      final s = v?.toString().trim() ?? '';
      return s.isEmpty ? null : s;
    }

    final by = text(row['approved_by']);
    final below =
        int.tryParse('${row['below_cost_override_count'] ?? ''}') ?? 0;
    final extreme =
        int.tryParse('${row['extreme_discount_override_count'] ?? ''}') ?? 0;
    final sent = status == 'approved' || status == 'pending_fujitsu';
    if (!sent) {
      final editor = text(row['last_edited_by']);
      if (editor == null) return null;
      return Text(
        'آخر تعديل بواسطة: $editor',
        style: const TextStyle(fontSize: 12),
      );
    }
    if (below == 0 && extreme == 0) {
      if (by == null) return null;
      return Text('اعتمده: $by', style: const TextStyle(fontSize: 12));
    }
    final parts = [
      if (below > 0) '$below صنف أقل من التكلفة',
      if (extreme > 0) '$extreme صنف بخصم ≥ 50%',
    ];
    return Container(
      margin: const EdgeInsets.only(top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF3C7),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: const Color(0xFFF59E0B)),
      ),
      child: Text(
        'معتمد بتجاوز: ${parts.join(' • ')}'
        '${by == null ? '' : ' • بواسطة: $by'}',
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w800,
          color: Color(0xFF92400E),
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
        final editable = PromoProgramService.editableStatuses.contains(status);
        final approved = status == 'approved';
        final pages = int.tryParse('${row['page_count'] ?? ''}') ?? 1;
        final items = _savedItemCount(row);
        final hasNotes =
            PromoProgramPages.notesFromJson(row['page_notes']).isNotEmpty;
        final desc = '${row['description'] ?? ''}'.trim();
        final df = DateFormat('yyyy/MM/dd HH:mm');
        String fmt(Object? v) {
          final d = DateTime.tryParse('${v ?? ''}');
          return d == null ? '—' : df.format(d.toLocal());
        }

        final badgeColor = approved
            ? const Color(0xFF15803D)
            : editable
                ? const Color(0xFFB45309)
                : const Color(0xFF2563EB);
        final canApprove = ref.watch(canApprovePromotionsProvider);
        return ListTile(
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  _statusText(status),
                  style: TextStyle(
                    color: badgeColor,
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  desc.isEmpty ? 'مسودة بدون وصف' : desc,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '$pages صفحة • $items صنف'
                '${hasNotes ? ' • يوجد ملاحظات مصمم' : ''}'
                '${promId == null ? '' : ' • رقم فوجيتسو: $promId'}\n'
                '${fmt(row['start_at'])} → ${fmt(row['end_at'])}'
                '${status == 'failed' && row['last_error'] != null ? '\nآخر خطأ: ${row['last_error']}' : ''}',
              ),
              if (_approvalBadge(row) case final badge?) badge,
            ],
          ),
          isThreeLine: true,
          trailing: Wrap(
            spacing: 8,
            children: [
              if (editable)
                FilledButton.icon(
                  key: ValueKey('promo-resume-${row['id']}'),
                  onPressed: _busy ? null : () => _resume(row),
                  icon: const Icon(Icons.edit_note_rounded),
                  label: const Text('فتح واستكمال التعديل'),
                )
              else
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _resume(row),
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  label: const Text('فتح كنسخة جديدة'),
                ),
              OutlinedButton(
                onPressed: _busy ? null : () => _openSavedInMagazine(row),
                child: const Text('فتح في مجلة العروض'),
              ),
              if (editable && canApprove)
                FilledButton(
                  onPressed: _busy || items == 0
                      ? null
                      : () => _resume(row, thenApprove: true),
                  child: const Text('اعتماد وتنشيط'),
                ),
              if (editable && !canApprove)
                Tooltip(
                  message: _approveLockedMessage,
                  child: IconButton(
                    onPressed: () => _toast(_approveLockedMessage),
                    icon: const Icon(Icons.lock_rounded),
                  ),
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

  Future<List<PromoSupplierOption>> _loadSupplierOptions({
    bool refresh = false,
  }) async {
    final cached = _supplierOptions;
    if (cached != null && !refresh) return cached;
    if (refresh) _supplierOptions = null;
    final rows = await _service.listSuppliers(refresh: refresh);
    if (mounted) _supplierOptions = rows;
    return rows;
  }

  /// «المورد»: shows every item of the supplier (even with an empty search
  /// box); typing then narrows within it, together with the other filters.
  Future<void> _setSupplier(PromoSupplierOption? supplier) async {
    _closePopover();
    if (supplier == null) {
      setState(() {
        _supplier = null;
        _supplierBarcodes = null;
      });
      unawaited(_runSearch());
      return;
    }
    setState(() {
      _supplier = supplier;
      _supplierBarcodes = null;
      _searching = true;
    });
    try {
      final barcodes = await _service.fetchSupplierBarcodes(supplier.supplierNo);
      if (!mounted || _supplier?.supplierNo != supplier.supplierNo) return;
      setState(() => _supplierBarcodes = barcodes);
      if (barcodes.isEmpty) _toast('لا توجد أصناف مرتبطة بهذا المورد');
    } catch (e) {
      if (!mounted) return;
      _toast('تعذر تحميل أصناف المورد: $e');
      setState(() {
        _supplier = null;
        _supplierBarcodes = null;
      });
    }
    if (mounted) {
      setState(() => _searching = false);
      unawaited(_runSearch());
    }
  }

  /// «المورد» chip: searchable picker; active state «المورد: X ×».
  Widget _supplierAnchor() {
    final supplier = _supplier;
    const ink = Color(0xFF3730A3);
    return CompositedTransformTarget(
      link: _supplierLink,
      child: TapRegion(
        groupId: _popoverGroup,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Material(
            color: supplier == null
                ? Colors.transparent
                : const Color(0xFFE0E7FF),
            borderRadius: BorderRadius.circular(999),
            child: InkWell(
              key: const Key('promo-supplier-filter'),
              borderRadius: BorderRadius.circular(999),
              onTap: () => _openPopover(
                _PopoverKind.supplier,
                _supplierLink,
                _SupplierMenu(
                  load: _loadSupplierOptions,
                  selected: supplier?.supplierNo,
                  onPick: (picked) => unawaited(_setSupplier(picked)),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.local_shipping_outlined,
                      size: 18,
                      color: supplier == null ? null : ink,
                    ),
                    const SizedBox(width: 4),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 150),
                      child: Text(
                        supplier == null
                            ? 'المورد'
                            : 'المورد: ${supplier.name}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: supplier == null ? null : ink,
                        ),
                      ),
                    ),
                    if (supplier != null)
                      InkWell(
                        key: const Key('promo-supplier-filter-clear'),
                        onTap: () => unawaited(_setSupplier(null)),
                        borderRadius: BorderRadius.circular(999),
                        child: const Padding(
                          padding: EdgeInsets.all(2),
                          child:
                              Icon(Icons.close_rounded, size: 15, color: ink),
                        ),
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

  void _setPriceFilter(double? price) {
    _closePopover();
    setState(() => _priceFilter = price);
    unawaited(_runSearch());
  }

  /// «سعر البيع» chip: opens a small price box; shows «سعر: 15.00 ×».
  Widget _priceAnchor() {
    final price = _priceFilter;
    return CompositedTransformTarget(
      link: _priceLink,
      child: TapRegion(
        groupId: _popoverGroup,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Material(
            color: price == null ? Colors.transparent : const Color(0xFFDCFCE7),
            borderRadius: BorderRadius.circular(999),
            child: InkWell(
              key: const Key('promo-price-filter'),
              borderRadius: BorderRadius.circular(999),
              onTap: () => _openPopover(
                _PopoverKind.price,
                _priceLink,
                _PriceMenu(
                  initial: price,
                  onApply: _setPriceFilter,
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.sell_outlined,
                      size: 18,
                      color: price == null ? null : const Color(0xFF166534),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      price == null
                          ? 'سعر البيع'
                          : 'سعر: ${price.toStringAsFixed(2)}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: price == null ? null : const Color(0xFF166534),
                      ),
                    ),
                    if (price != null)
                      InkWell(
                        key: const Key('promo-price-filter-clear'),
                        onTap: () => _setPriceFilter(null),
                        borderRadius: BorderRadius.circular(999),
                        child: const Padding(
                          padding: EdgeInsets.all(2),
                          child: Icon(Icons.close_rounded,
                              size: 15, color: Color(0xFF166534)),
                        ),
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

/// Searchable «المورد» list (Arabic / English name or supplier number).
class _SupplierMenu extends StatefulWidget {
  const _SupplierMenu({
    required this.load,
    required this.selected,
    required this.onPick,
  });

  final Future<List<PromoSupplierOption>> Function({bool refresh}) load;
  final int? selected;
  final ValueChanged<PromoSupplierOption?> onPick;

  @override
  State<_SupplierMenu> createState() => _SupplierMenuState();
}

class _SupplierMenuState extends State<_SupplierMenu> {
  final _query = TextEditingController();
  late Future<List<PromoSupplierOption>> _future = widget.load();
  List<PromoSupplierOption> _shown = const [];

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _refresh() {
    setState(() => _future = widget.load(refresh: true));
  }

  /// Enter picks the top row (the exact number when there is one).
  void _pickFirst() {
    if (TopCountdownNotification.suppressesSubmit) return;
    if (_query.text.trim().isEmpty || _shown.isEmpty) return;
    widget.onPick(_shown.first);
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.text.trim();
    return SizedBox(
      width: 300,
      height: 380,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('promo-supplier-search'),
                    controller: _query,
                    autofocus: true,
                    decoration: const InputDecoration(
                      hintText: 'بحث باسم المورد أو رقمه',
                      isDense: true,
                      prefixIcon: Icon(Icons.search, size: 18),
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) => _pickFirst(),
                  ),
                ),
                IconButton(
                  key: const Key('promo-supplier-refresh'),
                  tooltip: 'تحديث',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                  onPressed: _refresh,
                ),
              ],
            ),
          ),
          Expanded(
            child: FutureBuilder<List<PromoSupplierOption>>(
              future: _future,
              builder: (context, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const Center(
                    child: CircularProgressIndicator(strokeWidth: 2),
                  );
                }
                if (snap.hasError) {
                  return Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text('تعذر تحميل الموردين: ${snap.error}'),
                  );
                }
                final all = snap.data ?? const <PromoSupplierOption>[];
                final list = rankSupplierOptions(all, q);
                _shown = list;
                return ListView(
                  children: [
                    ListTile(
                      dense: true,
                      title: const Text('الكل'),
                      selected: widget.selected == null,
                      onTap: () => widget.onPick(null),
                    ),
                    if (all.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(12),
                        child: Text(
                          'لا توجد بيانات موردين بعد — تظهر بعد مزامنة الأصناف',
                        ),
                      ),
                    for (final s in list.take(300))
                      ListTile(
                        key: isExactSupplierNumber(s, q)
                            ? const Key('promo-supplier-exact')
                            : null,
                        dense: true,
                        selected: widget.selected == s.supplierNo,
                        tileColor: isExactSupplierNumber(s, q)
                            ? const Color(0xFFEEF2FF)
                            : null,
                        title: Text(
                          s.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          isExactSupplierNumber(s, q)
                              ? '#${s.supplierNo} • مطابق — Enter للاختيار'
                              : '#${s.supplierNo}',
                        ),
                        trailing: Text(
                          '${s.productCount} صنف',
                          style: const TextStyle(fontSize: 11),
                        ),
                        onTap: () => widget.onPick(s),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact «بحث بسعر البيع» box: accepts 15, 15.5 or Arabic-Indic ١٥.
class _PriceMenu extends StatefulWidget {
  const _PriceMenu({required this.initial, required this.onApply});

  final double? initial;
  final ValueChanged<double?> onApply;

  @override
  State<_PriceMenu> createState() => _PriceMenuState();
}

class _PriceMenuState extends State<_PriceMenu> {
  late final _ctrl = TextEditingController(
    text: widget.initial?.toStringAsFixed(2) ?? '',
  );
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _apply() {
    final text = _ctrl.text.trim();
    if (text.isEmpty) {
      widget.onApply(null);
      return;
    }
    final price = parseSellingPrice(text);
    if (price == null) {
      setState(() => _error = 'أدخل سعراً صحيحاً، مثال: 15 أو 15.5');
      return;
    }
    widget.onApply(price);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'بحث بسعر البيع',
            style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12),
          ),
          const SizedBox(height: 6),
          TextField(
            key: const Key('promo-price-filter-input'),
            controller: _ctrl,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onSubmitted: (_) => _apply(),
            decoration: InputDecoration(
              hintText: 'مثال: 15 أو 15.5',
              isDense: true,
              errorText: _error,
              suffixText: 'ج.م',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              TextButton(
                onPressed: () => widget.onApply(null),
                child: const Text('مسح'),
              ),
              const Spacer(),
              FilledButton(onPressed: _apply, child: const Text('تطبيق')),
            ],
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
