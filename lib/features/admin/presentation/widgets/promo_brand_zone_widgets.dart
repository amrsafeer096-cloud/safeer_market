part of 'promotional_magazine_generator.dart';

/// Full-page supplier / brand co-op layout. Standard magazine pages keep
/// [_FlyerPage]; this widget is only built when the page layout is a brand ad.
class _BrandAdPage extends StatelessWidget {
  const _BrandAdPage({
    required this.config,
    required this.productsById,
    required this.itemOverrides,
    required this.mergedByPrimary,
    required this.selectedZoneId,
    required this.selectedProductId,
    this.selectedIds = const {},
    required this.showSelection,
    required this.interactive,
    required this.swapMode,
    required this.style,
    required this.effectivePrimary,
    required this.effectiveAccent,
    required this.onZoneTap,
    required this.onZoneUpload,
    required this.onZoneClearBg,
    required this.onZoneAddProducts,
    required this.onZoneAddOverlay,
    required this.onProductTap,
    required this.onPlacementMoved,
    required this.onPlacementScaled,
    required this.onOverlayMoved,
    required this.onDragActiveChanged,
    required this.dragPixels,
    required this.resizeFactor,
    required this.gestureLeader,
    required this.canvasZoom,
  });

  final PromoBrandPageConfig config;
  final Map<String, Product> productsById;
  final Map<String, PromoItemOverride> itemOverrides;
  final Map<String, List<Product>> mergedByPrimary;
  final PromoBrandZoneId? selectedZoneId;
  final String? selectedProductId;
  final Set<String> selectedIds;
  final bool showSelection;
  final bool interactive;
  final bool swapMode;
  final PromoStudioStyleSettings style;
  final Color effectivePrimary;
  final Color effectiveAccent;
  final ValueChanged<PromoBrandZoneId> onZoneTap;
  final ValueChanged<PromoBrandZoneId> onZoneUpload;
  final ValueChanged<PromoBrandZoneId> onZoneClearBg;
  final ValueChanged<PromoBrandZoneId> onZoneAddProducts;
  final ValueChanged<PromoBrandZoneId> onZoneAddOverlay;
  final void Function(PromoBrandZoneId zoneId, Product product) onProductTap;
  final void Function(
    PromoBrandZoneId zoneId,
    String productId,
    double x,
    double y,
  ) onPlacementMoved;
  final void Function(
    PromoBrandZoneId zoneId,
    String productId,
    double scale,
  ) onPlacementScaled;
  final void Function(
    PromoBrandZoneId zoneId,
    String overlayId,
    double x,
    double y,
  ) onOverlayMoved;
  final ValueChanged<bool> onDragActiveChanged;
  final ValueNotifier<Offset> dragPixels;
  final ValueNotifier<double> resizeFactor;
  final ValueNotifier<String?> gestureLeader;
  final double canvasZoom;

  @override
  Widget build(BuildContext context) {
    final zones = zonesForLayout(config.layout);
    final pageW = _PromoMagazineDialogState._pageW;
    final pageH = _PromoMagazineDialogState._pageH;
    return AbsorbPointer(
      absorbing: !interactive,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: SizedBox(
          width: pageW,
          height: pageH,
          child: ColoredBox(
            color: Colors.white,
            child: Stack(
              children: [
                for (final zoneId in zones)
                  _positionedZone(zoneId, pageW, pageH),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _positionedZone(PromoBrandZoneId zoneId, double pageW, double pageH) {
    final rect = zoneRect(config.layout, zoneId);
    return Positioned(
      left: rect.left * pageW,
      top: rect.top * pageH,
      width: rect.width * pageW,
      height: rect.height * pageH,
      child: _BrandZoneCanvas(
        zone: config.zone(zoneId),
        productsById: productsById,
        itemOverrides: itemOverrides,
        mergedByPrimary: mergedByPrimary,
        selected: showSelection && selectedZoneId == zoneId,
        selectedProductId: selectedProductId,
        selectedIds: selectedIds,
        showSelection: showSelection,
        interactive: interactive,
        swapMode: swapMode,
        style: style,
        effectivePrimary: effectivePrimary,
        effectiveAccent: effectiveAccent,
        onZoneTap: () => onZoneTap(zoneId),
        onZoneUpload: () => onZoneUpload(zoneId),
        onZoneClearBg: () => onZoneClearBg(zoneId),
        onZoneAddProducts: () => onZoneAddProducts(zoneId),
        onZoneAddOverlay: () => onZoneAddOverlay(zoneId),
        onProductTap: (product) => onProductTap(zoneId, product),
        onPlacementMoved: (productId, x, y) =>
            onPlacementMoved(zoneId, productId, x, y),
        onPlacementScaled: (productId, scale) =>
            onPlacementScaled(zoneId, productId, scale),
        onOverlayMoved: (overlayId, x, y) =>
            onOverlayMoved(zoneId, overlayId, x, y),
        onDragActiveChanged: onDragActiveChanged,
        dragPixels: dragPixels,
        resizeFactor: resizeFactor,
        gestureLeader: gestureLeader,
        canvasZoom: canvasZoom,
      ),
    );
  }
}

class _BrandZoneCanvas extends StatelessWidget {
  const _BrandZoneCanvas({
    required this.zone,
    required this.productsById,
    required this.itemOverrides,
    required this.mergedByPrimary,
    required this.selected,
    required this.selectedProductId,
    this.selectedIds = const {},
    required this.showSelection,
    required this.interactive,
    required this.swapMode,
    required this.style,
    required this.effectivePrimary,
    required this.effectiveAccent,
    required this.onZoneTap,
    required this.onZoneUpload,
    required this.onZoneClearBg,
    required this.onZoneAddProducts,
    required this.onZoneAddOverlay,
    required this.onProductTap,
    required this.onPlacementMoved,
    required this.onPlacementScaled,
    required this.onOverlayMoved,
    required this.onDragActiveChanged,
    required this.dragPixels,
    required this.resizeFactor,
    required this.gestureLeader,
    required this.canvasZoom,
  });

  final PromoBrandZoneConfig zone;
  final Map<String, Product> productsById;
  final Map<String, PromoItemOverride> itemOverrides;
  final Map<String, List<Product>> mergedByPrimary;
  final bool selected;
  final String? selectedProductId;
  final Set<String> selectedIds;
  final bool showSelection;
  final bool interactive;
  final bool swapMode;
  final PromoStudioStyleSettings style;
  final Color effectivePrimary;
  final Color effectiveAccent;
  final VoidCallback onZoneTap;
  final VoidCallback onZoneUpload;
  final VoidCallback onZoneClearBg;
  final VoidCallback onZoneAddProducts;
  final VoidCallback onZoneAddOverlay;
  final ValueChanged<Product> onProductTap;
  final void Function(String productId, double x, double y) onPlacementMoved;
  final void Function(String productId, double scale) onPlacementScaled;
  final void Function(String overlayId, double x, double y) onOverlayMoved;
  final ValueChanged<bool> onDragActiveChanged;
  final ValueNotifier<Offset> dragPixels;
  final ValueNotifier<double> resizeFactor;
  final ValueNotifier<String?> gestureLeader;
  final double canvasZoom;

  List<_ZoneProduct> get _items {
    final items = <_ZoneProduct>[];
    final cols = zone.columns.clamp(1, 5);
    final rows = (zone.productIds.length / cols).ceil().clamp(1, 99);
    for (var i = 0; i < zone.productIds.length; i++) {
      final id = zone.productIds[i];
      final product = productsById[id];
      if (product == null) continue;
      PromoZoneItemPlacement? placement;
      for (final candidate in zone.placements) {
        if (candidate.productId == id) {
          placement = candidate;
          break;
        }
      }
      items.add(_ZoneProduct(
        product: product,
        placement: placement ??
            PromoZoneItemPlacement(
              productId: id,
              x: ((i % cols) + 0.5) / cols,
              y: ((i ~/ cols) + 0.5) / rows,
              cutout: zone.productMode == PromoZoneProductMode.cutout,
            ),
        index: i,
      ));
    }
    return items;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final zoneW = constraints.maxWidth;
        final zoneH = constraints.maxHeight;
        final items = _items;
        final free = zone.placementMode == PromoZonePlacementMode.freeDrag;
        final brand = zone.brandName.trim();
        final emptyBg = zone.backgroundBytes == null;
        return Stack(
          clipBehavior: Clip.none,
          fit: StackFit.expand,
          children: [
              _background(zoneW, zoneH),
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: onZoneTap,
                  onDoubleTap: interactive ? onZoneUpload : null,
                  child: const SizedBox.expand(),
                ),
              ),
              if (free)
                Positioned.fill(
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      for (final item in items) _freeItem(item, zoneW, zoneH),
                    ],
                  ),
                )
              else
                Padding(
                  padding: EdgeInsets.fromLTRB(8, brand.isEmpty ? 8 : 30, 8, 8),
                  child: _autoGrid(items, zoneW),
                ),
              for (final overlay in zone.overlays)
                _overlay(overlay, zoneW, zoneH),
              if (brand.isNotEmpty)
                Positioned(
                  top: 6,
                  left: 8,
                  right: 8,
                  child: IgnorePointer(
                    child: Text(
                      brand,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w900,
                        fontSize: 16,
                        shadows: [
                          Shadow(color: Colors.black54, blurRadius: 6),
                        ],
                      ),
                    ),
                  ),
                ),
              if (showSelection && interactive && emptyBg)
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 260),
                    child: Material(
                      color: Colors.white.withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: onZoneUpload,
                        onDoubleTap: onZoneUpload,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.upload_file_rounded,
                                color: effectivePrimary,
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'انقر مرتين أو اضغط هنا لرفع تصميم الشركة',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: effectivePrimary,
                                  fontWeight: FontWeight.w800,
                                  fontSize: 12,
                                  height: 1.25,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                zone.zoneId.labelAr,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: effectivePrimary.withValues(
                                    alpha: 0.65,
                                  ),
                                  fontWeight: FontWeight.w700,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (selected && showSelection && interactive && !emptyBg)
                Positioned(
                  top: 8,
                  left: 8,
                  right: 8,
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    alignment: WrapAlignment.center,
                    children: [
                      _zoneQuickAction(
                        label: 'تغيير التصميم',
                        onTap: onZoneUpload,
                      ),
                      _zoneQuickAction(
                        label: 'إضافة أصناف للمنطقة',
                        onTap: onZoneAddProducts,
                      ),
                      _zoneQuickAction(
                        label: 'إضافة سعر حر',
                        onTap: onZoneAddOverlay,
                      ),
                      _zoneQuickAction(
                        label: 'حذف التصميم',
                        onTap: onZoneClearBg,
                      ),
                    ],
                  ),
                ),
              if (selected)
                Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border.all(color: effectiveAccent, width: 2),
                      ),
                    ),
                  ),
                ),
            ],
          );
      },
    );
  }

  Widget _zoneQuickAction({
    required String label,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.black.withValues(alpha: 0.72),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w800,
              fontSize: 11,
            ),
          ),
        ),
      ),
    );
  }

  Widget _background(double zoneW, double zoneH) {
    final bytes = zone.backgroundBytes;
    if (bytes == null || bytes.isEmpty) {
      return ColoredBox(
        color: showSelection
            ? effectivePrimary.withValues(alpha: 0.05)
            : Colors.white,
      );
    }
    final fit = switch (zone.bgFit) {
      PromoZoneBgFit.fill => BoxFit.fill,
      PromoZoneBgFit.cover => BoxFit.cover,
      PromoZoneBgFit.contain => BoxFit.contain,
    };
    return ColoredBox(
      color: Colors.white,
      child: ClipRect(
        child: Transform.translate(
          offset: Offset(zone.bgOffsetX * zoneW, zone.bgOffsetY * zoneH),
          child: Transform.scale(
            scale: zone.bgScale.clamp(0.8, 1.6),
            child: Image.memory(
              bytes,
              fit: fit,
              width: zoneW,
              height: zoneH,
              gaplessPlayback: true,
              filterQuality: FilterQuality.medium,
            ),
          ),
        ),
      ),
    );
  }

  Widget _autoGrid(List<_ZoneProduct> items, double zoneW) {
    if (items.isEmpty) return const SizedBox.shrink();
    final cols = zone.columns.clamp(1, 5);
    final gap = 6.0;
    final inner = (zoneW - 16).clamp(0.0, zoneW);
    final cellW = (inner - gap * (cols - 1)) / cols;
    final visual = zone.itemScale.clamp(0.5, 1.8);
    final cutout = zone.productMode == PromoZoneProductMode.cutout;
    final cellH = cellW * (cutout ? 1.32 : 1.5) * visual;
    return Wrap(
      spacing: gap,
      runSpacing: gap,
      children: [
        for (final item in items)
          SizedBox(
            key: ValueKey('grid-${zone.zoneId.name}-${item.product.id}'),
            width: cellW,
            height: cellH,
            child: _itemView(item, zoneW, cellH, free: false),
          ),
      ],
    );
  }

  Widget _freeItem(_ZoneProduct item, double zoneW, double zoneH) {
    final visual = (item.placement.scale * zone.itemScale).clamp(0.5, 1.8);
    final cols = zone.columns.clamp(1, 5);
    final base = zoneW / cols * visual;
    final cutout = zone.productMode == PromoZoneProductMode.cutout;
    final beside =
        cutout && item.placement.badgeSide != PromoFloatingBadgeSide.belowImage;
    final cardScale = (itemOverrides[item.product.id]?.cardScale ??
            style.cardScale)
        .clamp(0.65, 1.50);
    final rawWidth = beside ? base * 1.45 : base;
    final rawHeight = cutout
        ? (item.placement.badgeSide == PromoFloatingBadgeSide.belowImage
            ? base * 1.38
            : base * 1.08)
        : base * 1.5;
    final width = rawWidth * cardScale;
    final height = rawHeight * cardScale;
    final product = item.product;
    final placement = item.placement;
    final merged = mergedByPrimary[product.id] ?? const <Product>[];
    final selected = showSelection &&
        (selectedIds.contains(product.id) ||
            selectedProductId == product.id ||
            merged.any((entry) =>
                selectedIds.contains(entry.id) ||
                entry.id == selectedProductId));
    final boxed = zone.productMode == PromoZoneProductMode.boxedCard;
    final resizeHandle = interactive
        ? _CardCornerResizeHandle(
            productId: product.id,
            resizeFactor: resizeFactor,
            gestureLeader: gestureLeader,
            canvasZoom: canvasZoom,
            cardScale: cardScale,
            baseWidth: width,
            onDragActiveChanged: onDragActiveChanged,
            onCommit: (factor) => onPlacementScaled(product.id, factor),
          )
        : null;
    final child = boxed
        ? _FlyerProductCard(
            product: product,
            compact: zone.columns >= 3,
            imageScale: style.imageScale,
            nameFontSize: style.nameFontSize,
            priceBadgeScale: style.priceBadgeScale,
            priceBadgeStyle:
                itemOverrides[product.id]?.priceBadgeStyle ??
                    style.priceBadgeStyle,
            priceBadgePosition:
                itemOverrides[product.id]?.priceBadgePosition ??
                    style.priceBadgePosition,
            cardScale: cardScale,
            slotIsFrame: true,
            seasonalDecor: style.seasonalDecor,
            liveResize: resizeFactor,
            liveLeader: gestureLeader,
            resizeGroupIds: selectedIds,
            multiSelected: selectedIds.length > 1 && selected,
            selected: selected,
            swapMode: swapMode && selected,
            pillColor: effectivePrimary,
            ribbonColor: effectiveAccent,
            itemOverride: itemOverrides[product.id],
            mergedProducts: merged,
            variantOverrides: itemOverrides,
            onTap: interactive ? () => onProductTap(product) : null,
            onPanStart: interactive
                ? (_) {
                    gestureLeader.value = product.id;
                    dragPixels.value = Offset.zero;
                    resizeFactor.value = 1;
                    onDragActiveChanged(true);
                  }
                : null,
            onPanUpdate: interactive
                ? (details) {
                    final zoom = canvasZoom <= 0 ? 1.0 : canvasZoom;
                    dragPixels.value += details.delta / zoom;
                  }
                : null,
            onPanEnd: interactive
                ? (_) {
                    onDragActiveChanged(false);
                    final delta = dragPixels.value;
                    onPlacementMoved(
                      product.id,
                      delta.dx / zoneW,
                      delta.dy / zoneH,
                    );
                  }
                : null,
            onPanCancel: interactive
                ? () {
                    onDragActiveChanged(false);
                    final delta = dragPixels.value;
                    onPlacementMoved(
                      product.id,
                      delta.dx / zoneW,
                      delta.dy / zoneH,
                    );
                  }
                : null,
            resizeHandle: resizeHandle,
          )
        : _BrandCutoutBody(
            product: product,
            placement: placement,
            itemOverride: itemOverrides[product.id],
            merged: merged,
            onTap: null,
          );
    if (!interactive) {
      return Positioned(
        key: ValueKey('free-${zone.zoneId.name}-${product.id}'),
        left: placement.x * zoneW - width / 2,
        top: placement.y * zoneH - height / 2,
        width: width,
        height: height,
        child: child,
      );
    }
    return _FreeDragPlacement(
      key: ValueKey('free-${zone.zoneId.name}-${product.id}'),
      productId: product.id,
      zoneW: zoneW,
      zoneH: zoneH,
      width: width,
      height: height,
      x: placement.x,
      y: placement.y,
      selectedIds: selectedIds,
      dragPixels: dragPixels,
      resizeFactor: resizeFactor,
      gestureLeader: gestureLeader,
      canvasZoom: canvasZoom,
      scaleHandle: boxed ? null : resizeHandle,
      passive: boxed,
      onTap: () => onProductTap(product),
      onDragActiveChanged: onDragActiveChanged,
      onCommit: (dx, dy) => onPlacementMoved(product.id, dx, dy),
      child: child,
    );
  }

  Widget _itemView(
    _ZoneProduct item,
    double zoneW,
    double zoneH, {
    required bool free,
  }) {
    final product = item.product;
    final placement = item.placement;
    final merged = mergedByPrimary[product.id] ?? const <Product>[];
    final selected = showSelection &&
        (selectedIds.contains(product.id) ||
            selectedProductId == product.id ||
            merged.any((entry) =>
                selectedIds.contains(entry.id) ||
                entry.id == selectedProductId));
    return zone.productMode == PromoZoneProductMode.boxedCard
        ? _FlyerProductCard(
            product: product,
            compact: zone.columns >= 3,
            imageScale: style.imageScale,
            nameFontSize: style.nameFontSize,
            priceBadgeScale: style.priceBadgeScale,
            priceBadgeStyle: itemOverrides[product.id]?.priceBadgeStyle ??
                style.priceBadgeStyle,
            priceBadgePosition:
                itemOverrides[product.id]?.priceBadgePosition ??
                    style.priceBadgePosition,
            cardScale: (itemOverrides[product.id]?.cardScale ?? style.cardScale)
                .clamp(0.65, 1.50),
            seasonalDecor: style.seasonalDecor,
            multiSelected: selectedIds.length > 1 && selected,
            selected: selected,
            swapMode: swapMode && selected,
            pillColor: effectivePrimary,
            ribbonColor: effectiveAccent,
            itemOverride: itemOverrides[product.id],
            mergedProducts: merged,
            variantOverrides: itemOverrides,
            onTap: () => onProductTap(product),
          )
        : _BrandCutoutBody(
            product: product,
            placement: placement,
            itemOverride: itemOverrides[product.id],
            merged: merged,
            onTap: () => onProductTap(product),
          );
  }

  Widget _overlay(PromoFloatingOverlay overlay, double zoneW, double zoneH) {
    final chip = _BrandOverlayChip(
      overlay: overlay,
      showPlaceholder: showSelection,
    );
    if (!interactive) {
      return Positioned(
        key: ValueKey('overlay-${zone.zoneId.name}-${overlay.id}'),
        left: overlay.x * zoneW,
        top: overlay.y * zoneH,
        child: FractionalTranslation(
          translation: const Offset(-0.5, -0.5),
          child: Transform.scale(
            scale: overlay.scale.clamp(0.5, 1.8),
            child: chip,
          ),
        ),
      );
    }
    return _FreeDragOverlay(
      key: ValueKey('overlay-${zone.zoneId.name}-${overlay.id}'),
      zoneW: zoneW,
      zoneH: zoneH,
      x: overlay.x,
      y: overlay.y,
      scale: overlay.scale,
      onDragActiveChanged: onDragActiveChanged,
      onCommit: (nx, ny) => onOverlayMoved(overlay.id, nx, ny),
      child: chip,
    );
  }
}

/// Free-drag shell. Pointer frames only update shared notifiers; the model
/// and undo stack are written once in [onCommit].
class _FreeDragPlacement extends StatefulWidget {
  const _FreeDragPlacement({
    super.key,
    required this.productId,
    required this.zoneW,
    required this.zoneH,
    required this.width,
    required this.height,
    required this.x,
    required this.y,
    required this.selectedIds,
    required this.dragPixels,
    required this.resizeFactor,
    required this.gestureLeader,
    required this.canvasZoom,
    required this.child,
    required this.onTap,
    required this.onCommit,
    required this.onDragActiveChanged,
    this.scaleHandle,
    this.passive = false,
  });

  final String productId;
  final double zoneW;
  final double zoneH;
  final double width;
  final double height;
  final double x;
  final double y;
  final Set<String> selectedIds;
  final ValueNotifier<Offset> dragPixels;
  final ValueNotifier<double> resizeFactor;
  final ValueNotifier<String?> gestureLeader;
  final double canvasZoom;
  final Widget child;
  final Widget? scaleHandle;
  final bool passive;
  final VoidCallback onTap;
  final void Function(double dx, double dy) onCommit;
  final ValueChanged<bool> onDragActiveChanged;

  @override
  State<_FreeDragPlacement> createState() => _FreeDragPlacementState();
}

class _FreeDragPlacementState extends State<_FreeDragPlacement> {
  late final ValueNotifier<Offset> _pos;
  var _dragging = false;

  @override
  void initState() {
    super.initState();
    _pos = ValueNotifier(Offset(widget.x, widget.y));
  }

  @override
  void didUpdateWidget(covariant _FreeDragPlacement oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging && (oldWidget.x != widget.x || oldWidget.y != widget.y)) {
      _pos.value = Offset(widget.x, widget.y);
    }
  }

  @override
  void dispose() {
    _pos.dispose();
    super.dispose();
  }

  bool _follows(String? leader) {
    if (leader == null) return false;
    if (leader == widget.productId) return true;
    return widget.selectedIds.contains(leader) &&
        widget.selectedIds.contains(widget.productId);
  }

  void _endDrag() {
    _dragging = false;
    widget.onDragActiveChanged(false);
    final delta = widget.dragPixels.value;
    widget.onCommit(delta.dx / widget.zoneW, delta.dy / widget.zoneH);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        _pos,
        widget.dragPixels,
        widget.resizeFactor,
        widget.gestureLeader,
      ]),
      builder: (context, child) {
        final follow = _follows(widget.gestureLeader.value);
        final factor = follow ? widget.resizeFactor.value : 1.0;
        final delta = follow ? widget.dragPixels.value : Offset.zero;
        final pos = _pos.value;
        final w = widget.width * factor;
        final h = widget.height * factor;
        return Positioned(
          left: pos.dx * widget.zoneW - w / 2,
          top: pos.dy * widget.zoneH - h / 2,
          width: w,
          height: h,
          child: Transform.translate(offset: delta, child: child),
        );
      },
      child: widget.passive
          ? widget.child
          : Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.none,
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onTap,
                  onPanStart: (_) {
                    _dragging = true;
                    widget.gestureLeader.value = widget.productId;
                    widget.dragPixels.value = Offset.zero;
                    widget.resizeFactor.value = 1;
                    widget.onDragActiveChanged(true);
                  },
                  onPanUpdate: (details) {
                    final zoom =
                        widget.canvasZoom <= 0 ? 1.0 : widget.canvasZoom;
                    widget.dragPixels.value += details.delta / zoom;
                  },
                  onPanEnd: (_) => _endDrag(),
                  onPanCancel: _endDrag,
                  child: widget.child,
                ),
                if (widget.scaleHandle != null)
                  Positioned(left: 2, bottom: 2, child: widget.scaleHandle!),
              ],
            ),
    );
  }
}

class _CardCornerResizeHandle extends StatelessWidget {
  const _CardCornerResizeHandle({
    required this.productId,
    required this.resizeFactor,
    required this.gestureLeader,
    required this.canvasZoom,
    required this.cardScale,
    required this.baseWidth,
    required this.onDragActiveChanged,
    required this.onCommit,
  });

  final String productId;
  final ValueNotifier<double> resizeFactor;
  final ValueNotifier<String?> gestureLeader;
  final double canvasZoom;
  final double cardScale;
  final double baseWidth;
  final ValueChanged<bool> onDragActiveChanged;
  final ValueChanged<double> onCommit;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanStart: (_) {
        gestureLeader.value = productId;
        resizeFactor.value = 1;
        onDragActiveChanged(true);
      },
      onPanUpdate: (details) {
        final zoom = canvasZoom <= 0 ? 1.0 : canvasZoom;
        final outward = (-details.delta.dx + details.delta.dy) / zoom;
        final base = baseWidth < 48 ? 48.0 : baseWidth;
        final current = cardScale.clamp(0.65, 1.50);
        final minFactor = 0.65 / current;
        final maxFactor = 1.50 / current;
        final next =
            (resizeFactor.value + outward / base).clamp(minFactor, maxFactor);
        if (next != resizeFactor.value) resizeFactor.value = next;
      },
      onPanEnd: (_) {
        onDragActiveChanged(false);
        onCommit(resizeFactor.value);
      },
      onPanCancel: () {
        onDragActiveChanged(false);
        onCommit(resizeFactor.value);
      },
      child: const _BrandScaleHandle(),
    );
  }
}

class _FreeDragOverlay extends StatefulWidget {
  const _FreeDragOverlay({
    super.key,
    required this.zoneW,
    required this.zoneH,
    required this.x,
    required this.y,
    required this.scale,
    required this.child,
    required this.onCommit,
    required this.onDragActiveChanged,
  });

  final double zoneW;
  final double zoneH;
  final double x;
  final double y;
  final double scale;
  final Widget child;
  final void Function(double x, double y) onCommit;
  final ValueChanged<bool> onDragActiveChanged;

  @override
  State<_FreeDragOverlay> createState() => _FreeDragOverlayState();
}

class _FreeDragOverlayState extends State<_FreeDragOverlay> {
  late final ValueNotifier<Offset> _pos;
  var _dragging = false;

  @override
  void initState() {
    super.initState();
    _pos = ValueNotifier(Offset(widget.x, widget.y));
  }

  @override
  void didUpdateWidget(covariant _FreeDragOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging && (oldWidget.x != widget.x || oldWidget.y != widget.y)) {
      _pos.value = Offset(widget.x, widget.y);
    }
  }

  @override
  void dispose() {
    _pos.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Offset>(
      valueListenable: _pos,
      builder: (context, pos, _) {
        return Positioned(
          left: pos.dx * widget.zoneW,
          top: pos.dy * widget.zoneH,
          child: FractionalTranslation(
            translation: const Offset(-0.5, -0.5),
            child: Transform.scale(
              scale: widget.scale.clamp(0.5, 1.8),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) {
                  _dragging = true;
                  widget.onDragActiveChanged(true);
                },
                onPanUpdate: (details) {
                  final nx = (pos.dx + details.delta.dx / widget.zoneW)
                      .clamp(0.0, 1.0);
                  final ny = (pos.dy + details.delta.dy / widget.zoneH)
                      .clamp(0.0, 1.0);
                  _pos.value = Offset(nx, ny);
                },
                onPanEnd: (_) {
                  _dragging = false;
                  widget.onDragActiveChanged(false);
                  widget.onCommit(_pos.value.dx, _pos.value.dy);
                },
                onPanCancel: () {
                  _dragging = false;
                  widget.onDragActiveChanged(false);
                  widget.onCommit(_pos.value.dx, _pos.value.dy);
                },
                child: widget.child,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ZoneProduct {
  const _ZoneProduct({
    required this.product,
    required this.placement,
    required this.index,
  });

  final Product product;
  final PromoZoneItemPlacement placement;
  final int index;
}

class _BrandCutoutBody extends StatelessWidget {
  const _BrandCutoutBody({
    required this.product,
    required this.placement,
    required this.itemOverride,
    required this.merged,
    this.onTap,
  });

  final Product product;
  final PromoZoneItemPlacement placement;
  final PromoItemOverride? itemOverride;
  final List<Product> merged;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final image = DecoratedBox(
      decoration: BoxDecoration(
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            blurRadius: 12,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: _brandProductArt(
        product: product,
        placement: placement,
        itemOverride: itemOverride,
      ),
    );
    final badge = Directionality(
      textDirection: TextDirection.rtl,
      child: _BrandFloatBadge(
        product: product,
        placement: placement,
        itemOverride: itemOverride,
        merged: merged,
      ),
    );
    final Widget laidOut = switch (placement.badgeSide) {
      PromoFloatingBadgeSide.belowImage => Column(
          children: [
            Expanded(child: image),
            const SizedBox(height: 4),
            badge,
          ],
        ),
      PromoFloatingBadgeSide.endOfImage => Row(
          textDirection: TextDirection.ltr,
          children: [
            Expanded(child: image),
            const SizedBox(width: 4),
            Flexible(child: badge),
          ],
        ),
      PromoFloatingBadgeSide.startOfImage => Row(
          textDirection: TextDirection.ltr,
          children: [
            Flexible(child: badge),
            const SizedBox(width: 4),
            Expanded(child: image),
          ],
        ),
    };
    if (onTap == null) return laidOut;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: laidOut,
    );
  }
}

Widget _brandProductArt({
  required Product product,
  required PromoZoneItemPlacement placement,
  required PromoItemOverride? itemOverride,
}) {
  final cutout = placement.cutoutBytes;
  if (cutout != null && cutout.isNotEmpty) {
    return Image.memory(
      cutout,
      fit: BoxFit.contain,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
    );
  }
  final custom = itemOverride?.customImageBytes;
  if (custom != null && custom.isNotEmpty) {
    return Image.memory(
      custom,
      fit: BoxFit.contain,
      gaplessPlayback: true,
      filterQuality: FilterQuality.medium,
    );
  }
  return ProductImage(
    imageUrl: product.hasValidImageUrl ? product.imageUrl : null,
    fit: BoxFit.contain,
    placeholderBackground: false,
  );
}

class _BrandFloatBadge extends StatelessWidget {
  const _BrandFloatBadge({
    required this.product,
    required this.placement,
    required this.itemOverride,
    required this.merged,
  });

  final Product product;
  final PromoZoneItemPlacement placement;
  final PromoItemOverride? itemOverride;
  final List<Product> merged;

  @override
  Widget build(BuildContext context) {
    final customName = itemOverride?.displayName?.trim();
    final title = (customName != null && customName.isNotEmpty)
        ? customName
        : merged.length > 1
            ? mergedMagazineTitle([for (final item in merged) item.name])
            : product.name;
    final offer = _magazineOfferPrice(product);
    final listPrice = itemOverride?.hideOldPrice == true
        ? null
        : (product.discountPrice != null &&
                product.discountPrice! > 0 &&
                product.discountPrice! < product.price
            ? product.price
            : product.oldPrice);
    final weight = itemOverride?.hideWeightPill == true
        ? null
        : _brandWeightLabel(product);
    final bg = placement.badgeColor ?? _offerPriceRed;
    final fg = placement.textColor ?? Colors.white;
    final shape = switch (placement.badgeShape) {
      PromoFloatingBadgeShape.pill => BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(999),
          boxShadow: _badgeShadow,
        ),
      PromoFloatingBadgeShape.sharpRect => BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.zero,
          boxShadow: _badgeShadow,
        ),
      PromoFloatingBadgeShape.stamp => BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: Colors.white, width: 2),
          boxShadow: _badgeShadow,
        ),
    };
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: shape,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: fg,
              fontWeight: FontWeight.w800,
              fontSize: 11,
              height: 1.15,
            ),
          ),
          Text(
            '${offer.toStringAsFixed(2)} ج.م',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: fg,
              fontWeight: FontWeight.w900,
              fontSize: 14,
              height: 1.1,
            ),
          ),
          if (listPrice != null)
            Text(
              listPrice.toStringAsFixed(2),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: fg.withValues(alpha: 0.8),
                fontSize: 10,
                decoration: TextDecoration.lineThrough,
                decorationColor: fg.withValues(alpha: 0.8),
                fontWeight: FontWeight.w700,
              ),
            ),
          if (weight != null)
            Text(
              weight,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: fg.withValues(alpha: 0.9),
                fontSize: 9,
                fontWeight: FontWeight.w800,
              ),
            ),
        ],
      ),
    );
    if (placement.badgeShape == PromoFloatingBadgeShape.stamp) {
      return Transform.rotate(angle: -0.06, child: chip);
    }
    return chip;
  }
}

const _badgeShadow = [
  BoxShadow(
    color: Color(0x33000000),
    blurRadius: 8,
    offset: Offset(0, 3),
  ),
];

String? _brandWeightLabel(Product product) {
  if (product.isWeightBased) return '1 KG';
  if (product.effectivePieces > 1) return '${product.effectivePieces} قطعة';
  final unit = product.unit.trim();
  final grams = RegExp(r'(\d+)\s*(g|gm|جم|جرام)', caseSensitive: false)
      .firstMatch(product.name);
  if (grams != null) return '${grams.group(1)} جم';
  final kilos =
      RegExp(r'(\d+(?:[.,]\d+)?)\s*(kg|كجم|كيلو)', caseSensitive: false)
          .firstMatch(product.name);
  if (kilos != null) return '${kilos.group(1)} كجم';
  if (unit.isNotEmpty && unit != Product.defaultUnit) return unit;
  return null;
}

class _BrandOverlayChip extends StatelessWidget {
  const _BrandOverlayChip({
    required this.overlay,
    required this.showPlaceholder,
  });

  final PromoFloatingOverlay overlay;
  final bool showPlaceholder;

  @override
  Widget build(BuildContext context) {
    final title = overlay.title.trim();
    final price = overlay.priceText.trim();
    final old = overlay.oldPriceText.trim();
    if (title.isEmpty && price.isEmpty && old.isEmpty) {
      if (!showPlaceholder) return const SizedBox.shrink();
      return const Text(
        'نص حر',
        style: TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF64748B)),
      );
    }
    final bg = overlay.badgeColor ?? _offerPriceRed;
    final fg = overlay.textColor ?? Colors.white;
    return Container(
      constraints: const BoxConstraints(maxWidth: 220),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        boxShadow: _badgeShadow,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (title.isNotEmpty)
            Text(
              title,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: fg,
                fontWeight: FontWeight.w800,
                fontSize: 12,
              ),
            ),
          if (price.isNotEmpty)
            Text(
              price,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: fg,
                fontWeight: FontWeight.w900,
                fontSize: 16,
              ),
            ),
          if (old.isNotEmpty)
            Text(
              old,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: fg.withValues(alpha: 0.78),
                fontSize: 11,
                decoration: TextDecoration.lineThrough,
                decorationColor: fg.withValues(alpha: 0.78),
              ),
            ),
        ],
      ),
    );
  }
}

class _BrandScaleHandle extends StatelessWidget {
  const _BrandScaleHandle();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 22,
      height: 22,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Colors.white,
        shape: BoxShape.circle,
        border: Border.all(color: const Color(0xFF2563EB), width: 1.4),
        boxShadow: const [
          BoxShadow(color: Color(0x33000000), blurRadius: 4),
        ],
      ),
      child: const Icon(Icons.open_in_full, size: 12, color: Color(0xFF2563EB)),
    );
  }
}

class _BrandLayoutThumb extends StatelessWidget {
  const _BrandLayoutThumb({required this.layout, required this.selected});

  final PromoBrandPageLayout layout;
  final bool selected;

  static const _a = Color(0xFF0B3D6E);
  static const _b = Color(0xFFD32F2F);
  static const _c = Color(0xFF0F766E);
  static const _d = Color(0xFFD4A017);
  static const _g = Color(0xFFE2E8F0);

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 36,
      height: 52,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: selected ? AppColors.primary : const Color(0xFFCBD5E1),
          width: selected ? 2 : 1,
        ),
      ),
      child: switch (layout) {
        PromoBrandPageLayout.standardSafeer => Column(
            children: [
              Container(
                height: 8,
                decoration: BoxDecoration(
                  color: AppColors.primary,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 2),
              const Expanded(
                  child: _BrandThumbBlocks(rows: [
                [_g, _g],
                [_g, _g],
              ])),
            ],
          ),
        PromoBrandPageLayout.fullBrand => const _BrandThumbBlocks(rows: [
            [_a],
          ]),
        PromoBrandPageLayout.halfHalf => const _BrandThumbBlocks(rows: [
            [_a],
            [_b],
          ]),
        PromoBrandPageLayout.quad2x2 => const _BrandThumbBlocks(rows: [
            [_b, _a],
            [_d, _c],
          ]),
        PromoBrandPageLayout.hybridHalfQuarters => const _BrandThumbBlocks(
            rows: [
              [_a],
              [_b, _c],
            ],
          ),
      },
    );
  }
}

class _BrandThumbBlocks extends StatelessWidget {
  const _BrandThumbBlocks({required this.rows});

  final List<List<Color>> rows;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (var r = 0; r < rows.length; r++) ...[
          if (r > 0) const SizedBox(height: 2),
          Expanded(
            child: Row(
              children: [
                for (var c = 0; c < rows[r].length; c++) ...[
                  if (c > 0) const SizedBox(width: 2),
                  Expanded(child: ColoredBox(color: rows[r][c])),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _ZoneTextField extends StatefulWidget {
  const _ZoneTextField({
    super.key,
    required this.value,
    required this.label,
    required this.onChanged,
  });

  final String value;
  final String label;
  final ValueChanged<String> onChanged;

  @override
  State<_ZoneTextField> createState() => _ZoneTextFieldState();
}

class _ZoneTextFieldState extends State<_ZoneTextField> {
  late final TextEditingController _controller;
  late final FocusNode _focus;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.value);
    _focus = FocusNode();
  }

  @override
  void didUpdateWidget(covariant _ZoneTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_focus.hasFocus && widget.value != _controller.text) {
      _controller.text = widget.value;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: _controller,
      focusNode: _focus,
      decoration: InputDecoration(
        labelText: widget.label,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      onChanged: widget.onChanged,
    );
  }
}
