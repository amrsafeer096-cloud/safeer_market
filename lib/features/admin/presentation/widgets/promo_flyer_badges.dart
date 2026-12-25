part of 'promotional_magazine_generator.dart';

/// «250 GM» → (`250`, `GM`).
(String, String) _splitWeightLabel(String label) {
  final match =
      RegExp(r'^(\d+(?:[.,]\d+)?)\s*(.*)$').firstMatch(label.trim());
  if (match == null) return (label.trim(), '');
  return (match.group(1)!, (match.group(2) ?? '').trim());
}

/// Weight badge in one of four shapes. Sizes follow [scale].
class _WeightBadge extends StatelessWidget {
  const _WeightBadge({
    required this.label,
    required this.shape,
    required this.color,
    required this.corner,
    this.scale = 1,
  });

  final String label;
  final PromoWeightBadgeShape shape;
  final Color color;
  final PromoWeightBadgeCorner corner;
  final double scale;

  static const _green = Color(0xFF15803D);

  @override
  Widget build(BuildContext context) {
    final s = scale.isFinite ? scale.clamp(0.5, 2.0).toDouble() : 1.0;
    final (amount, unit) = _splitWeightLabel(label);
    return switch (shape) {
      PromoWeightBadgeShape.circle => _circle(amount, unit, s),
      PromoWeightBadgeShape.pill => _pill(amount, unit, s),
      PromoWeightBadgeShape.ribbon => _ribbon(amount, unit, s),
      PromoWeightBadgeShape.triangle => _triangle(amount, unit, s),
    };
  }

  Widget _circle(String amount, String unit, double s) {
    final d = 46 * s;
    return Container(
      width: d,
      height: d,
      padding: EdgeInsets.all(5 * s),
      decoration: BoxDecoration(
        color: Colors.white,
        shape: BoxShape.circle,
        border: Border.all(color: color, width: 2.4 * s),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.12),
            blurRadius: 4 * s,
            offset: Offset(0, 1.5 * s),
          ),
        ],
      ),
      child: FittedBox(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              amount,
              style: TextStyle(
                color: color == _green ? const Color(0xFFE31E24) : _green,
                fontWeight: FontWeight.w900,
                fontSize: 16,
                height: 1,
              ),
            ),
            if (unit.isNotEmpty)
              Text(
                unit,
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.w900,
                  fontSize: 10,
                  height: 1.1,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _pill(String amount, String unit, double s) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 8 * s, vertical: 3.5 * s),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color, width: 1.4 * s),
      ),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: amount,
              style: TextStyle(
                color: _green,
                fontWeight: FontWeight.w900,
                fontSize: 11 * s,
                height: 1,
              ),
            ),
            if (unit.isNotEmpty)
              TextSpan(
                text: ' $unit',
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.w900,
                  fontSize: 9.5 * s,
                  height: 1,
                ),
              ),
          ],
        ),
        maxLines: 1,
      ),
    );
  }

  Widget _ribbon(String amount, String unit, double s) {
    return ClipPath(
      clipper: _RibbonTagClipper(notchOnRight: !corner.isRight),
      child: Container(
        color: color,
        padding: EdgeInsets.fromLTRB(
          (corner.isRight ? 8 : 13) * s,
          4 * s,
          (corner.isRight ? 13 : 8) * s,
          4 * s,
        ),
        child: Text(
          unit.isEmpty ? amount : '$amount $unit',
          maxLines: 1,
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w900,
            fontSize: 11 * s,
            height: 1,
          ),
        ),
      ),
    );
  }

  Widget _triangle(String amount, String unit, double s) {
    final side = 70 * s;
    final sign = corner == PromoWeightBadgeCorner.topLeft ||
            corner == PromoWeightBadgeCorner.bottomRight
        ? -1.0
        : 1.0;
    return SizedBox(
      width: side,
      height: side,
      child: Stack(
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _CornerTrianglePainter(color: color, corner: corner),
            ),
          ),
          Align(
            alignment: Alignment(
              corner.isRight ? 0.38 : -0.38,
              corner.isTop ? -0.38 : 0.38,
            ),
            child: Transform.rotate(
              angle: sign * math.pi / 4,
              child: Text(
                unit.isEmpty ? amount : '$amount $unit',
                maxLines: 1,
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                  fontSize: 10 * s,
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

class _RibbonTagClipper extends CustomClipper<Path> {
  const _RibbonTagClipper({required this.notchOnRight});

  final bool notchOnRight;

  @override
  Path getClip(Size size) {
    final notch = size.height * 0.32;
    final w = size.width;
    final h = size.height;
    if (notchOnRight) {
      return Path()
        ..moveTo(0, 0)
        ..lineTo(w, 0)
        ..lineTo(w - notch, h / 2)
        ..lineTo(w, h)
        ..lineTo(0, h)
        ..close();
    }
    return Path()
      ..moveTo(0, 0)
      ..lineTo(w, 0)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..lineTo(notch, h / 2)
      ..close();
  }

  @override
  bool shouldReclip(covariant _RibbonTagClipper oldClipper) =>
      oldClipper.notchOnRight != notchOnRight;
}

class _CornerTrianglePainter extends CustomPainter {
  const _CornerTrianglePainter({required this.color, required this.corner});

  final Color color;
  final PromoWeightBadgeCorner corner;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final (a, b, c) = switch (corner) {
      PromoWeightBadgeCorner.topLeft =>
        (Offset.zero, Offset(w, 0), Offset(0, h)),
      PromoWeightBadgeCorner.topRight =>
        (Offset(w, 0), Offset.zero, Offset(w, h)),
      PromoWeightBadgeCorner.bottomLeft =>
        (Offset(0, h), Offset.zero, Offset(w, h)),
      PromoWeightBadgeCorner.bottomRight =>
        (Offset(w, h), Offset(w, 0), Offset(0, h)),
    };
    final path = Path()
      ..moveTo(a.dx, a.dy)
      ..lineTo(b.dx, b.dy)
      ..lineTo(c.dx, c.dy)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
    canvas.drawLine(
      b,
      c,
      Paint()
        ..color = Colors.white
        ..strokeWidth = 1.4,
    );
  }

  @override
  bool shouldRepaint(covariant _CornerTrianglePainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.corner != corner;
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
    this.onWeightDrag,
    this.weightDefaults = const _WeightBadgeDefaults(),
    this.surface,
  });

  /// Card look on a company background; null = the normal white card.
  final PromoCardSurface? surface;

  /// Selected card in the editor: dragging the price tag moves it.
  final ValueChanged<Offset>? onPriceDrag;
  final VoidCallback? onPriceDragEnd;

  /// Selected card: dragging the weight badge moves it (ends via
  /// [onPriceDragEnd]).
  final ValueChanged<Offset>? onWeightDrag;
  final _WeightBadgeDefaults weightDefaults;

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

  Widget _positionedWeightBadge(
    String label,
    PromoPriceBadgePosition pricePosition, {
    required double frameLeft,
    required double frameTop,
    required double ribbonOffset,
  }) {
    final o = itemOverride;
    final corner = o?.weightBadgePosition ??
        weightDefaults.corner ??
        PromoWeightBadgeCorner.oppositeOf(pricePosition);
    final shape = o?.weightBadgeShape ?? weightDefaults.shape;
    Widget badge = _WeightBadge(
      label: label,
      shape: shape,
      color: o?.weightBadgeColor ?? weightDefaults.color,
      corner: corner,
      scale: o?.weightBadgeScale ?? weightDefaults.scale,
    );
    final drag = onWeightDrag;
    if (selected && drag != null) {
      badge = MouseRegion(
        cursor: SystemMouseCursors.move,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanUpdate: (d) => drag(d.delta),
          onPanEnd: (_) => onPriceDragEnd?.call(),
          child: badge,
        ),
      );
    } else {
      badge = IgnorePointer(child: badge);
    }
    final offset = Offset(o?.weightOffsetX ?? 0, o?.weightOffsetY ?? 0);
    if (offset != Offset.zero) {
      badge = Transform.translate(offset: offset, child: badge);
    }
    final inset = shape == PromoWeightBadgeShape.triangle ? 0.0 : 4.0;
    final vertical = frameTop + inset + (corner.isTop ? ribbonOffset : 0);
    final horizontal = frameLeft + inset;
    return Positioned(
      key: ValueKey('weight-badge-${product.id}-$label'),
      top: corner.isTop ? vertical : null,
      bottom: corner.isTop ? null : vertical,
      right: corner.isRight ? horizontal : null,
      left: corner.isRight ? null : horizontal,
      child: badge,
    );
  }

  @override
  Widget build(BuildContext context) {
    final prices = _cardPrices(product, itemOverride);
    final listPrice = prices.list;
    final offerPrice = prices.offer;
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
    final showWeight = itemOverride?.hideWeightPill == true
        ? false
        : (itemOverride?.showWeightBadge ?? weightDefaults.visible);
    final weightLabel = !showWeight
        ? null
        : (itemOverride?.weightDisplayUnit?.badge ??
            ((customWeight != null && customWeight.isNotEmpty)
                ? customWeight
                : _packBadge));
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
    // «إخفاء إطار الكارت»: no fill / border / shadow; content is untouched.
    final frameOverride = itemOverride?.showCardFrame;
    final frameless = frameOverride == false;
    final surface = frameOverride == true &&
            this.surface == PromoCardSurface.transparent
        ? PromoCardSurface.white
        : this.surface;
    final customBg = frameless ? null : itemOverride?.cardBgColor;
    final cardBg = frameless
        ? Colors.transparent
        : customBg ??
            switch (surface) {
              PromoCardSurface.transparent => Colors.transparent,
              PromoCardSurface.glass => Colors.white.withValues(alpha: 0.72),
              _ => Colors.white,
            };
    final darkCard = customBg != null && _isDarkCardBg(customBg);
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
    final customArt = itemOverride?.cardImages ?? const <Uint8List>[];
    final hasUrlArt = Product.isValidImageUrl(pastedUrl);
    final photoUrl =
        hasUrlArt ? pastedUrl : (product.hasValidImageUrl ? product.imageUrl : null);
    // User photos replace everything: app photos, merged art, placeholders.
    final Widget art;
    if (customArt.isNotEmpty) {
      art = _CustomCardArt(
        key: ValueKey('card-custom-art-${product.id}'),
        images: customArt,
      );
    } else if (hasUrlArt) {
      art = ProductImage(
        imageUrl: pastedUrl,
        fit: BoxFit.contain,
        alignment: Alignment.bottomCenter,
        placeholderBackground: false,
      );
    } else if (merged && artVariants.length > 1) {
      art = _MergedVariantArt(
        key: ValueKey('card-merged-art-${product.id}'),
        products: artVariants,
        overrides: variantOverrides,
      );
    } else if (merged && artVariants.first.id != product.id) {
      art = ProductImage(
        imageUrl: artVariants.first.hasValidImageUrl
            ? artVariants.first.imageUrl
            : null,
        fit: BoxFit.contain,
        alignment: Alignment.bottomCenter,
        placeholderBackground: false,
      );
    } else if (itemOverride?.cutoutBytes != null &&
        itemOverride!.cutoutBytes!.isNotEmpty) {
      art = Image.memory(
        itemOverride!.cutoutBytes!,
        fit: BoxFit.contain,
        alignment: Alignment.bottomCenter,
        gaplessPlayback: true,
      );
    } else {
      art = ProductImage(
        imageUrl: photoUrl,
        fit: BoxFit.contain,
        alignment: Alignment.bottomCenter,
        placeholderBackground: false,
      );
    }
    Widget photo = Transform.scale(
      scale: zoom.toDouble(),
      alignment: Alignment.bottomCenter,
      child: art,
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
        final baseTag = itemOverride?.priceTag ?? PromoPriceTagStyle.none;
        Widget priceTag = _tagPreview(product.id, (edit) {
          final tag = edit?.tag?.call(baseTag) ?? baseTag;
          final priceScale = edit?.scale ?? itemOverride?.priceScale ?? 1;
          final badge = _OfferPriceBadge(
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
            tag: edit?.rotation == null
                ? tag
                : tag.copyWith(rotation: edit!.rotation),
          );
          return priceScale == 1
              ? badge
              : Transform.scale(scale: priceScale, child: badge);
        });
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
        final weightBadge = weightLabel == null
            ? null
            : _positionedWeightBadge(
                weightLabel,
                badgePosition,
                frameLeft: frameLeft,
                frameTop: frameTop,
                ribbonOffset: showRibbon ? 18 : 0,
              );
        final radius = surface == PromoCardSurface.white ? 14.0 : 12.0;
        final restBorder = switch (surface) {
          PromoCardSurface.transparent => Colors.transparent,
          PromoCardSurface.white => const Color(0x14000000),
          PromoCardSurface.glass => Colors.white.withValues(alpha: 0.65),
          null => _cardBorder,
        };
        final restShadow = frameless
            ? const <BoxShadow>[]
            : surface == PromoCardSurface.white && pop == null
                ? const <BoxShadow>[
                    BoxShadow(
                      color: Color(0x1F000000),
                      blurRadius: 10,
                      offset: Offset(0, 3),
                    ),
                  ]
                : popShadow;
        Widget frame = DecoratedBox(
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(radius),
            // Frameless cards only show the (non-printed) selection outline.
            border: frameless && !selected
                ? null
                : Border.all(
                    color: selected
                        ? (multiSelected
                            ? const Color(0xFFD4A017)
                            : swapMode
                                ? const Color(0xFFF59E0B)
                                : const Color(0xFF2563EB))
                        : (pop == true
                            ? Colors.white.withValues(alpha: 0.85)
                            : restBorder),
                    width: selected ? 3 : (pop == true ? 1.6 : 1.2),
                  ),
            boxShadow: restShadow,
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(radius),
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
            if (weightBadge != null) weightBadge,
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

/// User photos on a card: one fills the photo area, several sit side by
/// side (two rows from four up).
class _CustomCardArt extends StatelessWidget {
  const _CustomCardArt({super.key, required this.images});

  final List<Uint8List> images;

  Widget _one(Uint8List bytes) => Image.memory(
        bytes,
        fit: BoxFit.contain,
        alignment: Alignment.bottomCenter,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
      );

  Widget _row(List<Uint8List> row) => Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final bytes in row)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: _one(bytes),
              ),
            ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    if (images.length == 1) return SizedBox.expand(child: _one(images.first));
    if (images.length <= 3) return _row(images);
    final split = (images.length / 2).ceil();
    return Column(
      children: [
        Expanded(child: _row(images.sublist(0, split))),
        const SizedBox(height: 2),
        Expanded(child: _row(images.sublist(split))),
      ],
    );
  }
}

/// Uncommitted price-tag slider value for the listed cards / stamps.
/// Only listening badges rebuild while dragging; the edit is committed
/// (one undo step) on slider release and the preview cleared.
typedef PromoTagEdit = ({
  PromoPriceTagStyle Function(PromoPriceTagStyle)? tag,
  double? scale,
  double? rotation,
});

final _priceTagPreview =
    ValueNotifier<({Set<String> ids, PromoTagEdit edit})?>(null);

Widget _tagPreview(String id, Widget Function(PromoTagEdit? edit) build) {
  return ValueListenableBuilder<({Set<String> ids, PromoTagEdit edit})?>(
    valueListenable: _priceTagPreview,
    builder: (_, p, __) => build(p != null && p.ids.contains(id) ? p.edit : null),
  );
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
    this.tag = PromoPriceTagStyle.none,
  });

  /// `EGP` (default), `ج.م`, or `none`.
  final String? currency;

  /// Colours / digits / gap / layout / rotation on top of [style].
  final PromoPriceTagStyle tag;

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

  bool get _showOld =>
      !tag.hideOld && oldPrice != null && oldPrice! > offerPrice + 0.009;

  double get _s => (compact ? 0.9 : 1.0) * scale.clamp(0.8, 1.3);

  bool get _lanternOnStart =>
      position == PromoPriceBadgePosition.topRight ||
      position == PromoPriceBadgePosition.bottomBar;

  FontWeight get _offerWeight => _weightOf(tag.fontWeight) ?? FontWeight.w900;

  FontWeight get _oldWeight => _weightOf(tag.fontWeight) ?? FontWeight.w800;

  static FontWeight? _weightOf(int? w) =>
      w == null ? null : FontWeight.values[(w ~/ 100 - 1).clamp(0, 8)];

  Color _bg(Color preset) => tag.bgColor ?? preset;

  Color _bg2(Color preset) => tag.bg2Color ?? preset;

  bool get _horizontal => tag.layout == PromoPriceTagLayout.horizontal;

  bool _offerFirst(bool preset) => switch (tag.layout) {
        null => preset,
        PromoPriceTagLayout.verticalReversed => true,
        _ => false,
      };

  @override
  Widget build(BuildContext context) {
    Widget sticker = Directionality(
      textDirection: TextDirection.ltr,
      child: _sticker(),
    );
    if (tag.rotation != 0) {
      sticker = Transform.rotate(
        angle: tag.rotation * math.pi / 180,
        child: sticker,
      );
    }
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

  Widget? _old(Color color, double size) =>
      _showOld ? _struck(oldPrice!.toStringAsFixed(2), color, size) : null;

  /// Old + offer stacked per [PromoPriceTagStyle.layout] / gap.
  Widget _pair(
    Widget? old,
    Widget offer, {
    required double gap,
    bool offerFirst = false,
  }) {
    if (old == null) return offer;
    final horizontal = _horizontal;
    final reversed = _offerFirst(offerFirst);
    final first = reversed ? offer : old;
    final second = reversed ? old : offer;
    final g = tag.gap ?? gap;
    final children = [
      first,
      horizontal
          ? SizedBox(width: math.max(g, 0))
          : SizedBox(height: math.max(g, 0)),
      Transform.translate(
        offset: horizontal
            ? Offset(math.min(g, 0), 0)
            : Offset(0, math.min(g, 0)),
        child: second,
      ),
    ];
    return horizontal
        ? Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: children,
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: children,
          );
  }

  Widget _sticker() {
    switch (style) {
      case PromoPriceBadgeStyle.yellowBlueSplit:
        return _split(
          radius: 5,
          old: _old(const Color(0xFF3E2723), 11 * _s),
          oldDecoration: tag.bg2Color != null
              ? BoxDecoration(color: tag.bg2Color)
              : const BoxDecoration(
                  gradient: LinearGradient(
                    colors: [Color(0xFFFFC107), Color(0xFFFF9800)],
                  ),
                ),
          offerColor: _bg(const Color(0xFF2962A8)),
          offer: _offer(
            color: Colors.white,
            integer: 22 * _s,
            fraction: 12 * _s,
            egpBeside: true,
          ),
        );
      case PromoPriceBadgeStyle.tiltedBlackPill:
        final old = _showOld
            ? Container(
                padding: EdgeInsets.symmetric(
                  horizontal: 8 * _s,
                  vertical: 2 * _s,
                ),
                decoration: BoxDecoration(
                  color: _bg2(Colors.white),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: Colors.black, width: 2),
                ),
                child: _struck(
                  oldPrice!.toStringAsFixed(2),
                  Colors.black,
                  11 * _s,
                ),
              )
            : null;
        return Transform.rotate(
          angle: -11 * math.pi / 180,
          child: _pair(
            old,
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: 10 * _s,
                vertical: 4 * _s,
              ),
              decoration: BoxDecoration(
                color: _bg(const Color(0xFF000000)),
                borderRadius: BorderRadius.circular(999),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black26,
                    blurRadius: 4,
                    offset: Offset(0, 2),
                  ),
                ],
              ),
              child: _digits(
                '$pounds.$piasters',
                tag.offerColor ?? Colors.white,
                16 * _s * tag.offerSize,
                _offerWeight,
              ),
            ),
            gap: -6 * _s,
          ),
        );
      case PromoPriceBadgeStyle.creamRedBlock:
        return _split(
          radius: 2,
          old: _old(const Color(0xFFC2410C), 11 * _s),
          oldDecoration:
              BoxDecoration(color: _bg2(const Color(0xFFFFF4E3))),
          offerColor: _bg(const Color(0xFFE31E24)),
          offer: _offer(
            color: Colors.white,
            integer: 20 * _s,
            fraction: 12 * _s,
          ),
        );
      case PromoPriceBadgeStyle.creamBlackBlock:
        return _split(
          radius: 2,
          old: _old(const Color(0xFF9A3412), 11 * _s),
          oldDecoration:
              BoxDecoration(color: _bg2(const Color(0xFFFFF4E3))),
          offerColor: _bg(const Color(0xFF000000)),
          offer: _offer(
            color: Colors.white,
            integer: 20 * _s,
            fraction: 12 * _s,
          ),
        );
      case PromoPriceBadgeStyle.redYellowTag:
        return _split(
          radius: 12,
          offerFirstByDefault: true,
          old: _old(const Color(0xFFE31E24), 12 * _s),
          oldDecoration:
              BoxDecoration(color: _bg2(const Color(0xFFFFEA00))),
          offerColor: _bg(const Color(0xFFE31E24)),
          offerShadow: false,
          offer: _offer(
            color: Colors.white,
            integer: 24 * _s,
            fraction: 12 * _s,
            egpAbove: true,
          ),
        );
      case PromoPriceBadgeStyle.classicSafeerSplit:
        return _split(
          radius: 8,
          old: _old(const Color(0xFF0F172A), 11 * _s),
          oldDecoration: BoxDecoration(
            color: _bg2(Colors.white),
            border: Border.all(color: const Color(0xFFE31E24), width: 1.4),
          ),
          offerColor: _bg(const Color(0xFFE31E24)),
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
          decoration: BoxDecoration(
            color: _bg(const Color(0xFFE31E24)),
            shape: BoxShape.circle,
            boxShadow: const [
              BoxShadow(
                color: Colors.black26,
                blurRadius: 4,
                offset: Offset(0, 2),
              ),
            ],
          ),
          padding: EdgeInsets.all(6 * _s),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: _pair(
              _old(const Color(0xFFFFE4E6), 10 * _s),
              _offer(
                color: Colors.white,
                integer: 22 * _s,
                fraction: 11 * _s,
                egpAbove: true,
              ),
              gap: 2 * _s,
            ),
          ),
        );
      case PromoPriceBadgeStyle.roundedPill:
        final pill = Radius.circular(999 * _s);
        final row = tag.layout == null || _horizontal;
        final joined = _showOld && row && (tag.gap ?? 0) <= 0;
        final old = _showOld
            ? Container(
                padding: EdgeInsets.symmetric(
                  horizontal: 8 * _s,
                  vertical: 5 * _s,
                ),
                decoration: BoxDecoration(
                  color: _bg2(const Color(0xFFF3F4F6)),
                  borderRadius: joined
                      ? BorderRadius.horizontal(left: pill)
                      : BorderRadius.all(pill),
                ),
                child: _struck(
                  oldPrice!.toStringAsFixed(2),
                  const Color(0xFF6B7280),
                  11 * _s,
                ),
              )
            : null;
        final offer = Container(
          padding: EdgeInsets.symmetric(
            horizontal: 12 * _s,
            vertical: 4 * _s,
          ),
          decoration: BoxDecoration(
            color: _bg(const Color(0xFF0B3D6E)),
            borderRadius: joined
                ? BorderRadius.horizontal(right: pill)
                : BorderRadius.all(pill),
          ),
          child: _offer(
            color: Colors.white,
            integer: 20 * _s,
            fraction: 11 * _s,
            egpBeside: true,
          ),
        );
        if (!row) return _pair(old, offer, gap: 2 * _s);
        if (old == null) return offer;
        final g = tag.gap ?? 0;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            old,
            SizedBox(width: math.max(g, 0)),
            Transform.translate(
              offset: Offset(math.min(g, 0), 0),
              child: offer,
            ),
          ],
        );
      case PromoPriceBadgeStyle.minimal:
        return _pair(
          _old(const Color(0xFF374151), 12 * _s),
          _offer(
            color: const Color(0xFFD32F2F),
            integer: 30 * _s,
            fraction: 15 * _s,
            egpBeside: true,
          ),
          gap: 0,
        );
    }
  }

  /// Old-price box + offer box; order / direction / gap from [tag].
  Widget _split({
    required double radius,
    required Widget? old,
    required BoxDecoration oldDecoration,
    required Color offerColor,
    required Widget offer,
    bool offerFirstByDefault = false,
    bool offerShadow = true,
  }) {
    final horizontal = _horizontal;
    final gap = math.max(tag.gap ?? 0, 0.0);
    final offerDecoration = BoxDecoration(
      color: offerColor,
      boxShadow: offerShadow
          ? const [
              BoxShadow(
                color: Colors.black26,
                blurRadius: 3,
                offset: Offset(0, 1),
              ),
            ]
          : null,
    );
    var sections = <(Widget, BoxDecoration, bool)>[
      if (old != null) (old, oldDecoration, false),
      (offer, offerDecoration, true),
    ];
    if (_offerFirst(offerFirstByDefault)) {
      sections = sections.reversed.toList();
    }
    final r = Radius.circular(radius);
    BorderRadius corners(int i) {
      if (sections.length == 1 || gap > 0) return BorderRadius.all(r);
      if (horizontal) {
        return i == 0
            ? BorderRadius.horizontal(left: r)
            : BorderRadius.horizontal(right: r);
      }
      return i == 0
          ? BorderRadius.vertical(top: r)
          : BorderRadius.vertical(bottom: r);
    }

    final children = <Widget>[
      for (var i = 0; i < sections.length; i++) ...[
        if (i > 0 && gap > 0)
          horizontal ? SizedBox(width: gap) : SizedBox(height: gap),
        DecoratedBox(
          decoration: sections[i].$2.copyWith(borderRadius: corners(i)),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 8 * _s,
              vertical: (sections[i].$3 ? 4 : 3) * _s,
            ),
            child: Center(child: sections[i].$1),
          ),
        ),
      ],
    ];
    return horizontal
        ? IntrinsicHeight(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          )
        : IntrinsicWidth(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          );
  }

  /// Digits with the optional «حدود للرقم» stroke underneath.
  Widget _digits(String text, Color color, double size, FontWeight weight) {
    final base = TextStyle(
      fontSize: size,
      fontWeight: weight,
      height: 1,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final fill = Text(text, style: base.copyWith(color: color));
    final outline = tag.outlineColor;
    if (outline == null || tag.outlineWidth <= 0) return fill;
    return Stack(
      children: [
        Text(
          text,
          style: base.copyWith(
            foreground: Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = tag.outlineWidth * 2
              ..strokeJoin = StrokeJoin.round
              ..color = outline,
          ),
        ),
        fill,
      ],
    );
  }

  Widget _offer({
    required Color color,
    required double integer,
    required double fraction,
    bool egpBeside = false,
    bool egpAbove = false,
  }) {
    final c = tag.offerColor ?? color;
    final label = _currencyLabel;
    final egp = label == null
        ? const SizedBox.shrink()
        : Text(
            label,
            style: TextStyle(
              color: c,
              fontSize: (label == 'EGP' ? 7 : 8) * _s * tag.offerSize,
              fontWeight: FontWeight.w800,
              height: 1,
              letterSpacing: label == 'EGP' ? 0.3 : 0,
            ),
          );
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _digits('$pounds', c, integer * tag.offerSize, _offerWeight),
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
                  _digits(
                    '.$piasters',
                    c,
                    fraction * tag.offerSize,
                    _offerWeight,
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
        _digits(
          text,
          tag.oldColor ?? color,
          size * tag.oldSize,
          _oldWeight,
        ),
        Positioned.fill(
          child: CustomPaint(
            painter: _DiagonalStrikePainter(
              tag.strikeColor ?? const Color(0xFFE31E24),
            ),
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
