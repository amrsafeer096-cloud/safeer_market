part of 'promotional_magazine_generator.dart';

bool _flyerWeightUsesRibbon(String label) {
  final lower = label.toLowerCase();
  if (lower.contains('kg') ||
      label.contains('كيلو') ||
      label.contains('كجم')) {
    return true;
  }
  final grams = RegExp(r'(\d+)').firstMatch(label);
  if (grams == null) return false;
  final amount = int.tryParse(grams.group(1)!);
  if (amount == null || amount < 400) return false;
  final upper = label.toUpperCase();
  return upper.contains('GM') ||
      upper.contains('G') ||
      label.contains('جم') ||
      label.contains('جرام');
}

String _flyerRibbonLabel(String label) {
  final amount =
      RegExp(r'(\d+(?:[.,]\d+)?)').firstMatch(label)?.group(1) ?? '1';
  if (label.toUpperCase().contains('KG') ||
      label.contains('كيلو') ||
      label.contains('كجم')) {
    return '$amount كيلو';
  }
  return '$amount جرام';
}

class _FlyerWeightPill extends StatelessWidget {
  const _FlyerWeightPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final match = RegExp(r'^(\d+(?:[.,]\d+)?)\s*(.*)$').firstMatch(label.trim());
    final amount = match?.group(1) ?? label;
    final unit = (match?.group(2) ?? '').trim();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: const Color(0xFFE31E24), width: 1.15),
      ),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: amount,
              style: const TextStyle(
                color: Color(0xFF15803D),
                fontWeight: FontWeight.w900,
                fontSize: 10,
                height: 1,
              ),
            ),
            if (unit.isNotEmpty)
              TextSpan(
                text: ' $unit',
                style: const TextStyle(
                  color: Color(0xFFE31E24),
                  fontWeight: FontWeight.w900,
                  fontSize: 9,
                  height: 1,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _FlyerWeightRibbon extends StatelessWidget {
  const _FlyerWeightRibbon({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 76,
      height: 76,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          const CustomPaint(
            size: Size(76, 76),
            painter: _CornerRibbonPainter(),
          ),
          Positioned(
            left: 4,
            top: 14,
            child: Transform.rotate(
              angle: -0.78,
              alignment: Alignment.centerLeft,
              child: Text(
                label,
                maxLines: 1,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                  fontSize: 9,
                  height: 1,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CornerRibbonPainter extends CustomPainter {
  const _CornerRibbonPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(0, 0)
      ..lineTo(size.width, 0)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = const Color(0xFFE31E24));
    canvas.drawLine(
      Offset(size.width, 0),
      Offset(0, size.height),
      Paint()
        ..color = Colors.white
        ..strokeWidth = 1.4,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _FlyerProductCard extends StatelessWidget {
  const _FlyerProductCard({
    required this.product,
    required this.compact,
    required this.imageScale,
    required this.nameFontSize,
    required this.priceBadgeScale,
    required this.priceBadgeStyle,
    this.priceBadgePosition = PromoPriceBadgePosition.topLeft,
    this.cardScale = 1,
    this.slotIsFrame = false,
    this.seasonalDecor = PromoSeasonalBadgeDecor.none,
    this.liveResize,
    this.liveLeader,
    this.resizeGroupIds = const {},
    this.multiSelected = false,
    required this.selected,
    required this.swapMode,
    required this.pillColor,
    required this.ribbonColor,
    this.itemOverride,
    this.mergedProducts = const [],
    this.variantOverrides = const {},
    this.onTap,
    this.onPanStart,
    this.onPanUpdate,
    this.onPanEnd,
    this.onPanCancel,
    this.resizeHandle,
    this.onPriceDrag,
    this.onPriceDragEnd,
  });

  /// Selected card in the editor: dragging the price tag moves it.
  final ValueChanged<Offset>? onPriceDrag;
  final VoidCallback? onPriceDragEnd;

  final Product product;
  final bool compact;
  final double imageScale;
  final double nameFontSize;
  final double priceBadgeScale;
  final PromoPriceBadgeStyle priceBadgeStyle;
  final PromoPriceBadgePosition priceBadgePosition;

  /// Outer frame multiplier. Does not change the photo, title, or badge.
  final double cardScale;

  /// True when the parent slot is already `base * cardScale` (free-drag).
  /// The live resize handle then grows that slot, and this card divides it
  /// back out so the photo stays at the base pixel size.
  final bool slotIsFrame;
  final PromoSeasonalBadgeDecor seasonalDecor;
  final ValueNotifier<double>? liveResize;
  final ValueNotifier<String?>? liveLeader;
  final Set<String> resizeGroupIds;
  final bool multiSelected;
  final bool selected;
  final bool swapMode;
  final Color pillColor;
  final Color ribbonColor;
  final PromoItemOverride? itemOverride;
  final List<Product> mergedProducts;
  final Map<String, PromoItemOverride> variantOverrides;
  final VoidCallback? onTap;
  final GestureDragStartCallback? onPanStart;
  final GestureDragUpdateCallback? onPanUpdate;
  final GestureDragEndCallback? onPanEnd;
  final GestureDragCancelCallback? onPanCancel;
  final Widget? resizeHandle;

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

  double _resizeFactor() {
    final resize = liveResize;
    final leaderBox = liveLeader;
    if (resize == null || leaderBox == null) return 1;
    final leader = leaderBox.value;
    if (leader == null) return 1;
    final follow = leader == product.id ||
        (resizeGroupIds.contains(product.id) &&
            resizeGroupIds.contains(leader));
    if (!follow) return 1;
    return resize.value;
  }

  @override
  Widget build(BuildContext context) {
    final listPrice = product.discountPrice != null &&
            product.discountPrice! > 0 &&
            product.discountPrice! < product.price
        ? product.price
        : product.oldPrice;
    final offerPrice = _magazineOfferPrice(product);
    final discountPercent = listPrice != null && listPrice > 0
        ? ((listPrice - offerPrice) / listPrice) * 100
        : 0.0;
    final nameSize = itemOverride?.titleFontSize ??
        (compact ? nameFontSize * 0.9 : nameFontSize).clamp(11.0, 22.0);
    final variants = [
      for (final item in mergedProducts)
        if (item.id.isNotEmpty) item,
    ];
    final merged = variants.length > 1;
    final hiddenArt = itemOverride?.hiddenVariantIds ?? const <String>[];
    var artVariants = [
      for (final item in variants)
        if (!hiddenArt.contains(item.id)) item,
    ];
    if (artVariants.isEmpty && variants.isNotEmpty) {
      artVariants = [variants.first];
    }
    final displayName = itemOverride?.displayName?.trim();
    final title = (displayName != null && displayName.isNotEmpty)
        ? displayName
        : merged
            ? mergedMagazineTitle([for (final item in variants) item.name])
            : product.name;
    final customWeight = itemOverride?.weightText?.trim();
    final weightLabel = itemOverride?.hideWeightPill == true
        ? null
        : ((customWeight != null && customWeight.isNotEmpty)
            ? customWeight
            : _packBadge);
    final ribbonText = itemOverride?.ribbon?.trim();
    final showRibbon = ribbonText != null && ribbonText.isNotEmpty;
    final pounds = offerPrice.floor();
    final piasters =
        ((offerPrice - pounds) * 100).round().toString().padLeft(2, '0');
    final zoom = ((itemOverride?.imageZoom ?? 1) * imageScale).clamp(0.5, 2.5);
    final visibleListPrice = itemOverride?.hideOldPrice == true
        ? null
        : (listPrice != null && listPrice > offerPrice ? listPrice : null);
    final showHotPrice = itemOverride?.hotPrice ??
        (listPrice != null && listPrice > offerPrice && discountPercent > 30);
    final badgeStyle = itemOverride?.priceBadgeStyle ?? priceBadgeStyle;
    final badgePosition =
        itemOverride?.priceBadgePosition ?? priceBadgePosition;
    final decor = itemOverride?.seasonalDecor ?? seasonalDecor;
    final cardBg = itemOverride?.cardBgColor ?? Colors.white;
    final darkCard = _isDarkCardBg(cardBg);
    final fg = darkCard ? Colors.white : _titleNavy;
    final pop = itemOverride?.isPoppedOut;
    final popScale = pop == true ? 1.10 : (pop == false ? 0.95 : 1.0);
    final popShadow = pop == true
        ? <BoxShadow>[
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.28),
              blurRadius: 22,
              offset: const Offset(0, 10),
            ),
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.12),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ]
        : (pop == false
            ? <BoxShadow>[
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.06),
                  blurRadius: 2,
                  offset: const Offset(0, 1),
                ),
              ]
            : const <BoxShadow>[]);
    final pastedUrl = itemOverride?.imageUrl?.trim();
    final photoUrl = Product.isValidImageUrl(pastedUrl)
        ? pastedUrl
        : (product.hasValidImageUrl ? product.imageUrl : null);
    Widget photo = Transform.scale(
      scale: zoom.toDouble(),
      alignment: Alignment.bottomCenter,
      child: merged && artVariants.length > 1
          ? _MergedVariantArt(
              products: artVariants,
              overrides: variantOverrides,
            )
          : merged && artVariants.first.id != product.id
          ? ProductImage(
              imageUrl: artVariants.first.hasValidImageUrl
                  ? artVariants.first.imageUrl
                  : null,
              fit: BoxFit.contain,
              alignment: Alignment.bottomCenter,
              placeholderBackground: false,
            )
          : (itemOverride?.cutoutBytes != null &&
                  itemOverride!.cutoutBytes!.isNotEmpty)
              ? Image.memory(
                  itemOverride!.cutoutBytes!,
                  fit: BoxFit.contain,
                  alignment: Alignment.bottomCenter,
                  gaplessPlayback: true,
                )
              : (itemOverride?.customImageBytes != null &&
                      itemOverride!.customImageBytes!.isNotEmpty)
                  ? Image.memory(
                      itemOverride!.customImageBytes!,
                      fit: BoxFit.contain,
                      alignment: Alignment.bottomCenter,
                    )
                  : ProductImage(
                      imageUrl: photoUrl,
                      fit: BoxFit.contain,
                      alignment: Alignment.bottomCenter,
                      placeholderBackground: false,
                    ),
    );
    final rotation = itemOverride?.imageRotation ?? 0;
    if (rotation != 0) {
      photo = Transform.rotate(angle: rotation * math.pi / 180, child: photo);
    }
    final ox = itemOverride?.imageOffsetX ?? 0;
    final oy = itemOverride?.imageOffsetY ?? 0;
    if (ox != 0 || oy != 0) {
      photo = FractionalTranslation(translation: Offset(ox, oy), child: photo);
    }
    final titleAlign = switch (itemOverride?.titleAlign) {
      'start' => TextAlign.start,
      'end' => TextAlign.end,
      _ => TextAlign.center,
    };
    final titleOnTop = itemOverride?.titleOnTop ?? false;

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxW = constraints.maxWidth;
        final maxH = constraints.maxHeight;
        if (!maxW.isFinite || !maxH.isFinite || maxW <= 0 || maxH <= 0) {
          return const SizedBox.shrink();
        }
        final rawScale = cardScale * _resizeFactor();
        final scale = rawScale.isFinite ? rawScale.clamp(0.65, 1.50) : 1.0;
        // The parent slot is the base cell, unless free-drag already sized it
        // to the frame. Either way the photo, title, and badge use `content`.
        final frameW = slotIsFrame ? maxW : maxW * scale;
        final frameH = slotIsFrame ? maxH : maxH * scale;
        final contentW = slotIsFrame ? maxW / scale : maxW;
        final contentH = slotIsFrame ? maxH / scale : maxH;
        if (!frameW.isFinite ||
            !frameH.isFinite ||
            !contentW.isFinite ||
            !contentH.isFinite ||
            frameW <= 0 ||
            frameH <= 0 ||
            contentW <= 0 ||
            contentH <= 0) {
          return const SizedBox.shrink();
        }
        final frameLeft = (maxW - frameW) / 2;
        final frameTop = (maxH - frameH) / 2;
        final titleText = Text(
          title,
          maxLines: itemOverride?.titleMaxLines ?? 2,
          overflow: TextOverflow.ellipsis,
          textAlign: titleAlign,
          style: TextStyle(
            fontWeight: (itemOverride?.titleBold ?? true)
                ? FontWeight.w800
                : FontWeight.w500,
            fontSize: nameSize.toDouble(),
            height: 1.15,
            color: itemOverride?.titleColor ?? fg,
          ),
        );
        Widget priceTag = _OfferPriceBadge(
          pounds: pounds,
          piasters: piasters,
          oldPrice: visibleListPrice,
          offerPrice: offerPrice,
          compact: compact,
          scale: priceBadgeScale,
          style: badgeStyle,
          position: badgePosition,
          decor: decor,
          currency: itemOverride?.currency,
        );
        final priceScale = itemOverride?.priceScale ?? 1;
        if (priceScale != 1) {
          priceTag = Transform.scale(scale: priceScale, child: priceTag);
        }
        if (selected && onPriceDrag != null) {
          priceTag = MouseRegion(
            cursor: SystemMouseCursors.move,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanUpdate: (d) => onPriceDrag!(d.delta),
              onPanEnd: (_) => onPriceDragEnd?.call(),
              child: priceTag,
            ),
          );
        } else {
          priceTag = IgnorePointer(child: priceTag);
        }
        final priceOffset = Offset(
          itemOverride?.priceOffsetX ?? 0,
          itemOverride?.priceOffsetY ?? 0,
        );
        if (priceOffset != Offset.zero) {
          priceTag = Transform.translate(offset: priceOffset, child: priceTag);
        }
        final weightRibbon = weightLabel != null &&
                _flyerWeightUsesRibbon(weightLabel)
            ? _FlyerWeightRibbon(label: _flyerRibbonLabel(weightLabel))
            : null;
        Widget frame = DecoratedBox(
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? (multiSelected
                      ? const Color(0xFFD4A017)
                      : swapMode
                          ? const Color(0xFFF59E0B)
                          : const Color(0xFF2563EB))
                  : (pop == true
                      ? Colors.white.withValues(alpha: 0.85)
                      : _cardBorder),
              width: selected ? 3 : (pop == true ? 1.6 : 1.2),
            ),
            boxShadow: popShadow,
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: OverflowBox(
              alignment: Alignment.center,
              minWidth: contentW,
              maxWidth: contentW,
              minHeight: contentH,
              maxHeight: contentH,
              child: SizedBox(
                width: contentW,
                height: contentH,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 4,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (titleOnTop) ...[
                        titleText,
                        const SizedBox(height: 3),
                      ],
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          clipBehavior: Clip.none,
                          children: [
                            Padding(
                              padding: EdgeInsets.only(
                                top: showRibbon ? 16 : 0,
                              ),
                              child: photo,
                            ),
                            if (showRibbon)
                              Positioned(
                                top: 0,
                                left: 0,
                                right: 0,
                                child: ColoredBox(
                                  color: ribbonColor,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 3,
                                    ),
                                    child: Text(
                                      ribbonText,
                                      textAlign: TextAlign.center,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w900,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            if (weightLabel != null && weightRibbon == null)
                              PositionedDirectional(
                                top: showRibbon ? 20 : 2,
                                start: 2,
                                child: _FlyerWeightPill(label: weightLabel),
                              ),
                            if (merged)
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: 2,
                                child: Center(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: pillColor,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      '${variants.length} أنواع',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w900,
                                        fontSize: 10,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (!titleOnTop) ...[
                        const SizedBox(height: 3),
                        titleText,
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        if (popScale != 1) {
          frame = Transform.scale(scale: popScale, child: frame);
        }
        return Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [
            GestureDetector(
              onTap: onTap,
              onPanStart: onPanStart,
              onPanUpdate: onPanUpdate,
              onPanEnd: onPanEnd,
              onPanCancel: onPanCancel,
              behavior: HitTestBehavior.opaque,
              child: const SizedBox.expand(),
            ),
            Positioned(
              left: frameLeft,
              top: frameTop,
              width: frameW,
              height: frameH,
              child: IgnorePointer(child: frame),
            ),
            if (weightRibbon != null)
              Positioned(
                left: frameLeft - 2,
                top: frameTop - 2,
                child: IgnorePointer(child: weightRibbon),
              ),
            _positionedPriceBadge(
              priceTag,
              badgePosition,
              maxW: maxW,
              maxH: maxH,
              frameW: frameW,
              frameH: frameH,
            ),
            if (showHotPrice)
              _positionedHotPrice(
                badgePosition,
                maxW: maxW,
                maxH: maxH,
                frameW: frameW,
                frameH: frameH,
              ),
            if (selected)
              Positioned(
                top: frameTop + 4,
                right: frameLeft + 4,
                child: IgnorePointer(
                  child: Container(
                    width: 18,
                    height: 18,
                    decoration: const BoxDecoration(
                      color: Color(0xFF2563EB),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.check_rounded,
                      size: 14,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            if (resizeHandle != null)
              Positioned(
                left: frameLeft + 2,
                bottom: frameTop + 2,
                child: resizeHandle!,
              ),
          ],
        );
      },
    );
  }
}

class _OfferPriceBadge extends StatelessWidget {
  const _OfferPriceBadge({
    required this.pounds,
    required this.piasters,
    required this.oldPrice,
    required this.offerPrice,
    required this.compact,
    required this.scale,
    required this.style,
    required this.position,
    required this.decor,
    this.currency,
  });

  /// `EGP` (default), `ج.م`, or `none`.
  final String? currency;

  String? get _currencyLabel => switch (currency) {
        'none' => null,
        null || '' => 'EGP',
        final other => other,
      };

  final int pounds;
  final String piasters;
  final double? oldPrice;
  final double offerPrice;
  final bool compact;
  final double scale;
  final PromoPriceBadgeStyle style;
  final PromoPriceBadgePosition position;
  final PromoSeasonalBadgeDecor decor;

  bool get _showOld => oldPrice != null && oldPrice! > offerPrice + 0.009;

  double get _s => (compact ? 0.9 : 1.0) * scale.clamp(0.8, 1.3);

  bool get _lanternOnStart =>
      position == PromoPriceBadgePosition.topRight ||
      position == PromoPriceBadgePosition.bottomBar;

  @override
  Widget build(BuildContext context) {
    final sticker = Directionality(
      textDirection: TextDirection.ltr,
      child: _sticker(),
    );
    return Stack(
      clipBehavior: Clip.none,
      children: [
        sticker,
        if (decor == PromoSeasonalBadgeDecor.santaHat)
          Positioned(
            top: -14,
            right: -4,
            child: Transform.rotate(
              angle: -0.22,
              child: CustomPaint(
                size: Size(40 * _s, 30 * _s),
                painter: const _SantaHatPainter(),
              ),
            ),
          ),
        if (decor == PromoSeasonalBadgeDecor.ramadanLantern)
          Positioned(
            top: 0,
            left: _lanternOnStart
                ? (position == PromoPriceBadgePosition.bottomBar ? 2 : -24 * _s)
                : null,
            right: _lanternOnStart ? null : -24 * _s,
            child: Transform(
              alignment: Alignment.center,
              transform: Matrix4.diagonal3Values(
                _lanternOnStart ? -1 : 1,
                1,
                1,
              ),
              child: CustomPaint(
                size: Size(24 * _s, 42 * _s),
                painter: const _RamadanLanternPainter(),
              ),
            ),
          ),
      ],
    );
  }

  Widget _sticker() {
    switch (style) {
      case PromoPriceBadgeStyle.yellowBlueSplit:
        return _split(
          radius: 5,
          top: _showOld
              ? _struck(
                  oldPrice!.toStringAsFixed(2),
                  const Color(0xFF3E2723),
                  11 * _s,
                )
              : null,
          topDecoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xFFFFC107), Color(0xFFFF9800)],
            ),
          ),
          bottomColor: const Color(0xFF2962A8),
          offer: _offer(
            color: Colors.white,
            integer: 22 * _s,
            fraction: 12 * _s,
            egpBeside: true,
          ),
        );
      case PromoPriceBadgeStyle.tiltedBlackPill:
        return Transform.rotate(
          angle: -11 * math.pi / 180,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_showOld)
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: 8 * _s,
                    vertical: 2 * _s,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: Colors.black, width: 2),
                  ),
                  child: _struck(
                    oldPrice!.toStringAsFixed(2),
                    Colors.black,
                    11 * _s,
                  ),
                ),
              Transform.translate(
                offset: Offset(0, _showOld ? -6 * _s : 0),
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: 10 * _s,
                    vertical: 4 * _s,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF000000),
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: const [
                      BoxShadow(
                        color: Colors.black26,
                        blurRadius: 4,
                        offset: Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Text(
                    '$pounds.$piasters',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w900,
                      fontSize: 16 * _s,
                      height: 1,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      case PromoPriceBadgeStyle.creamRedBlock:
        return _split(
          radius: 2,
          top: _showOld
              ? _struck(
                  oldPrice!.toStringAsFixed(2),
                  const Color(0xFFC2410C),
                  11 * _s,
                )
              : null,
          topDecoration: const BoxDecoration(color: Color(0xFFFFF4E3)),
          bottomColor: const Color(0xFFE31E24),
          offer: _offer(
            color: Colors.white,
            integer: 20 * _s,
            fraction: 12 * _s,
          ),
        );
      case PromoPriceBadgeStyle.creamBlackBlock:
        return _split(
          radius: 2,
          top: _showOld
              ? _struck(
                  oldPrice!.toStringAsFixed(2),
                  const Color(0xFF9A3412),
                  11 * _s,
                )
              : null,
          topDecoration: const BoxDecoration(color: Color(0xFFFFF4E3)),
          bottomColor: const Color(0xFF000000),
          offer: _offer(
            color: Colors.white,
            integer: 20 * _s,
            fraction: 12 * _s,
          ),
        );
      case PromoPriceBadgeStyle.redYellowTag:
        return _split(
          radius: 12,
          topOfferFirst: true,
          top: _offer(
            color: Colors.white,
            integer: 24 * _s,
            fraction: 12 * _s,
            egpAbove: true,
          ),
          topDecoration: const BoxDecoration(color: Color(0xFFE31E24)),
          bottomColor: const Color(0xFFFFEA00),
          offer: _showOld
              ? _struck(
                  oldPrice!.toStringAsFixed(2),
                  const Color(0xFFE31E24),
                  12 * _s,
                )
              : const SizedBox.shrink(),
          hideBottom: !_showOld,
        );
      case PromoPriceBadgeStyle.classicSafeerSplit:
        return _split(
          radius: 8,
          top: _showOld
              ? _struck(
                  oldPrice!.toStringAsFixed(2),
                  const Color(0xFF0F172A),
                  11 * _s,
                )
              : null,
          topDecoration: BoxDecoration(
            color: Colors.white,
            border: Border.all(color: const Color(0xFFE31E24), width: 1.4),
          ),
          bottomColor: const Color(0xFFE31E24),
          offer: _offer(
            color: Colors.white,
            integer: 22 * _s,
            fraction: 12 * _s,
            egpBeside: true,
          ),
        );
      case PromoPriceBadgeStyle.circular:
        final d = 74 * _s;
        return Container(
          width: d,
          height: d,
          decoration: const BoxDecoration(
            color: Color(0xFFE31E24),
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: Colors.black26,
                blurRadius: 4,
                offset: Offset(0, 2),
              ),
            ],
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_showOld)
                _struck(
                  oldPrice!.toStringAsFixed(2),
                  const Color(0xFFFFE4E6),
                  10 * _s,
                ),
              if (_showOld) SizedBox(height: 2 * _s),
              _offer(
                color: Colors.white,
                integer: 22 * _s,
                fraction: 11 * _s,
                egpAbove: true,
              ),
            ],
          ),
        );
      case PromoPriceBadgeStyle.roundedPill:
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_showOld)
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: 8 * _s,
                  vertical: 5 * _s,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF3F4F6),
                  borderRadius: BorderRadius.horizontal(
                    left: Radius.circular(999 * _s),
                  ),
                ),
                child: _struck(
                  oldPrice!.toStringAsFixed(2),
                  const Color(0xFF6B7280),
                  11 * _s,
                ),
              ),
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: 12 * _s,
                vertical: 4 * _s,
              ),
              decoration: BoxDecoration(
                color: const Color(0xFF0B3D6E),
                borderRadius: _showOld
                    ? BorderRadius.horizontal(
                        right: Radius.circular(999 * _s),
                      )
                    : BorderRadius.circular(999 * _s),
              ),
              child: _offer(
                color: Colors.white,
                integer: 20 * _s,
                fraction: 11 * _s,
                egpBeside: true,
              ),
            ),
          ],
        );
      case PromoPriceBadgeStyle.minimal:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (_showOld)
              _struck(
                oldPrice!.toStringAsFixed(2),
                const Color(0xFF374151),
                12 * _s,
              ),
            _offer(
              color: const Color(0xFFD32F2F),
              integer: 30 * _s,
              fraction: 15 * _s,
              egpBeside: true,
            ),
          ],
        );
    }
  }

  Widget _split({
    required double radius,
    required Widget? top,
    required BoxDecoration topDecoration,
    required Color bottomColor,
    required Widget offer,
    bool topOfferFirst = false,
    bool hideBottom = false,
  }) {
    final topChild = top;
    final showTop = topChild != null;
    return IntrinsicWidth(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showTop)
            DecoratedBox(
              decoration: topDecoration.copyWith(
                borderRadius: BorderRadius.vertical(
                  top: Radius.circular(radius),
                  bottom: hideBottom ? Radius.circular(radius) : Radius.zero,
                ),
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 8 * _s,
                  vertical: topOfferFirst ? 4 * _s : 3 * _s,
                ),
                child: Center(child: topChild),
              ),
            ),
          if (!hideBottom)
            DecoratedBox(
              decoration: BoxDecoration(
                color: bottomColor,
                borderRadius: BorderRadius.vertical(
                  top: showTop ? Radius.zero : Radius.circular(radius),
                  bottom: Radius.circular(radius),
                ),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black26,
                    blurRadius: 3,
                    offset: Offset(0, 1),
                  ),
                ],
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 8 * _s,
                  vertical: 4 * _s,
                ),
                child: Center(child: offer),
              ),
            ),
        ],
      ),
    );
  }

  Widget _offer({
    required Color color,
    required double integer,
    required double fraction,
    bool egpBeside = false,
    bool egpAbove = false,
  }) {
    final label = _currencyLabel;
    final egp = label == null
        ? const SizedBox.shrink()
        : Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: (label == 'EGP' ? 7 : 8) * _s,
              fontWeight: FontWeight.w800,
              height: 1,
              letterSpacing: label == 'EGP' ? 0.3 : 0,
            ),
          );
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$pounds',
          style: TextStyle(
            color: color,
            fontSize: integer,
            fontWeight: FontWeight.w900,
            height: 1,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        Padding(
          padding: EdgeInsets.only(top: 1 * _s, left: 1),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (egpAbove) egp,
              Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '.$piasters',
                    style: TextStyle(
                      color: color,
                      fontSize: fraction,
                      fontWeight: FontWeight.w900,
                      height: 1,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (egpBeside)
                    Padding(
                      padding: EdgeInsets.only(left: 2, bottom: 1 * _s),
                      child: egp,
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _struck(String text, Color color, double size) {
    return Stack(
      alignment: Alignment.center,
      children: [
        Text(
          text,
          style: TextStyle(
            color: color,
            fontSize: size,
            fontWeight: FontWeight.w800,
            height: 1,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const Positioned.fill(
          child: CustomPaint(
            painter: _DiagonalStrikePainter(Color(0xFFE31E24)),
          ),
        ),
      ],
    );
  }
}

class _DiagonalStrikePainter extends CustomPainter {
  const _DiagonalStrikePainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawLine(
      Offset(0, size.height * 0.75),
      Offset(size.width, size.height * 0.25),
      Paint()
        ..color = color
        ..strokeWidth = (size.height * 0.14).clamp(1.2, 2.2)
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _DiagonalStrikePainter oldDelegate) =>
      oldDelegate.color != color;
}

class _SantaHatPainter extends CustomPainter {
  const _SantaHatPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final red = Paint()..color = const Color(0xFFE31E24);
    final shade = Paint()..color = const Color(0xFFB71C1C);
    final cone = Path()
      ..moveTo(w * 0.10, h * 0.70)
      ..quadraticBezierTo(w * 0.22, h * 0.22, w * 0.58, h * 0.16)
      ..quadraticBezierTo(w * 0.78, h * 0.28, w * 0.88, h * 0.70)
      ..close();
    canvas.drawPath(cone, red);
    final side = Path()
      ..moveTo(w * 0.52, h * 0.20)
      ..quadraticBezierTo(w * 0.74, h * 0.34, w * 0.86, h * 0.68)
      ..lineTo(w * 0.50, h * 0.68)
      ..close();
    canvas.drawPath(side, shade);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.02, h * 0.60, w * 0.94, h * 0.28),
        Radius.circular(h * 0.16),
      ),
      Paint()..color = const Color(0xFFE7E2DC),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.04, h * 0.58, w * 0.90, h * 0.22),
        Radius.circular(h * 0.14),
      ),
      Paint()..color = const Color(0xFFFFFBF7),
    );
    final fluff = Paint()..color = Colors.white;
    for (var i = 0; i < 5; i++) {
      canvas.drawCircle(
        Offset(w * (0.16 + i * 0.16), h * 0.66),
        h * 0.075,
        fluff,
      );
    }
    canvas.drawCircle(
      Offset(w * 0.70, h * 0.15),
      h * 0.13,
      Paint()..color = const Color(0xFFE4E4E4),
    );
    canvas.drawCircle(
      Offset(w * 0.68, h * 0.13),
      h * 0.12,
      Paint()..color = Colors.white,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _RamadanLanternPainter extends CustomPainter {
  const _RamadanLanternPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final gold = const Color(0xFFE6B325);
    final goldDark = const Color(0xFF8A5A00);
    final stroke = Paint()
      ..color = goldDark
      ..style = PaintingStyle.stroke
      ..strokeWidth = (w * 0.06).clamp(1.0, 1.8);
    final fill = Paint()..color = gold;
    canvas.drawCircle(Offset(w * 0.5, h * 0.07), w * 0.12, stroke);
    canvas.drawLine(
      Offset(w * 0.5, h * 0.13),
      Offset(w * 0.5, h * 0.20),
      stroke,
    );
    final dome = Path()
      ..moveTo(w * 0.28, h * 0.32)
      ..quadraticBezierTo(w * 0.50, h * 0.16, w * 0.72, h * 0.32)
      ..close();
    canvas.drawPath(dome, fill);
    canvas.drawPath(dome, stroke);
    canvas.drawCircle(Offset(w * 0.5, h * 0.18), w * 0.045, fill);
    final body = Path();
    final cx = w * 0.5;
    final cy = h * 0.56;
    final rx = w * 0.40;
    final ry = h * 0.22;
    for (var i = 0; i < 8; i++) {
      final angle = -math.pi / 2 + i * math.pi / 4;
      final point = Offset(cx + rx * math.cos(angle), cy + ry * math.sin(angle));
      if (i == 0) {
        body.moveTo(point.dx, point.dy);
      } else {
        body.lineTo(point.dx, point.dy);
      }
    }
    body.close();
    canvas.drawPath(body, Paint()..color = const Color(0xFFF6D36B));
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(cx, cy),
          width: w * 0.36,
          height: h * 0.26,
        ),
        const Radius.circular(2),
      ),
      Paint()..color = const Color(0xFFFFB300),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(cx - w * 0.05, cy - h * 0.02),
          width: w * 0.08,
          height: h * 0.14,
        ),
        const Radius.circular(2),
      ),
      Paint()..color = const Color(0xFFFFF3C4),
    );
    canvas.drawPath(body, stroke);
    final base = Path()
      ..moveTo(w * 0.30, h * 0.78)
      ..lineTo(w * 0.70, h * 0.78)
      ..lineTo(w * 0.80, h * 0.90)
      ..lineTo(w * 0.20, h * 0.90)
      ..close();
    canvas.drawPath(base, Paint()..color = goldDark);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.22, h * 0.90, w * 0.56, h * 0.055),
        const Radius.circular(1.5),
      ),
      fill,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

@visibleForTesting
Widget debugFlyerProductCard({
  required Product product,
  PromoPriceBadgeStyle style = PromoPriceBadgeStyle.yellowBlueSplit,
  PromoSeasonalBadgeDecor decor = PromoSeasonalBadgeDecor.none,
  PromoPriceBadgePosition position = PromoPriceBadgePosition.topLeft,
  double cardScale = 1,
  bool slotIsFrame = false,
  PromoItemOverride? itemOverride,
}) {
  return _FlyerProductCard(
    product: product,
    compact: false,
    imageScale: 1,
    nameFontSize: 14,
    priceBadgeScale: 1,
    priceBadgeStyle: style,
    priceBadgePosition: position,
    cardScale: cardScale,
    slotIsFrame: slotIsFrame,
    seasonalDecor: decor,
    selected: false,
    swapMode: false,
    pillColor: const Color(0xFFE31E24),
    ribbonColor: const Color(0xFF2962A8),
    itemOverride: itemOverride,
  );
}
