part of 'promotional_magazine_generator.dart';

/// Where a studio-only manual card sits. Kept off [_orderedProducts] so
/// adding one never repaginates or moves cards already on the page.
class _ManualBind {
  const _ManualBind({
    required this.pageIndex,
    this.programPage,
    this.subPage = 0,
  });

  final int pageIndex;
  final int? programPage;
  final int subPage;

  _ManualBind copyWith({int? pageIndex, int? programPage, int? subPage}) =>
      _ManualBind(
        pageIndex: pageIndex ?? this.pageIndex,
        programPage: programPage ?? this.programPage,
        subPage: subPage ?? this.subPage,
      );

  Map<String, dynamic> toJson() => {
        'pageIndex': pageIndex,
        if (programPage != null) 'programPage': programPage,
        if (subPage != 0) 'subPage': subPage,
      };

  static _ManualBind? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final page = _jsonInt(raw['pageIndex']);
    if (page == null) return null;
    return _ManualBind(
      pageIndex: page,
      programPage: _jsonInt(raw['programPage']),
      subPage: _jsonInt(raw['subPage']) ?? 0,
    );
  }
}

class _ManualCardDraft {
  const _ManualCardDraft({
    required this.name,
    required this.offer,
    this.oldPrice,
    this.weight,
    this.weightItem = false,
    this.image,
  });

  final String name;
  final double offer;
  final double? oldPrice;
  final String? weight;
  final bool weightItem;
  final Uint8List? image;
}

extension _ManualCards on _PromoMagazineDialogState {
  bool _isManualId(String? id) {
    if (id == null) return false;
    if (_itemOverrides[id]?.isManualItem == true) return true;
    return _manualProducts.any((p) => p.id == id);
  }

  int? _manualPageIndex(String id, List<_FlyerPageModel> pages) {
    final bind = _manualBind[id];
    if (bind == null) return null;
    if (bind.programPage != null) {
      final i = pages.indexWhere((p) =>
          !p.isCover &&
          p.programPage == bind.programPage &&
          p.subPage == bind.subPage);
      if (i >= 0) return i;
    }
    if (bind.pageIndex >= 0 &&
        bind.pageIndex < pages.length &&
        !pages[bind.pageIndex].isCover) {
      return bind.pageIndex;
    }
    return null;
  }

  List<Product> _manualsOnPage(int index, List<_FlyerPageModel> pages) => [
        for (final p in _manualProducts)
          if (!_excludedIds.contains(p.id) &&
              !_isMergedSecondary(p.id) &&
              _manualPageIndex(p.id, pages) == index)
            p,
      ];

  void _shiftManualPages(int from, int delta) {
    if (delta == 0 || _manualBind.isEmpty) return;
    for (final e in _manualBind.entries.toList()) {
      final b = e.value;
      if (b.pageIndex >= from) {
        _manualBind[e.key] = b.copyWith(pageIndex: b.pageIndex + delta);
      }
    }
  }

  void _remapManualPages(Map<int, int> map) {
    if (_manualBind.isEmpty) return;
    for (final e in _manualBind.entries.toList()) {
      final next = map[e.value.pageIndex];
      if (next != null) {
        _manualBind[e.key] = e.value.copyWith(pageIndex: next);
      }
    }
  }

  void _reindexManualPagesAfterRemove(int removed) {
    if (_manualBind.isEmpty) return;
    for (final e in _manualBind.entries.toList()) {
      final i = e.value.pageIndex;
      if (i == removed) continue;
      if (i > removed) {
        _manualBind[e.key] = e.value.copyWith(pageIndex: i - 1);
      }
    }
  }

  void _bindManual(String id, int pageIndex, _FlyerPageModel page) {
    _manualBind[id] = _ManualBind(
      pageIndex: pageIndex,
      programPage: page.programPage,
      subPage: page.subPage,
    );
    if (page.programPage != null) {
      _progPageOf[id] = page.programPage!;
      if (page.subPage == 0) {
        _progSub.remove(id);
      } else {
        _progSub[id] = page.subPage;
      }
    }
  }

  Rect _manualPlaceArea(int page, _FlyerPageModel model) {
    final area = _productAreaOf(page, model);
    final frame = _frameOf(page);
    if (frame.split == PromoZoneSplit.none) return area;
    final zone = (_frameZone ?? 0).clamp(0, frame.split.zoneCount - 1);
    final safeBox = Rect.fromLTRB(
      area.left - 16,
      area.top - 12,
      area.right + 16,
      area.bottom + 14,
    );
    final zones =
        promoZoneRects(frame.split, frame.ratios, safeBox.size, frame.zoneGap);
    if (zone >= zones.length) return area;
    final r = zones[zone].shift(safeBox.topLeft);
    final z = frame.zoneAt(zone);
    final logo = z.hasLogoStrip ? r.height * z.logoHeight : 0.0;
    return Rect.fromLTRB(
      r.left + r.width * z.padSide,
      r.top + logo + r.height * z.padTop,
      r.right - r.width * z.padSide,
      r.bottom - r.height * z.padBottom,
    );
  }

  double _medianOf(List<double> values) {
    final list = [...values]..sort();
    return list[list.length ~/ 2];
  }

  Future<void> _promptManualCard() async {
    final pages = _pages;
    if (pages.isEmpty) {
      _showStudioMessage('لا توجد صفحة لإضافة الصنف');
      return;
    }
    final index = _currentPage;
    final page = pages[index];
    if (page.isCover || _brandConfig(index).layout.isBrandAd) {
      _showStudioMessage('افتح صفحة أصناف ثم أضف الصنف اليدوي');
      return;
    }
    _manualDialogOpen = true;
    final draft = await showDialog<_ManualCardDraft>(
      context: context,
      builder: (ctx) => _ManualCardDialog(
        onReady: (sink) => _manualImagePaste = sink,
      ),
    );
    _manualDialogOpen = false;
    _manualImagePaste = null;
    if (draft == null || !mounted) return;
    _insertManualCard(draft);
  }

  void _insertManualCard(_ManualCardDraft draft) {
    final pages = _pages;
    if (pages.isEmpty) return;
    final index = _currentPage;
    final page = pages[index];
    if (page.isCover) return;

    // Lock every existing card to its current box before the new card joins.
    _materializeRects(only: [index]);

    final id = 'manual_${DateTime.now().millisecondsSinceEpoch}';
    final showOld = draft.oldPrice != null && draft.oldPrice! > draft.offer;
    final product = Product(
      id: id,
      name: draft.name,
      price: showOld ? draft.oldPrice! : draft.offer,
      discountPrice: draft.offer,
      unit: draft.weightItem ? Product.weightUnit : Product.defaultUnit,
      isWeightBased: draft.weightItem,
    );
    final image = draft.image == null
        ? null
        : _shrinkRaster(draft.image!, maxSide: 1400);

    final slots = [
      for (final p in _slotsForPage(index, page))
        if (_itemOverrides[p.id]?.hasRect ?? false) p,
    ];
    final area = _manualPlaceArea(index, page);
    late final double rectW;
    late final double rectH;
    late final double baseRefW;
    late final double baseRefH;
    late final Rect box;
    if (slots.isEmpty) {
      rectW = 0.29;
      rectH = 0.22;
      baseRefW = 0.29;
      baseRefH = 0.22;
      final w = rectW * _PromoMagazineDialogState._pageW;
      final h = rectH * _PromoMagazineDialogState._pageH;
      box = Rect.fromCenter(center: area.center, width: w, height: h);
    } else {
      rectW = _medianOf([
        for (final p in slots) _itemOverrides[p.id]!.rectW!,
      ]);
      rectH = _medianOf([
        for (final p in slots) _itemOverrides[p.id]!.rectH!,
      ]);
      baseRefW = _medianOf([
        for (final p in slots)
          _itemOverrides[p.id]!.baseRefW ?? _itemOverrides[p.id]!.rectW!,
      ]);
      baseRefH = _medianOf([
        for (final p in slots)
          _itemOverrides[p.id]!.baseRefH ?? _itemOverrides[p.id]!.rectH!,
      ]);
      final taken = [for (final p in slots) promoCardRectPx(_itemOverrides[p.id]!)];
      final size = Size(rectW * _PromoMagazineDialogState._pageW, rectH * _PromoMagazineDialogState._pageH);
      final slot = promoFreeCardSlot(
        taken,
        [
          for (final r in taken)
            Rect.fromLTWH(r.left, r.top, size.width, size.height),
        ],
        area,
      );
      box = Rect.fromLTWH(slot.left, slot.top, size.width, size.height);
    }

    final weight = draft.weight?.trim();
    final hasWeight = weight != null && weight.isNotEmpty;
    var override = PromoItemOverride(
      isManualItem: true,
      displayName: draft.name,
      hideOldPrice: !showOld,
      baseOfferPrice: draft.offer,
      baseOriginalPrice: showOld ? draft.oldPrice : draft.offer,
      showWeightBadge: hasWeight,
      hideWeightPill: !hasWeight,
      weightText: hasWeight ? weight : null,
      customImages: image == null ? const [] : [image],
      baseRefW: baseRefW,
      baseRefH: baseRefH,
    );
    override = promoWithRect(override, box).copyWith(
      baseRefW: baseRefW,
      baseRefH: baseRefH,
      isManualItem: true,
    );

    _historyDebounce?.cancel();
    setState(() {
      _manualProducts.add(product);
      _bindManual(id, index, page);
      _itemOverrides[id] = override;
      final frame = _frameOf(index);
      if (frame.split != PromoZoneSplit.none) {
        final zone = (_frameZone ?? 0).clamp(0, frame.split.zoneCount - 1);
        _putFrame(
          index,
          frame.copyWith(zoneOf: {...frame.zoneOf, id: zone}),
        );
      }
      _selectedIds
        ..clear()
        ..add(id);
      _selectedProductId = id;
      _selectedLayerId = null;
      _inspectorTab = 2;
      _swapMode = false;
    });
    _pushHistory();
    _rememberOverrides();
    _showStudioMessage('تمت إضافة الصنف اليدوي — اسحبه لمكانه ثم احفظ المشروع');
  }

  void _replaceManual(Product next) {
    final i = _manualProducts.indexWhere((p) => p.id == next.id);
    if (i < 0) return;
    _manualProducts[i] = next;
  }

  void _setManualPrices(String id, {double? offer, double? oldPrice, bool clearOld = false}) {
    final product = _productById(id);
    if (product == null || !_isManualId(id)) return;
    final nextOffer = offer ?? _magazineOfferPrice(product);
    final nextOld = clearOld
        ? null
        : (oldPrice ?? _magazineListPrice(product));
    final showOld = nextOld != null && nextOld > nextOffer;
    setState(() {
      _replaceManual(Product(
        id: product.id,
        name: product.name,
        price: showOld ? nextOld : nextOffer,
        imageUrl: product.imageUrl,
        unit: product.unit,
        description: product.description,
        categoryId: product.categoryId,
        category: product.category,
        subCategory: product.subCategory,
        stockQuantity: product.stockQuantity,
        barcode: product.barcode,
        discountPrice: nextOffer,
        isWeightBased: product.isWeightBased,
      ));
      final prev = _itemOverrides[id] ?? const PromoItemOverride();
      _itemOverrides[id] = prev.copyWith(
        hideOldPrice: !showOld,
        baseOfferPrice: nextOffer,
        baseOriginalPrice: showOld ? nextOld : nextOffer,
        isManualItem: true,
      );
    });
    _pushHistoryDebounced();
    _rememberOverrides();
  }

  List<Widget> _manualPriceFields(String id) {
    if (!_isManualId(id)) return const [];
    final product = _productById(id);
    if (product == null) return const [];
    final offer = _magazineOfferPrice(product);
    final list = _magazineListPrice(product);
    return [
      const SizedBox(height: 8),
      Row(
        children: [
          Expanded(
            child: _StudioTextField(
              key: ValueKey('manual-offer-$id'),
              fieldKey: Key('manual-offer-field-$id'),
              text: offer.toStringAsFixed(2),
              labelText: 'سعر العرض',
              maxLines: 1,
              onChanged: (v) {
                final n = parseSellingPrice(v);
                if (n != null) _setManualPrices(id, offer: n);
              },
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _StudioTextField(
              key: ValueKey('manual-old-$id'),
              fieldKey: Key('manual-old-field-$id'),
              text: list == null ? '' : list.toStringAsFixed(2),
              labelText: 'سعر البدل',
              maxLines: 1,
              onChanged: (v) {
                if (v.trim().isEmpty) {
                  _setManualPrices(id, clearOld: true);
                  return;
                }
                final n = parseSellingPrice(v);
                if (n != null) _setManualPrices(id, oldPrice: n);
              },
            ),
          ),
        ],
      ),
    ];
  }
}

class _ManualCardDialog extends StatefulWidget {
  const _ManualCardDialog({required this.onReady});

  final void Function(void Function(Uint8List bytes) sink) onReady;

  @override
  State<_ManualCardDialog> createState() => _ManualCardDialogState();
}

class _ManualCardDialogState extends State<_ManualCardDialog> {
  final _name = TextEditingController();
  final _offer = TextEditingController();
  final _old = TextEditingController();
  final _customWeight = TextEditingController();
  final _nameFocus = FocusNode();
  Uint8List? _image;
  String? _weight;
  var _weightItem = false;
  String? _error;

  static const _chips = <String>[
    'بدون',
    '125 جم',
    '250 جم',
    '500 جم',
    '1 كجم',
    'قطعة',
  ];

  @override
  void initState() {
    super.initState();
    widget.onReady(_acceptImage);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _nameFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _offer.dispose();
    _old.dispose();
    _customWeight.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  void _acceptImage(Uint8List bytes) {
    if (!mounted || bytes.isEmpty) return;
    setState(() => _image = bytes);
  }

  Future<void> _pick() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp'],
    );
    if (file == null) return;
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty || !mounted) return;
    setState(() => _image = bytes);
  }

  Future<void> _pasteButton() async {
    final result = await WebImagePaste.readClipboard();
    if (!mounted) return;
    if (result.status == ClipboardImageStatus.image && result.bytes != null) {
      setState(() => _image = result.bytes);
      return;
    }
    setState(() {
      _error = result.status == ClipboardImageStatus.blocked
          ? 'اضغط Ctrl+V مباشرة للصق الصورة'
          : 'لا توجد صورة في الحافظة';
    });
  }

  void _submit() {
    final name = _name.text.trim();
    final offer = parseSellingPrice(_offer.text);
    if (name.isEmpty) {
      setState(() => _error = 'اكتب اسم ووصف الصنف');
      return;
    }
    if (offer == null) {
      setState(() => _error = 'اكتب سعر العرض');
      return;
    }
    final oldRaw = _old.text.trim();
    final old = oldRaw.isEmpty ? null : parseSellingPrice(oldRaw);
    if (oldRaw.isNotEmpty && old == null) {
      setState(() => _error = 'سعر البدل غير صالح');
      return;
    }
    final custom = _customWeight.text.trim();
    final weight = custom.isNotEmpty
        ? custom
        : (_weight == null || _weight == 'بدون' ? null : _weight);
    Navigator.pop(
      context,
      _ManualCardDraft(
        name: name,
        offer: offer,
        oldPrice: old,
        weight: weight,
        weightItem: _weightItem,
        image: _image,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.enter, control: true):
              _submit,
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.pop(context),
        },
        child: Focus(
          autofocus: true,
          child: AlertDialog(
            key: const Key('manual-card-dialog'),
            title: const Text('إضافة صنف يدوي للصفحة'),
            content: SizedBox(
              width: 520,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      height: 120,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                      ),
                      child: _image == null
                          ? const Text('صورة الصنف')
                          : Image.memory(_image!, fit: BoxFit.contain),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        OutlinedButton.icon(
                          key: const Key('manual-paste-image'),
                          onPressed: () => unawaited(_pasteButton()),
                          icon: const Icon(Icons.content_paste_rounded, size: 16),
                          label: const Text('لصق صورة (Ctrl+V)'),
                        ),
                        OutlinedButton.icon(
                          key: const Key('manual-pick-image'),
                          onPressed: () => unawaited(_pick()),
                          icon: const Icon(Icons.folder_open_rounded, size: 16),
                          label: const Text('اختيار من الملفات'),
                        ),
                        if (_image != null)
                          IconButton(
                            key: const Key('manual-clear-image'),
                            tooltip: 'مسح الصورة',
                            onPressed: () => setState(() => _image = null),
                            icon: const Icon(Icons.close_rounded),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      key: const Key('manual-name-field'),
                      controller: _name,
                      focusNode: _nameFocus,
                      minLines: 1,
                      maxLines: 3,
                      decoration: const InputDecoration(
                        labelText: 'اسم ووصف الصنف *',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const Key('manual-offer-field'),
                            controller: _offer,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'سعر العرض *',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            key: const Key('manual-old-field'),
                            controller: _old,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'سعر البدل / قبل الخصم (اختياري)',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'الوزن / الوحدة — اختياري',
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final chip in _chips)
                          ChoiceChip(
                            key: Key('manual-weight-$chip'),
                            label: Text(chip),
                            selected: _customWeight.text.trim().isEmpty &&
                                (_weight ?? 'بدون') == chip,
                            onSelected: (_) => setState(() {
                              _weight = chip;
                              _customWeight.clear();
                            }),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    TextField(
                      key: const Key('manual-weight-custom'),
                      controller: _customWeight,
                      decoration: const InputDecoration(
                        hintText: 'أو اكتب وحدة مثل 300 مل',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                    CheckboxListTile(
                      key: const Key('manual-weight-item'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: _weightItem,
                      onChanged: (v) => setState(() => _weightItem = v ?? false),
                      title: const Text(
                        'صنف وزن (حساب سعر 125 / 250 / 500 / 1 كجم)',
                        style: TextStyle(fontSize: 12),
                      ),
                    ),
                    if (_error != null)
                      Text(
                        _error!,
                        style: const TextStyle(
                          color: Color(0xFFDC2626),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                key: const Key('manual-card-cancel'),
                onPressed: () => Navigator.pop(context),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                key: const Key('manual-card-add'),
                onPressed: _submit,
                child: const Text('إضافة للصفحة'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
