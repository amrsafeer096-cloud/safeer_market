part of 'promotional_magazine_generator.dart';

/// Live box of the card being moved / resized, in page pixels.
/// [ref] is set only while a side handle reflows the card; move and corner
/// resize leave it null so the existing scaled layout stays untouched.
typedef PromoCardRectDrag = ({String id, Rect rect, Size? ref});

const _promoPageW = _PromoMagazineDialogState._pageW;
const _promoPageH = _PromoMagazineDialogState._pageH;

/// Page-pixel rectangle of a stored card box.
Rect promoCardRectPx(PromoItemOverride o) => Rect.fromLTWH(
      o.rectX! * _promoPageW,
      o.rectY! * _promoPageH,
      o.rectW! * _promoPageW,
      o.rectH! * _promoPageH,
    );

/// Writes [rect] (page pixels) onto the card, keeping its reference box.
PromoItemOverride promoWithRect(PromoItemOverride o, Rect rect) => o.copyWith(
      rectX: rect.left / _promoPageW,
      rectY: rect.top / _promoPageH,
      rectW: rect.width / _promoPageW,
      rectH: rect.height / _promoPageH,
      cardOffsetX: 0,
      cardOffsetY: 0,
    );

/// The reference box the card content is laid out in (page pixels).
Size promoCardRefPx(PromoItemOverride o, Rect rect) {
  final w = o.baseRefW;
  final h = o.baseRefH;
  if (w == null || h == null || w <= 0 || h <= 0) return rect.size;
  return Size(w * _promoPageW, h * _promoPageH);
}

/// One grid row of cells (RTL: first cell on the right).
List<Rect> _promoRowRects(
  Rect area,
  List<int> spans,
  int cols,
  double gap,
  double top,
  double height,
  PromoRowAlign align,
) {
  final cellW = math.max(0.0, (area.width - (cols - 1) * gap) / cols - 0.01);
  final widths = [for (final s in spans) s * cellW + (s - 1) * gap];
  final used = widths.fold(0.0, (a, b) => a + b) + gap * (spans.length - 1);
  final free = math.max(0.0, area.width - used);
  // RTL: start is the right edge.
  var right = area.right -
      switch (align) {
        PromoRowAlign.start => 0.0,
        PromoRowAlign.center => free / 2,
        PromoRowAlign.end => free,
      };
  final out = <Rect>[];
  for (final w in widths) {
    out.add(Rect.fromLTWH(right - w, top, w, height));
    right -= w + gap;
  }
  return out;
}

/// Product area of a page in page pixels: under the header and section pill,
/// above the footer, inside the frame's safe area and the grid padding.
Rect promoProductArea({
  required bool chrome,
  required bool halfHero,
  required bool customHeader,
  required double? headerAspect,
  required bool customFooter,
  required double? footerAspect,
  required bool sectionPill,
  required bool pageLabel,
  required PromoPageFrame? frame,
}) {
  const pageW = _promoPageW;
  const pageH = _promoPageH;
  var top = 0.0;
  var bottom = pageH;
  if (chrome) {
    top = halfHero
        ? _FlyerPage._halfHeroH
        : customHeader
            ? (pageW / (headerAspect ?? 3.2)).clamp(
                _FlyerPage._defaultHeaderH * 0.7,
                _FlyerPage._defaultHeaderH * 1.35)
            : _FlyerPage._defaultHeaderH;
    bottom -= customFooter
        ? (pageW / (footerAspect ?? 4.5)).clamp(
            _FlyerPage._defaultFooterH * 0.8, _FlyerPage._defaultFooterH * 1.6)
        : _FlyerPage._defaultFooterH;
    if (sectionPill) top += 8 + 7 + 15 * 1.2 + 7;
    if (customFooter && pageLabel) bottom -= 4 + 10 * 1.2;
  }
  var area = Rect.fromLTRB(0, top, pageW, bottom);
  if (frame != null) {
    final h = area.height;
    area = Rect.fromLTRB(
      area.width * frame.safeLeft,
      area.top + h * frame.safeTop,
      area.width * (1 - frame.safeRight),
      area.top + h * (1 - frame.safeBottom),
    );
  }
  return Rect.fromLTRB(
    area.left + 16,
    area.top + 12,
    area.right - 16,
    area.bottom - 14,
  );
}

/// Card boxes (page pixels) exactly as the grid / bento / hero layouts draw
/// them, for a page whose product area is [area]. Used once per card.
Map<String, Rect> promoLayoutCardRects({
  required List<Product> products,
  required Map<String, PromoItemOverride> overrides,
  required PromoFlyerLayout layout,
  required bool halfHero,
  required bool freeform,
  required int bentoCols,
  required bool centerHero,
  required double gap,
  required Rect area,
  required PromoRowAlign align,
}) {
  final out = <String, Rect>{};
  if (products.isEmpty || area.width <= 0 || area.height <= 0) return out;
  final w = area.width;
  final h = area.height;

  void uniform(List<Product> items, int cols, int rowsHint, bool heroes) {
    final rows = <List<({Product product, int span})>>[];
    var row = <({Product product, int span})>[];
    var used = 0;
    for (final p in items) {
      var span = heroes && (overrides[p.id]?.hero ?? false) ? 2 : 1;
      if (span > cols) span = cols;
      if (used > 0 && used + span > cols) {
        rows.add(row);
        row = [];
        used = 0;
      }
      row.add((product: p, span: span));
      used += span;
      if (used >= cols) {
        rows.add(row);
        row = [];
        used = 0;
      }
    }
    if (row.isNotEmpty) rows.add(row);
    final count = math.max(rows.length, rowsHint);
    final rowH = (h - gap * (count - 1)) / count;
    for (var r = 0; r < rows.length; r++) {
      final rects = _promoRowRects(
        area,
        [for (final c in rows[r]) c.span],
        cols,
        gap,
        area.top + r * (rowH + gap),
        rowH,
        align,
      );
      for (var c = 0; c < rects.length; c++) {
        out[rows[r][c].product.id] = rects[c];
      }
    }
  }

  if (halfHero) {
    uniform(products, 3, 2, false);
  } else if (layout.isBento || freeform) {
    final cols = bentoCols.clamp(1, 6);
    final packed = packBentoGrid(
      [
        for (final p in products)
          (
            id: p.id,
            w: overrides[p.id]?.colSpan ??
                (overrides[p.id]?.hero == true ? 2 : 1),
            h: overrides[p.id]?.rowSpan ??
                (overrides[p.id]?.hero == true ? 2 : 1),
          ),
      ],
      cols,
      centerHero: centerHero,
    );
    final rows = math.max(packed.rows, cols <= 2 ? 3 : cols);
    final cw = (w - gap * (cols - 1)) / cols;
    final ch = (h - gap * (rows - 1)) / rows;
    for (final s in packed.slots) {
      final sw = s.w * cw + (s.w - 1) * gap;
      final sh = s.h * ch + (s.h - 1) * gap;
      final o = overrides[s.id];
      if (freeform && o != null && o.hasFreePlacement) {
        out[s.id] = Rect.fromLTWH(
          area.left + o.freeX! * w,
          area.top + o.freeY! * h,
          o.freeW! * w,
          o.freeH! * h,
        );
      } else {
        out[s.id] = Rect.fromLTWH(
          area.left + w - s.col * (cw + gap) - sw,
          area.top + s.row * (ch + gap),
          sw,
          sh,
        );
      }
    }
  } else if (layout.isProHero || layout.isProDual) {
    final hero = layout.isProHero;
    var heroIndex = hero
        ? products.indexWhere((p) => overrides[p.id]?.hero == true)
        : -1;
    if (hero && heroIndex < 0) heroIndex = 0;
    final top = hero
        ? [products[heroIndex]]
        : products.take(2).toList();
    final tail = hero
        ? [
            for (var i = 0; i < products.length; i++)
              if (i != heroIndex) products[i],
          ].take(6).toList()
        : products.skip(2).take(6).toList();
    final unit = (h - 2 * gap) / 11;
    final topH = unit * 5;
    final rowH = unit * 3;
    if (hero) {
      out[top.first.id] =
          Rect.fromLTWH(area.left + w / 6, area.top, w * 4 / 6, topH);
    } else {
      final half = (w - gap) / 2;
      for (var i = 0; i < top.length; i++) {
        // RTL: first item on the right.
        out[top[i].id] =
            Rect.fromLTWH(area.right - half - i * (half + gap), area.top, half, topH);
      }
    }
    for (var r = 0; r < 2; r++) {
      final items = tail.skip(r * 3).take(3).toList();
      if (items.isEmpty) break;
      final rects = _promoRowRects(
        area,
        List.filled(items.length, 1),
        3,
        gap,
        area.top + topH + gap + r * (rowH + gap),
        rowH,
        align,
      );
      for (var c = 0; c < items.length; c++) {
        out[items[c].id] = rects[c];
      }
    }
  } else {
    uniform(products, layout.cols, layout.rowsHint, true);
  }

  // Legacy «✥» offsets become part of the box (one source of truth).
  for (final e in out.entries.toList()) {
    final o = overrides[e.key];
    if (o == null || !o.hasCardOffset) continue;
    out[e.key] = e.value
        .shift(Offset(o.cardOffsetX * _promoPageW, o.cardOffsetY * _promoPageH));
  }
  return out;
}

/// Where a card added to a page goes: the first free slot of [slots], else
/// just under the lowest card. Size = median of the page's cards.
Rect promoFreeCardSlot(List<Rect> taken, List<Rect> slots, Rect area) {
  double median(Iterable<double> v) {
    final list = v.toList()..sort();
    return list.isEmpty ? 0 : list[list.length ~/ 2];
  }

  final size = taken.isEmpty
      ? (slots.isEmpty ? Size(area.width / 3, area.height / 3) : slots.first.size)
      : Size(median(taken.map((r) => r.width)), median(taken.map((r) => r.height)));
  bool free(Rect r) => !taken.any((t) => t.overlaps(r.deflate(2)));
  for (final s in slots) {
    final r = Rect.fromLTWH(s.left, s.top, size.width, size.height);
    if (free(r)) return r;
  }
  var bottom = area.top;
  for (final t in taken) {
    bottom = math.max(bottom, t.bottom);
  }
  return Rect.fromLTWH(area.left, bottom + 8, size.width, size.height);
}

extension _FlyerPageCards on _FlyerPage {
  /// All cards of the page in one full-page stack, each in its stored box.
  /// The selected cards are drawn last (on top).
  Widget _cardCanvas() {
    bool isSel(String id) =>
        selectedProductId == id || selectedIds.contains(id);
    final order = [
      for (final p in products)
        if (!isSel(p.id)) p,
      for (final p in products)
        if (isSel(p.id)) p,
    ];
    final single = selectedIds.length <= 1 && selectedProductId != null;
    return Stack(
      key: const ValueKey('page-card-canvas'),
      clipBehavior: Clip.none,
      children: [
        for (final p in order) _absoluteCard(p, single: single),
      ],
    );
  }

  Widget _absoluteCard(Product p, {required bool single}) {
    final o = itemOverrides[p.id]!;
    final rect = promoCardRectPx(o);
    final ref = promoCardRefPx(o, rect);
    final merged = mergedByPrimary[p.id];
    final selected = showSelection &&
        (selectedIds.contains(p.id) ||
            selectedProductId == p.id ||
            (merged?.any((m) =>
                    selectedIds.contains(m.id) || m.id == selectedProductId) ??
                false));
    final only = selected && single && selectedProductId != null;
    final commit = onCardRectCommit;
    final editable = showSelection && commit != null && !swapMode;
    final imagePan = only && editable && onImagePan != null;
    final live = cardRectDrag;
    Widget bodyFor(Rect box, Size boxRef) => _CardMarker(
      id: p.id,
      child: _AbsoluteCardGestures(
        key: ValueKey('flyer-card-${p.id}'),
        id: p.id,
        rect: box,
        ref: boxRef,
        hitLift: selected && editable && selectedIds.length <= 1 ? 32.0 : 0.0,
        enabled: editable,
        selected: selected,
        imagePanEnabled: imagePan,
        groupIds: selectedIds,
        overrides: itemOverrides,
        live: live,
        onTap: () => onProductTap(p),
        onCommit: commit,
        onResize: onCardResize,
        onActive: onFrameDragActive,
        onImagePan: onImagePan,
        onGestureEnd: onCardGestureEnd,
        guides: cardGuides,
        builder: (imagePanLive, liveBox, liveRef) => _ScaledCard(
          ref: liveRef,
          child: _cardWidget(
            p,
            merged: merged,
            item: o,
            selected: selected,
            compact: liveBox.height < 170 || liveBox.width < 125,
            enlarged: false,
            textScale: math.min(liveRef.height / 190, liveRef.width / 150)
                .clamp(0.62, 1.0)
                .toDouble(),
            surface: pageOverride?.frame?.cardSurface,
            imagePanLive: imagePanLive,
            onPriceDrag: only && onPriceDrag != null
                ? (d) => onPriceDrag!(p.id, d)
                : null,
            onWeightDrag: only && onWeightDrag != null
                ? (d) => onWeightDrag!(p.id, d)
                : null,
          ),
        ),
      ),
    );
    final body = bodyFor(rect, ref);
    // The «✥» pill sits above the card, outside its box. Lift the hit box
    // so that pill stays clickable without changing the card rectangle.
    final lift = selected && editable && selectedIds.length <= 1 ? 32.0 : 0.0;
    Widget place(Rect box, Widget child) {
      if (lift == 0) return Positioned.fromRect(rect: box, child: child);
      return Positioned(
        left: box.left,
        top: box.top - lift,
        width: box.width,
        height: box.height + lift,
        child: child,
      );
    }

    if (live == null) return place(rect, body);
    return ValueListenableBuilder<PromoCardRectDrag?>(
      valueListenable: live,
      child: RepaintBoundary(child: body),
      builder: (context, drag, child) {
        final liveThis = drag != null && drag.id == p.id;
        final box = liveThis ? drag.rect : rect;
        final liveRef = liveThis ? drag.ref : null;
        // Keep the same parent chain while a side handle is dragged so the
        // active gesture is not cancelled by a reparent.
        final liveDrag = liveRef == null ? null : drag;
        final horizontal = liveDrag != null &&
            (liveDrag.rect.height - rect.height).abs() < 0.5;
        final hint = liveDrag == null
            ? null
            : horizontal
                ? 'العرض: ${(liveDrag.rect.width / _promoPageW * 100).round()}%'
                : 'الارتفاع: ${(liveDrag.rect.height / _promoPageH * 100).round()}%';
        return place(
          box,
          Stack(
            clipBehavior: Clip.none,
            children: [
              child!,
              if (hint != null)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: -22,
                  child: IgnorePointer(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        color: const Color(0xFF2563EB),
                        child: Text(
                          hint,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w900,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// Tap selects (the studio handles Ctrl / Shift and double click). On a
/// selected card, a drag on the photo pans the photo; the «✥» pill, the
/// title and the card padding move the card. Corner handles resize it.
/// Pointer travel is measured on the page root, so zoom never skews it.
class _AbsoluteCardGestures extends StatefulWidget {
  const _AbsoluteCardGestures({
    super.key,
    required this.id,
    required this.rect,
    required this.ref,
    required this.enabled,
    required this.selected,
    required this.imagePanEnabled,
    this.hitLift = 0,
    required this.groupIds,
    required this.overrides,
    required this.onTap,
    required this.builder,
    this.live,
    this.onCommit,
    this.onResize,
    this.onActive,
    this.onImagePan,
    this.onGestureEnd,
    this.guides,
  });

  final String id;
  final Rect rect;
  final Size ref;
  final bool enabled;
  final bool selected;
  final bool imagePanEnabled;

  /// Extra hit area above the card so the «✥» pill can sit outside the box.
  final double hitLift;
  final Set<String> groupIds;
  final Map<String, PromoItemOverride> overrides;
  final VoidCallback onTap;
  final Widget Function(
    ValueNotifier<Offset>? imagePanLive,
    Rect box,
    Size ref,
  ) builder;
  final ValueNotifier<PromoCardRectDrag?>? live;
  final void Function(Map<String, Rect> rects)? onCommit;
  final void Function(String id, Rect rect, Size ref)? onResize;
  final ValueChanged<bool>? onActive;
  final void Function(String id, Offset fractionDelta)? onImagePan;
  final VoidCallback? onGestureEnd;
  final ValueNotifier<List<PromoSnapGuide>>? guides;

  @override
  State<_AbsoluteCardGestures> createState() => _AbsoluteCardGesturesState();
}

class _AbsoluteCardGesturesState extends State<_AbsoluteCardGestures> {
  Offset? _down;
  var _moved = false;
  Rect? _startRect;
  final _groupStart = <String, Rect>{};
  var _last = <String, Rect>{};
  int? _corner; // 0 TL, 1 TR, 2 BL, 3 BR
  var _resizeLabel = '';
  final _imagePan = ValueNotifier(Offset.zero);
  final _grabbing = ValueNotifier(false);
  var _panningImage = false;
  var _imagePending = false;
  var _overPhoto = false;
  var _photoPress = false;
  Offset? _pressLocal;
  Offset _imageDelta = Offset.zero;

  @override
  void dispose() {
    _imagePan.dispose();
    _grabbing.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _AbsoluteCardGestures oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The committed offsets are now on the card; drop the live preview.
    if (_imagePending) {
      _imagePending = false;
      _imagePan.value = Offset.zero;
    }
  }

  bool _hits(String key, Offset global) {
    var hit = false;
    void walk(Element element) {
      if (hit) return;
      final widgetKey = element.widget.key;
      if (widgetKey is ValueKey<String> && widgetKey.value == key) {
        final render = element.renderObject;
        if (render is RenderBox && render.hasSize) {
          final local = render.globalToLocal(global);
          if ((Offset.zero & render.size).contains(local)) hit = true;
        }
      }
      element.visitChildren(walk);
    }

    context.visitChildElements(walk);
    return hit;
  }

  bool _hitsPrefix(String prefix, Offset global) {
    var hit = false;
    void walk(Element element) {
      if (hit) return;
      final widgetKey = element.widget.key;
      if (widgetKey is ValueKey<String> &&
          widgetKey.value.startsWith(prefix)) {
        final render = element.renderObject;
        if (render is RenderBox && render.hasSize) {
          final local = render.globalToLocal(global);
          if ((Offset.zero & render.size).contains(local)) hit = true;
        }
      }
      element.visitChildren(walk);
    }

    context.visitChildElements(walk);
    return hit;
  }

  bool _hitsPhoto(Offset global) {
    var hit = false;
    void walk(Element element) {
      if (hit) return;
      final widgetKey = element.widget.key;
      if (widgetKey is ValueKey<String> &&
          widgetKey.value.startsWith('card-photo-')) {
        final render = element.renderObject;
        if (render is RenderBox && render.hasSize) {
          final local = render.globalToLocal(global);
          if ((Offset.zero & render.size).contains(local)) hit = true;
        }
      }
      element.visitChildren(walk);
    }

    context.visitChildElements(walk);
    return hit;
  }

  bool _photoPanAt(Offset global) {
    if (!widget.imagePanEnabled || !_hitsPhoto(global)) return false;
    if (_hits('card-move-${widget.id}', global)) return false;
    if (_hits('price-badge-${widget.id}', global)) return false;
    if (_hitsPrefix('weight-badge-', global)) return false;
    for (var c = 0; c < 4; c++) {
      if (_hits('card-resize-${widget.id}-$c', global)) return false;
      if (_hits('card-side-${widget.id}-$c', global)) return false;
    }
    return true;
  }

  void _beginImagePan() {
    _panningImage = true;
    _grabbing.value = true;
    // Measure from the press, not from where the pan was recognized, so the
    // photo stays under the pointer (slop is not lost).
    _down = _pressLocal ?? _down;
    _imageDelta = Offset.zero;
    _imagePan.value = Offset.zero;
  }

  void _updateImagePan(Offset global) {
    final down = _down;
    final rect = widget.rect;
    if (down == null || rect.width <= 0 || rect.height <= 0) return;
    // Same units the card already stores: fractions of the displayed card
    // width, and of 78% of its displayed height. Page-root deltas already
    // exclude canvas zoom; dividing by the displayed box excludes FittedBox.
    final page = _local(global) - down;
    _imageDelta = Offset(
      page.dx / rect.width,
      page.dy / (rect.height * 0.78),
    );
    _imagePan.value = _imageDelta;
  }

  void _endImagePan({required bool commit}) {
    final delta = _imageDelta;
    _panningImage = false;
    _grabbing.value = false;
    _down = null;
    _imageDelta = Offset.zero;
    if (!commit || delta == Offset.zero) {
      _imagePan.value = Offset.zero;
      return;
    }
    _imagePending = true;
    widget.onImagePan?.call(widget.id, delta);
    widget.onGestureEnd?.call();
  }

  Offset _local(Offset global) {
    final root = context.findAncestorRenderObjectOfType<_RenderPageRoot>();
    return root == null ? global : root.globalToLocal(global);
  }

  void _beginMove(Offset global) {
    _down = _local(global);
    _moved = false;
    _startRect = widget.rect;
    _groupStart
      ..clear()
      ..addAll({
        if (widget.selected)
          for (final id in widget.groupIds)
            if (widget.overrides[id]?.hasRect ?? false)
              id: promoCardRectPx(widget.overrides[id]!),
      });
    _groupStart[widget.id] = widget.rect;
    _last = {};
  }

  void _move(Offset global) {
    final down = _down;
    final start = _startRect;
    if (down == null || start == null) return;
    var delta = _local(global) - down;
    if (!_moved && delta.distance < 3) return;
    if (!_moved) {
      _moved = true;
      widget.onActive?.call(true);
      if (!widget.selected) widget.onTap();
    }
    // Snap the dragged card's centre to the page centre.
    final cx = start.center.dx + delta.dx;
    final sx = promoSnapTo(cx, const [_promoPageW / 2], _snapThreshold);
    final guides = <PromoSnapGuide>[];
    if (sx != null) {
      delta = Offset(delta.dx + sx - cx, delta.dy);
      guides.add((vertical: true, position: sx));
    }
    widget.guides?.value = guides;
    _last = {
      for (final e in _groupStart.entries) e.key: e.value.shift(delta),
    };
    widget.live?.value = (id: widget.id, rect: _last[widget.id]!, ref: null);
    // Other selected cards follow through the studio's overrides on commit;
    // during the drag only the grabbed card is live.
  }

  void _endMove() {
    final down = _down;
    _down = null;
    if (down == null) return;
    widget.guides?.value = const [];
    if (!_moved) {
      widget.onTap();
      return;
    }
    widget.onActive?.call(false);
    widget.live?.value = null;
    if (_last.isNotEmpty) widget.onCommit?.call(_last);
  }

  int? _side; // 0 left, 1 right, 2 top, 3 bottom
  Size? _startRef;

  void _beginResize(int corner, Offset global) {
    _corner = corner;
    _side = null;
    _down = _local(global);
    _startRect = widget.rect;
    _startRef = widget.ref;
    _moved = false;
    widget.onActive?.call(true);
  }

  void _beginSide(int side, Offset global) {
    _side = side;
    _corner = null;
    _down = _local(global);
    _startRect = widget.rect;
    _startRef = widget.ref;
    _moved = false;
    widget.onActive?.call(true);
  }

  /// One edge moves. The opposite edge stays put. Page pixels, zoom already removed.
  Rect _sideRect(Offset global) {
    final start = _startRect!;
    final d = _local(global) - _down!;
    const minW = 0.08 * _promoPageW;
    const minH = 0.06 * _promoPageH;
    var left = start.left;
    var top = start.top;
    var right = start.right;
    var bottom = start.bottom;
    switch (_side!) {
      case 0:
        final maxLeft = right - minW;
        final minLeft = math.min(0.0, start.left);
        left = (start.left + d.dx).clamp(minLeft, math.max(minLeft, maxLeft));
      case 1:
        right = (start.right + d.dx).clamp(
          left + minW,
          math.max(start.right, _promoPageW),
        );
      case 2:
        final maxTop = bottom - minH;
        final minTop = math.min(0.0, start.top);
        top = (start.top + d.dy).clamp(minTop, math.max(minTop, maxTop));
      default:
        bottom = (start.bottom + d.dy).clamp(
          top + minH,
          math.max(start.bottom, _promoPageH),
        );
    }
    return Rect.fromLTRB(left, top, right, bottom);
  }

  /// Keep the current uniform scale and let the reference box follow the new edge.
  Size _sideRef(Rect next) {
    final start = _startRect!;
    final ref = _startRef ?? widget.ref;
    if (_side == 0 || _side == 1) {
      final scale = ref.height <= 0 ? 1.0 : start.height / ref.height;
      final safe = scale <= 0 ? 1.0 : scale;
      return Size(next.width / safe, ref.height);
    }
    final scale = ref.width <= 0 ? 1.0 : start.width / ref.width;
    final safe = scale <= 0 ? 1.0 : scale;
    return Size(ref.width, next.height / safe);
  }

  void _resizeSide(Offset global) {
    if (_side == null || _down == null || _startRect == null) return;
    _moved = true;
    final next = _sideRect(global);
    widget.live?.value = (id: widget.id, rect: next, ref: _sideRef(next));
  }

  void _endSide() {
    if (_side == null) return;
    final live = widget.live?.value;
    final rect = live?.rect ?? _startRect!;
    final ref = live?.ref ?? _startRef ?? widget.ref;
    _side = null;
    _down = null;
    widget.onActive?.call(false);
    widget.live?.value = null;
    if (_moved) widget.onResize?.call(widget.id, rect, ref);
  }

  Rect _resized(Offset global) {
    final start = _startRect!;
    final d = _local(global) - _down!;
    final corner = _corner!;
    final left = corner == 0 || corner == 2;
    final top = corner == 0 || corner == 1;
    // Aspect locked: follow the larger relative change.
    final dw = left ? -d.dx : d.dx;
    final dh = top ? -d.dy : d.dy;
    var scale = math.max(
      (start.width + dw) / start.width,
      (start.height + dh) / start.height,
    );
    final minScale = math.max(
      0.08 * _promoPageW / start.width,
      40 / start.height,
    );
    final maxScale = math.min(
      0.98 * _promoPageW / start.width,
      0.98 * _promoPageH / start.height,
    );
    scale = scale.clamp(math.min(minScale, maxScale), math.max(minScale, maxScale));
    final w = start.width * scale;
    final h = start.height * scale;
    _resizeLabel = '${(w / widget.ref.width * 100).round()}%';
    return Rect.fromLTWH(
      left ? start.right - w : start.left,
      top ? start.bottom - h : start.top,
      w,
      h,
    );
  }

  void _resize(Offset global) {
    if (_corner == null || _down == null) return;
    _moved = true;
    widget.live?.value = (id: widget.id, rect: _resized(global), ref: null);
    setState(() {});
  }

  void _endResize(Offset? global) {
    if (_corner == null) return;
    final rect = widget.live?.value?.rect ?? _startRect!;
    _corner = null;
    _down = null;
    widget.onActive?.call(false);
    widget.live?.value = null;
    setState(() => _resizeLabel = '');
    if (_moved) widget.onResize?.call(widget.id, rect, widget.ref);
  }

  /// Side resize reflows this card only. Move and corner resize keep the
  /// committed reference box, so those drags do not rebuild the content.
  Widget _liveCard() {
    final pan = widget.imagePanEnabled ? _imagePan : null;
    Widget card(Rect box, Size ref) => widget.builder(pan, box, ref);
    final live = widget.live;
    if (live == null) return card(widget.rect, widget.ref);
    return ValueListenableBuilder<PromoCardRectDrag?>(
      valueListenable: live,
      child: card(widget.rect, widget.ref),
      builder: (context, drag, child) {
        final ref = drag != null && drag.id == widget.id ? drag.ref : null;
        if (ref == null) return child!;
        return card(drag!.rect, ref);
      },
    );
  }

  Widget _sideHandle(int side) {
    final left = side == 0;
    final right = side == 1;
    final top = side == 2;
    final vertical = left || right;
    return Positioned(
      left: left ? -9 : (right ? null : 0),
      right: right ? -9 : (left ? null : 0),
      top: top ? -9 : (side == 3 ? null : 0),
      bottom: side == 3 ? -9 : (top ? null : 0),
      width: vertical ? 18 : null,
      height: vertical ? null : 18,
      child: MouseRegion(
        cursor: vertical
            ? SystemMouseCursors.resizeLeftRight
            : SystemMouseCursors.resizeUpDown,
        child: GestureDetector(
          key: ValueKey('card-side-${widget.id}-$side'),
          behavior: HitTestBehavior.opaque,
          onPanStart: (d) => _beginSide(side, d.globalPosition),
          onPanUpdate: (d) => _resizeSide(d.globalPosition),
          onPanEnd: (_) => _endSide(),
          onPanCancel: _endSide,
          child: Center(
            child: Container(
              width: vertical ? 6 : 22,
              height: vertical ? 22 : 6,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: const Color(0xFF2563EB), width: 2),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _handle(int corner) {
    final left = corner == 0 || corner == 2;
    final top = corner == 0 || corner == 1;
    return Positioned(
      left: left ? -9 : null,
      right: left ? null : -9,
      top: top ? -9 : null,
      bottom: top ? null : -9,
      child: MouseRegion(
        cursor: (corner == 0 || corner == 3)
            ? SystemMouseCursors.resizeUpLeftDownRight
            : SystemMouseCursors.resizeUpRightDownLeft,
        child: GestureDetector(
          key: ValueKey('card-resize-${widget.id}-$corner'),
          behavior: HitTestBehavior.opaque,
          onPanStart: (d) => _beginResize(corner, d.globalPosition),
          onPanUpdate: (d) => _resize(d.globalPosition),
          onPanEnd: (d) => _endResize(d.globalPosition),
          onPanCancel: () => _endResize(null),
          child: SizedBox(
            width: 18,
            height: 18,
            child: Center(
              child: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  border: Border.all(color: const Color(0xFF2563EB), width: 2),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final w = widget;
    // A pan on the card body moves it, except a selected card's photo,
    // which pans the image. Price / weight badges keep their own drag.
    final chrome = ValueListenableBuilder<bool>(
      valueListenable: _grabbing,
      builder: (context, grabbing, child) => MouseRegion(
      cursor: grabbing
          ? SystemMouseCursors.grabbing
          : (_overPhoto ? SystemMouseCursors.grab : MouseCursor.defer),
      onHover: w.imagePanEnabled
          ? (e) {
              final over = _photoPanAt(e.position);
              if (over != _overPhoto) setState(() => _overPhoto = over);
            }
          : null,
      onExit: w.imagePanEnabled
          ? (_) {
              if (_overPhoto) setState(() => _overPhoto = false);
            }
          : null,
      child: child,
    ),
      child: Listener(
        onPointerDown: w.enabled
            ? (e) {
                _pressLocal = _local(e.position);
                _photoPress = _photoPanAt(e.position);
              }
            : null,
        child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: w.onTap,
      onPanStart: w.enabled
          ? (d) {
              if (_photoPress) {
                _beginImagePan();
                return;
              }
              _beginMove(d.globalPosition);
            }
          : null,
      onPanUpdate: w.enabled
          ? (d) {
              if (_panningImage) {
                _updateImagePan(d.globalPosition);
                return;
              }
              if (_down != null && _corner == null) _move(d.globalPosition);
            }
          : null,
      onPanEnd: w.enabled
          ? (_) {
              if (_panningImage) {
                _endImagePan(commit: true);
                return;
              }
              if (_corner == null && _side == null) _endMove();
            }
          : null,
      onPanCancel: () {
        if (_panningImage) {
          _endImagePan(commit: false);
          return;
        }
        _down = null;
        if (_moved) {
          widget.onActive?.call(false);
          widget.live?.value = null;
        }
      },
      child: Stack(
        clipBehavior: Clip.none,
        fit: StackFit.expand,
        children: [
          _liveCard(),
          if (w.selected && w.enabled)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(color: const Color(0xFF2563EB), width: 2),
                  ),
                ),
              ),
            ),
          if (w.selected && w.enabled && w.groupIds.length <= 1) ...[
            for (var c = 0; c < 4; c++) _handle(c),
            for (var s = 0; s < 4; s++) _sideHandle(s),
          ],
          if (_resizeLabel.isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              bottom: -22,
              child: Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  color: const Color(0xFF2563EB),
                  child: Text(
                    _resizeLabel,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w900,
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
    ),
    );
    if (w.hitLift <= 0) return chrome;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          top: w.hitLift,
          left: 0,
          right: 0,
          bottom: 0,
          child: chrome,
        ),
        if (w.selected && w.enabled && w.groupIds.length <= 1)
          Positioned(
            top: 2,
            left: 0,
            right: 0,
            child: Center(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: w.enabled
                    ? (d) => _beginMove(d.globalPosition)
                    : null,
                onPanUpdate: w.enabled
                    ? (d) {
                        if (_down != null && _corner == null && _side == null) {
                          _move(d.globalPosition);
                        }
                      }
                    : null,
                onPanEnd: w.enabled
                    ? (_) {
                        if (_corner == null && _side == null) _endMove();
                      }
                    : null,
                onPanCancel: () {
                  _down = null;
                  if (_moved) {
                    widget.onActive?.call(false);
                    widget.live?.value = null;
                  }
                },
                child: Container(
                  key: ValueKey('card-move-${w.id}'),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFF2563EB),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: const Text(
                    '✥',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                      height: 1.2,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Lays a card out at its reference size and scales it uniformly into its
/// box, so photo, price, weight badge and title scale together.
class _ScaledCard extends StatelessWidget {
  const _ScaledCard({required this.ref, required this.child});

  final Size ref;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return FittedBox(
      fit: BoxFit.fill,
      child: SizedBox(width: ref.width, height: ref.height, child: child),
    );
  }
}
