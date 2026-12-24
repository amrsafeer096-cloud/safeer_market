part of 'promotional_magazine_generator.dart';

/// Drag payload prefix for a price stamp dragged from «سحب الأسعار».
const _stampDragPrefix = 'stamp:';

/// Drag payload prefix for a bento card dragged onto another card.
const _cardDragPrefix = 'card:';

/// Layers being dragged together and the uncommitted page-fraction delta.
typedef PromoLayerDrag = ({Set<String> ids, Offset delta});

/// Free layers drawn over a magazine page, inside its export boundary.
/// Selection frames and handles only paint when [interactive].
class _FreeLayersOverlay extends StatelessWidget {
  const _FreeLayersOverlay({
    required this.layers,
    required this.selectedId,
    required this.interactive,
    required this.stampArmed,
    required this.onSelect,
    required this.onMoveCommit,
    required this.onGestureEnd,
    required this.onResize,
    required this.onStampAt,
    required this.onDropProduct,
    required this.drag,
    this.selectedIds = const {},
  });

  final List<PromoFreeLayer> layers;
  final String? selectedId;

  /// Multi-selected price stamps (Ctrl / Shift + click); dashed frames.
  final Set<String> selectedIds;
  final bool interactive;
  final bool stampArmed;

  /// [additive]: Ctrl / Shift / ⌘ held — toggle in the multi-selection.
  final void Function(String id, {bool additive}) onSelect;

  /// One commit (one undo step) when a (multi-)drag ends.
  final void Function(Set<String> ids, Offset fractionDelta) onMoveCommit;
  final VoidCallback onGestureEnd;
  final void Function(String id, double factor) onResize;
  final ValueChanged<Offset> onStampAt;
  final void Function(String productId, Offset fraction) onDropProduct;
  final ValueNotifier<PromoLayerDrag?> drag;

  static bool get _additive {
    final k = HardwareKeyboard.instance;
    return k.isControlPressed || k.isShiftPressed || k.isMetaPressed;
  }

  @override
  Widget build(BuildContext context) {
    const w = _PromoMagazineDialogState._pageW;
    const h = _PromoMagazineDialogState._pageH;
    return SizedBox(
      width: w,
      height: h,
      child: Stack(
        clipBehavior: Clip.hardEdge,
        children: [
          if (interactive)
            Positioned.fill(
              child: Builder(
                builder: (targetContext) => DragTarget<String>(
                  onWillAcceptWithDetails: (details) =>
                      details.data.startsWith(_stampDragPrefix),
                  onAcceptWithDetails: (details) {
                    final box = targetContext.findRenderObject() as RenderBox?;
                    if (box == null) return;
                    final local = box.globalToLocal(details.offset);
                    onDropProduct(
                      details.data.substring(_stampDragPrefix.length),
                      Offset(
                        (local.dx / w).clamp(0.02, 0.98),
                        (local.dy / h).clamp(0.02, 0.98),
                      ),
                    );
                  },
                  builder: (context, candidates, _) => candidates.isEmpty
                      ? const SizedBox.expand()
                      : const ColoredBox(
                          color: Color(0x142563EB),
                          child: SizedBox.expand(),
                        ),
                ),
              ),
            ),
          if (interactive && stampArmed)
            Positioned.fill(
              child: MouseRegion(
                cursor: SystemMouseCursors.precise,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (details) => onStampAt(Offset(
                    details.localPosition.dx / w,
                    details.localPosition.dy / h,
                  )),
                  child: const ColoredBox(color: Color(0x0D2563EB)),
                ),
              ),
            ),
          for (final layer in layers) _layer(layer, w, h),
        ],
      ),
    );
  }

  Widget _layer(PromoFreeLayer layer, double w, double h) {
    final selected = interactive && layer.id == selectedId;
    final grouped =
        interactive && !selected && selectedIds.contains(layer.id);
    Widget content = layer.kind == PromoLayerKind.price
        ? _tagPreview(layer.id, (edit) {
            final next = edit == null
                ? layer
                : layer.copyWith(
                    tagStyle: edit.tag?.call(layer.tagStyle),
                    scale: edit.scale,
                    rotation: edit.rotation,
                  );
            return _rotated(
              next,
              _FreeLayerContent(layer: next, pageWidth: w),
            );
          })
        : _rotated(
            layer,
            _FreeLayerContent(
              layer: layer,
              pageWidth: w,
              showPlaceholder: interactive,
            ),
          );
    if (grouped) {
      content = CustomPaint(
        key: ValueKey('layer-multi-${layer.id}'),
        foregroundPainter: _DashedRectPainter(
          color: const Color(0xFF2563EB),
          radius: 4,
        ),
        child: content,
      );
    }
    if (selected) {
      content = Stack(
        clipBehavior: Clip.none,
        children: [
          DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: Border.all(color: const Color(0xFF2563EB), width: 1.5),
            ),
            child: content,
          ),
          Positioned(
            left: -8,
            bottom: -8,
            child: MouseRegion(
              cursor: SystemMouseCursors.resizeUpRightDownLeft,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanUpdate: (d) =>
                    onResize(layer.id, 1 + (d.delta.dy - d.delta.dx) / 220),
                onPanEnd: (_) => onGestureEnd(),
                child: Container(
                  width: 16,
                  height: 16,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    border: Border.all(
                        color: const Color(0xFF2563EB), width: 2),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }
    if (interactive && !stampArmed) {
      content = MouseRegion(
        cursor: SystemMouseCursors.move,
        child: GestureDetector(
          key: ValueKey('free-layer-${layer.id}'),
          behavior: HitTestBehavior.opaque,
          onTap: () => onSelect(layer.id, additive: _additive),
          onPanStart: (_) {
            final together = selectedIds.contains(layer.id) ||
                layer.id == selectedId;
            if (!together) onSelect(layer.id);
            drag.value = (
              ids: together && selectedIds.isNotEmpty
                  ? {...selectedIds, if (selectedId != null) selectedId!}
                  : {layer.id},
              delta: Offset.zero,
            );
          },
          onPanUpdate: (d) {
            final v = drag.value;
            if (v == null) return;
            drag.value = (
              ids: v.ids,
              delta: v.delta + Offset(d.delta.dx / w, d.delta.dy / h),
            );
          },
          onPanEnd: (_) => _endDrag(),
          onPanCancel: _endDrag,
          child: content,
        ),
      );
    } else {
      content = IgnorePointer(child: content);
    }
    final child = FractionalTranslation(
      translation: const Offset(-0.5, -0.5),
      child: content,
    );
    return ValueListenableBuilder<PromoLayerDrag?>(
      valueListenable: drag,
      child: child,
      builder: (_, v, child) {
        final d = v != null && v.ids.contains(layer.id)
            ? v.delta
            : Offset.zero;
        return Positioned(
          left: (layer.x + d.dx).clamp(0.0, 1.0) * w,
          top: (layer.y + d.dy).clamp(0.0, 1.0) * h,
          child: child!,
        );
      },
    );
  }

  void _endDrag() {
    final v = drag.value;
    if (v == null) return;
    drag.value = null;
    if (v.delta != Offset.zero) onMoveCommit(v.ids, v.delta);
  }

  static Widget _rotated(PromoFreeLayer layer, Widget child) =>
      layer.rotation == 0
          ? child
          : Transform.rotate(angle: layer.rotation * math.pi / 180, child: child);
}

class _FreeLayerContent extends StatelessWidget {
  const _FreeLayerContent({
    required this.layer,
    required this.pageWidth,
    this.showPlaceholder = false,
  });

  final PromoFreeLayer layer;
  final double pageWidth;

  /// Empty text layers show a faint hint while editing; exports print
  /// nothing.
  final bool showPlaceholder;

  @override
  Widget build(BuildContext context) {
    switch (layer.kind) {
      case PromoLayerKind.text:
        return Container(
          width: layer.width * pageWidth,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: layer.bgColor == null
              ? null
              : BoxDecoration(
                  color: layer.bgColor,
                  borderRadius: BorderRadius.circular(8),
                ),
          child: Text(
            layer.text.isEmpty
                ? (showPlaceholder ? 'اكتب النص هنا' : '')
                : layer.text,
            textAlign: TextAlign.center,
            textDirection: TextDirection.rtl,
            style: TextStyle(
              color: layer.text.isEmpty
                  ? layer.color.withValues(alpha: 0.35)
                  : layer.color,
              fontSize: layer.fontSize,
              fontWeight: layer.bold ? FontWeight.w900 : FontWeight.w500,
              height: 1.2,
            ),
          ),
        );
      case PromoLayerKind.image:
        final bytes = layer.imageBytes;
        return SizedBox(
          width: layer.width * pageWidth,
          child: bytes == null
              ? const SizedBox(height: 40)
              : Image.memory(bytes, fit: BoxFit.contain, gaplessPlayback: true),
        );
      case PromoLayerKind.price:
        final price = layer.price ?? 0;
        final pounds = price.floor();
        final piasters =
            ((price - pounds) * 100).round().toString().padLeft(2, '0');
        return Transform.scale(
          scale: layer.scale,
          child: _OfferPriceBadge(
            pounds: pounds,
            piasters: piasters,
            oldPrice: layer.oldPrice,
            offerPrice: price,
            compact: false,
            scale: 1,
            style: layer.badgeStyle,
            position: PromoPriceBadgePosition.topLeft,
            decor: PromoSeasonalBadgeDecor.none,
            currency: layer.currency,
            tag: layer.tagStyle,
          ),
        );
    }
  }
}
