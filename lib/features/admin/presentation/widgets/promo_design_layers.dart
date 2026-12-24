part of 'promotional_magazine_generator.dart';

/// A magnetic alignment line in page pixels: vertical lines sit at x.
typedef PromoSnapGuide = ({bool vertical, double position});

/// The card being dragged by «✥» and its live offset in page pixels.
typedef PromoCardDrag = ({String id, Offset offset});

const _snapColor = Color(0xFFEC4899);
const _snapThreshold = 7.0;

/// Marks the page box so card rects can be measured in page coordinates.
class _PageRoot extends SingleChildRenderObjectWidget {
  const _PageRoot({super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderPageRoot();
}

class _RenderPageRoot extends RenderProxyBox {}

/// Marks one product card (visual rect, including its free offset).
class _CardMarker extends SingleChildRenderObjectWidget {
  const _CardMarker({required this.id, super.child});

  final String id;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCardMarker(id);

  @override
  void updateRenderObject(BuildContext context, _RenderCardMarker render) {
    render.id = id;
  }
}

class _RenderCardMarker extends RenderProxyBox {
  _RenderCardMarker(this.id);

  String id;
}

/// Card id → visual rect in page pixels, for the page under [root].
Map<String, Rect> promoCardRects(RenderObject root) {
  _RenderPageRoot? page;
  void find(RenderObject o) {
    if (page != null) return;
    if (o is _RenderPageRoot) {
      page = o;
      return;
    }
    o.visitChildren(find);
  }

  find(root);
  final base = page;
  final out = <String, Rect>{};
  if (base == null) return out;
  void visit(RenderObject o) {
    if (o is _RenderCardMarker && o.attached && o.hasSize) {
      out[o.id] = MatrixUtils.transformRect(
        o.getTransformTo(base),
        Offset.zero & o.size,
      );
    }
    o.visitChildren(visit);
  }

  base.visitChildren(visit);
  return out;
}

extension _FlyerPageDesign on _FlyerPage {
  static const _w = _PromoMagazineDialogState._pageW;
  static const _h = _PromoMagazineDialogState._pageH;

  /// Base colour, [contentBg] («خلفية منطقة الأصناف»), then the design
  /// images in stack order (printed).
  Widget _designBackground(PromoPageFrame frame, {Widget? contentBg}) {
    final drag = designDrag;
    Widget image(PromoDesignLayer l) => IgnorePointer(
          child: Image.memory(
            l.bytes,
            fit: _frameBoxFit(l.fit),
            gaplessPlayback: true,
            filterQuality: FilterQuality.high,
          ),
        );
    Widget placed(PromoDesignLayer l, Widget child) => Positioned(
          key: ValueKey('design-layer-${l.id}'),
          left: l.x * _w,
          top: l.y * _h,
          width: l.width * _w,
          height: l.height * _h,
          child: child,
        );
    return RepaintBoundary(
      child: ClipRect(
        child: Stack(
          children: [
            Positioned.fill(
              child: ColoredBox(
                key: const ValueKey('page-base-color'),
                color: frame.pageBaseColor ?? Colors.white,
              ),
            ),
            if (contentBg != null) Positioned.fill(child: contentBg),
            for (final l in frame.designLayers)
              if (drag == null)
                placed(l, _withOpacity(l.opacity, image(l)))
              else
                // Live move / resize / opacity repaints only this image.
                ValueListenableBuilder<PromoDesignLayer?>(
                  key: ValueKey('design-live-${l.id}'),
                  valueListenable: drag,
                  child: RepaintBoundary(child: image(l)),
                  builder: (context, live, child) {
                    final cur = live != null && live.id == l.id ? live : l;
                    return placed(
                        cur, Opacity(opacity: cur.opacity, child: child));
                  },
                ),
          ],
        ),
      ),
    );
  }

  Widget _withOpacity(double opacity, Widget child) =>
      opacity >= 1 ? child : Opacity(opacity: opacity, child: child);

  /// Clicking exposed page background selects the design image under it.
  List<Widget> _designHitArea(PromoPageFrame frame) {
    final select = onDesignSelect;
    if (!frameEditing || select == null || frame.designLayers.isEmpty) {
      return const [];
    }
    return [
      Positioned.fill(
        child: _DesignTapCatcher(
          layers: frame.designLayers,
          onSelect: select,
        ),
      ),
    ];
  }

  /// Snap guides and the selected design box (current page only, never
  /// printed: export turns [frameEditing] off).
  List<Widget> _editingOverlays(PromoPageFrame? frame) {
    if (!frameEditing) return const [];
    final id = selectedDesignLayer;
    final layer = frame == null || id == null ? null : frame.layer(id);
    final set = onFrameSet;
    final guides = cardGuides;
    return [
      if (guides != null)
        Positioned.fill(
          child: IgnorePointer(
            child: ValueListenableBuilder<List<PromoSnapGuide>>(
              valueListenable: guides,
              builder: (context, lines, child) => lines.isEmpty
                  ? const SizedBox.shrink()
                  : CustomPaint(
                      key: const ValueKey('card-snap-guides'),
                      painter: _SnapGuidePainter(lines),
                    ),
            ),
          ),
        ),
      if (layer != null && frame != null && set != null)
        Positioned.fill(
          child: _DesignLayerEditor(
            key: ValueKey('design-editor-${layer.id}'),
            layer: layer,
            onLive: (l) => designDrag?.value = l,
            onCommit: (l) => set(frame.withLayer(l)),
            onToggleAspect: () =>
                set(frame.withLayer(layer.copyWith(lockAspect: !layer.lockAspect))),
            onActive: onFrameDragActive,
            onDone: onDesignSelect == null ? null : () => onDesignSelect!(null),
          ),
        ),
    ];
  }

  /// Every card: its free offset, a marker for snapping, and the «✥» move
  /// handle when it is the single selected card. The tree shape never
  /// changes with selection, so card state and images are kept.
  Widget _positionedCard(
    String id,
    PromoItemOverride? item, {
    required bool movable,
    required Widget child,
  }) {
    final offset = Offset(
      (item?.cardOffsetX ?? 0) * _w,
      (item?.cardOffsetY ?? 0) * _h,
    );
    final commit = onCardCommit;
    final drag = cardDrag;
    final body = _CardMarker(
      id: id,
      child: Stack(
        clipBehavior: Clip.none,
        fit: StackFit.passthrough,
        children: [
          child,
          if (movable && commit != null && showSelection)
            Positioned(
              top: 3,
              left: 0,
              right: 0,
              child: Center(
                child: _CardMoveHandle(
                  key: ValueKey('card-move-$id'),
                  id: id,
                  offset: offset,
                  live: drag,
                  onCommit: commit,
                  onActive: onFrameDragActive,
                  guides: cardGuides,
                ),
              ),
            ),
        ],
      ),
    );
    if (drag == null) return Transform.translate(offset: offset, child: body);
    // While dragging only this transform changes; the card is not rebuilt
    // or repainted.
    return ValueListenableBuilder<PromoCardDrag?>(
      valueListenable: drag,
      child: RepaintBoundary(child: body),
      builder: (context, live, child) => Transform.translate(
        offset: live != null && live.id == id ? live.offset : offset,
        child: child,
      ),
    );
  }
}

class _DesignTapCatcher extends StatefulWidget {
  const _DesignTapCatcher({required this.layers, required this.onSelect});

  final List<PromoDesignLayer> layers;
  final ValueChanged<String?> onSelect;

  @override
  State<_DesignTapCatcher> createState() => _DesignTapCatcherState();
}

class _DesignTapCatcherState extends State<_DesignTapCatcher> {
  Offset? _down;

  @override
  Widget build(BuildContext context) {
    const w = _PromoMagazineDialogState._pageW;
    const h = _PromoMagazineDialogState._pageH;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) => _down = e.localPosition,
      onPointerUp: (e) {
        final down = _down;
        _down = null;
        if (down == null || (e.localPosition - down).distance > 6) return;
        for (final l in widget.layers.reversed) {
          final r = Rect.fromLTWH(l.x * w, l.y * h, l.width * w, l.height * h);
          if (r.contains(e.localPosition)) {
            widget.onSelect(l.id);
            return;
          }
        }
      },
    );
  }
}

/// Empty middle-band click → «خلفية منطقة الأصناف», unless a design image
/// is under the pointer (that one is picked by [_DesignTapCatcher]).
class _ContentBgTapCatcher extends StatefulWidget {
  const _ContentBgTapCatcher({required this.designs, required this.onSelect});

  final List<PromoDesignLayer> designs;
  final VoidCallback onSelect;

  @override
  State<_ContentBgTapCatcher> createState() => _ContentBgTapCatcherState();
}

class _ContentBgTapCatcherState extends State<_ContentBgTapCatcher> {
  Offset? _down;

  @override
  Widget build(BuildContext context) {
    const w = _PromoMagazineDialogState._pageW;
    const h = _PromoMagazineDialogState._pageH;
    return Listener(
      key: const Key('content-bg-hit'),
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) => _down = e.position,
      onPointerUp: (e) {
        final down = _down;
        _down = null;
        if (down == null || (e.position - down).distance > 6) return;
        final root = context.findAncestorRenderObjectOfType<_RenderPageRoot>();
        if (root != null && root.hasSize) {
          final at = root.globalToLocal(e.position);
          for (final l in widget.designs) {
            final r =
                Rect.fromLTWH(l.x * w, l.y * h, l.width * w, l.height * h);
            if (r.contains(at)) return;
          }
        }
        widget.onSelect();
      },
    );
  }
}

/// Dashed outline + hint of the selected content area (never printed).
class _ContentBgHighlight extends StatelessWidget {
  const _ContentBgHighlight();

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      key: const Key('content-bg-selected'),
      foregroundPainter: _DashedRectPainter(
        color: const Color(0xFFF97316),
        radius: 6,
      ),
      child: Align(
        alignment: Alignment.topCenter,
        child: Container(
          margin: const EdgeInsets.only(top: 6),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: const Color(0xEE9A3412),
            borderRadius: BorderRadius.circular(999),
          ),
          child: const Text(
            'تم تحديد خلفية منطقة الأصناف — اضغط Ctrl+V للصق صورة أو لون',
            style: TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ),
    );
  }
}

/// Dashed move / resize box of the selected design image (non-printable).
class _DesignLayerEditor extends StatefulWidget {
  const _DesignLayerEditor({
    super.key,
    required this.layer,
    required this.onLive,
    required this.onCommit,
    this.onToggleAspect,
    this.onActive,
    this.onDone,
  });

  final PromoDesignLayer layer;

  /// Every pointer move (preview only, no history).
  final ValueChanged<PromoDesignLayer> onLive;

  /// Release: the final layer, one undo step.
  final ValueChanged<PromoDesignLayer> onCommit;

  /// «حر / قفل النسبة» on the floating pill.
  final VoidCallback? onToggleAspect;
  final ValueChanged<bool>? onActive;
  final VoidCallback? onDone;

  @override
  State<_DesignLayerEditor> createState() => _DesignLayerEditorState();
}

class _DesignLayerEditorState extends State<_DesignLayerEditor> {
  static const _w = _PromoMagazineDialogState._pageW;
  static const _h = _PromoMagazineDialogState._pageH;

  /// Working copy while dragging (pointer events can outrun rebuilds).
  PromoDesignLayer? _drag;

  /// The layer when the drag started and the total pointer travel: every
  /// update is recomputed from these, so a clamped edge stays under the
  /// pointer instead of drifting.
  PromoDesignLayer? _origin;
  var _travel = Offset.zero;

  PromoDesignLayer get _l => _drag ?? widget.layer;

  void _start(DragStartDetails _) {
    _origin = widget.layer;
    _travel = Offset.zero;
    widget.onActive?.call(true);
  }

  void _update(
    DragUpdateDetails d,
    PromoDesignLayer Function(PromoDesignLayer origin, double dx, double dy)
        apply,
  ) {
    final origin = _origin;
    if (origin == null) return;
    _travel += d.delta;
    final next = apply(origin, _travel.dx / _w, _travel.dy / _h);
    setState(() => _drag = next);
    widget.onLive(next);
  }

  void _end() {
    final last = _drag;
    _origin = null;
    if (last == null) return;
    widget.onActive?.call(false);
    widget.onCommit(last);
    _drag = null;
  }

  @override
  Widget build(BuildContext context) {
    final l = _l;
    final r = Rect.fromLTWH(l.x * _w, l.y * _h, l.width * _w, l.height * _h);
    final editable = !l.locked;
    const handles = [
      (-1, -1), (0, -1), (1, -1), //
      (-1, 0), (1, 0),
      (-1, 1), (0, 1), (1, 1),
    ];
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fromRect(
          rect: r,
          child: IgnorePointer(
            ignoring: !editable,
            child: MouseRegion(
              cursor: SystemMouseCursors.move,
              child: GestureDetector(
                key: const ValueKey('design-layer-box'),
                behavior: HitTestBehavior.opaque,
                onPanStart: _start,
                onPanUpdate: (d) => _update(d, promoMoveLayer),
                onPanEnd: (_) => _end(),
                onPanCancel: _end,
                child: CustomPaint(
                  painter: _DashedRectPainter(color: _guideColor, radius: 0),
                ),
              ),
            ),
          ),
        ),
        // Above the box (below it, or inside, when there is no room) so it
        // never covers the top / bottom handles.
        Positioned(
          left: math.max(0, r.left) + 6,
          top: r.top >= 40
              ? r.top - 38
              : r.bottom + 40 <= _h
                  ? r.bottom + 12
                  : math.max(0, r.top) + 16,
          child: Material(
            color: _guideColor,
            borderRadius: BorderRadius.circular(999),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 3, 4, 3),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    l.locked
                        ? '🔒 صورة تصميم مثبتة'
                        : 'الأطراف: تغيير جهة واحدة • الأركان: تغيير الحجم • اسحب للتحريك',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (!l.locked && widget.onToggleAspect != null)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(start: 6),
                      child: TextButton(
                        key: const ValueKey('design-pill-aspect'),
                        onPressed: widget.onToggleAspect,
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.white,
                          backgroundColor: const Color(0x33FFFFFF),
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 24),
                        ),
                        child:
                            Text(l.lockAspect ? '🔒 قفل النسبة' : '↔ حر'),
                      ),
                    ),
                  if (widget.onDone != null)
                    TextButton(
                      key: const ValueKey('design-layer-done'),
                      onPressed: widget.onDone,
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(0, 24),
                      ),
                      child: const Text('✓ تم'),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (editable)
          for (final (hx, hy) in handles)
            // Kept fully on the page so handles on a page edge stay
            // visible and grabbable.
            Positioned(
              left: (r.left + (hx + 1) / 2 * r.width - 11)
                  .clamp(0.0, _w - 22),
              top: (r.top + (hy + 1) / 2 * r.height - 11)
                  .clamp(0.0, _h - 22),
              child: MouseRegion(
                cursor: switch ((hx, hy)) {
                  (0, _) => SystemMouseCursors.resizeUpDown,
                  (_, 0) => SystemMouseCursors.resizeLeftRight,
                  (-1, -1) || (1, 1) => SystemMouseCursors.resizeUpLeftDownRight,
                  _ => SystemMouseCursors.resizeUpRightDownLeft,
                },
                child: GestureDetector(
                  key: ValueKey('design-handle-$hx$hy'),
                  behavior: HitTestBehavior.opaque,
                  onPanStart: _start,
                  onPanUpdate: (d) => _update(
                    d,
                    (o, dx, dy) => promoResizeLayer(
                      o,
                      hx,
                      hy,
                      dx,
                      dy,
                      fromCenter: HardwareKeyboard.instance.isAltPressed,
                    ),
                  ),
                  onPanEnd: (_) => _end(),
                  onPanCancel: _end,
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: Center(
                      child: Container(
                        width: hx == 0 ? 22 : (hy == 0 ? 10 : 16),
                        height: hy == 0 ? 22 : (hx == 0 ? 10 : 16),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          border: Border.all(color: _guideColor, width: 2),
                          borderRadius:
                              BorderRadius.circular(hx == 0 || hy == 0 ? 4 : 8),
                        ),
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

/// «✥»: drags the whole selected card; snaps its centre to the page centre
/// and to other cards' centres.
class _CardMoveHandle extends StatefulWidget {
  const _CardMoveHandle({
    super.key,
    required this.id,
    required this.offset,
    required this.onCommit,
    this.live,
    this.onActive,
    this.guides,
  });

  final String id;
  final Offset offset;

  /// Release: final offset in page pixels (one undo step).
  final void Function(String id, Offset offsetPx) onCommit;

  /// Live offset while dragging (moves only this card's transform).
  final ValueNotifier<PromoCardDrag?>? live;
  final ValueChanged<bool>? onActive;
  final ValueNotifier<List<PromoSnapGuide>>? guides;

  @override
  State<_CardMoveHandle> createState() => _CardMoveHandleState();
}

class _CardMoveHandleState extends State<_CardMoveHandle> {
  var _start = Offset.zero;
  var _raw = Offset.zero;
  Rect? _base;
  var _xs = const <double>[];
  var _ys = const <double>[];
  var _active = false;
  Offset? _last;

  void _begin(DragStartDetails _) {
    _active = true;
    widget.onActive?.call(true);
    _start = widget.offset;
    _raw = Offset.zero;
    _last = null;
    final root = context.findAncestorRenderObjectOfType<_RenderPageRoot>();
    final rects = root == null ? <String, Rect>{} : promoCardRects(root);
    _base = rects.remove(widget.id)?.shift(-_start);
    _xs = [
      _PromoMagazineDialogState._pageW / 2,
      for (final r in rects.values) r.center.dx,
    ];
    _ys = [for (final r in rects.values) r.center.dy];
  }

  void _update(DragUpdateDetails d) {
    _raw += d.delta;
    var next = _start + _raw;
    final guides = <PromoSnapGuide>[];
    final base = _base;
    if (base != null) {
      final c = base.center + next;
      final sx = promoSnapTo(c.dx, _xs, _snapThreshold);
      if (sx != null) {
        next = Offset(next.dx + sx - c.dx, next.dy);
        guides.add((vertical: true, position: sx));
      }
      final sy = promoSnapTo(c.dy, _ys, _snapThreshold);
      if (sy != null) {
        next = Offset(next.dx, next.dy + sy - c.dy);
        guides.add((vertical: false, position: sy));
      }
    }
    if (guides.isNotEmpty || widget.guides?.value.isNotEmpty == true) {
      widget.guides?.value = guides;
    }
    _last = next;
    widget.live?.value = (id: widget.id, offset: next);
  }

  void _finish() {
    if (!_active) return;
    _active = false;
    widget.guides?.value = const [];
    widget.onActive?.call(false);
    final last = _last;
    _last = null;
    if (last != null) {
      widget.onCommit(widget.id, last);
    } else {
      widget.live?.value = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.move,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: _begin,
        onPanUpdate: _update,
        onPanEnd: (_) => _finish(),
        onPanCancel: _finish,
        child: Tooltip(
          message: 'اسحب لتحريك الكارت بحرية (أو الأسهم)',
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
            decoration: BoxDecoration(
              color: _guideColor,
              borderRadius: BorderRadius.circular(999),
              boxShadow: const [
                BoxShadow(color: Color(0x40000000), blurRadius: 6),
              ],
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
    );
  }
}

class _SnapGuidePainter extends CustomPainter {
  _SnapGuidePainter(this.guides);

  final List<PromoSnapGuide> guides;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = _snapColor
      ..strokeWidth = 1.5;
    for (final g in guides) {
      final length = g.vertical ? size.height : size.width;
      for (var t = 0.0; t < length; t += 10) {
        final end = math.min(t + 6, length);
        if (g.vertical) {
          canvas.drawLine(
              Offset(g.position, t), Offset(g.position, end), paint);
        } else {
          canvas.drawLine(
              Offset(t, g.position), Offset(end, g.position), paint);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_SnapGuidePainter old) => old.guides != guides;
}

/// Sidebar: «صور التصميم والخلفيات», «محاذاة الصف الأخير», card position.
extension _DesignLayerTools on _PromoMagazineDialogState {
  static const _pageAspect =
      _PromoMagazineDialogState._pageW / _PromoMagazineDialogState._pageH;

  List<Widget> _rowAlignTools(int page, PromoPageFrame f) {
    return [
      Row(
        children: [
          const Expanded(
            child: Text(
              'محاذاة الصف الأخير',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
            ),
          ),
          SegmentedButton<PromoRowAlign>(
            key: const Key('last-row-align'),
            showSelectedIcon: false,
            style: const ButtonStyle(visualDensity: VisualDensity.compact),
            segments: [
              for (final a in PromoRowAlign.values)
                ButtonSegment(
                  value: a,
                  label: Text(a.label, key: Key('last-row-${a.name}')),
                ),
            ],
            selected: {f.lastRowAlign},
            onSelectionChanged: (v) =>
                _editFrame(page, (f) => f.copyWith(lastRowAlign: v.first)),
          ),
        ],
      ),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          key: const Key('cards-reset-all'),
          onPressed: () => _resetAllCardOffsets(page),
          icon: const Icon(Icons.grid_view_rounded, size: 16),
          label: const Text('إعادة ضبط مواضع كل الكروت'),
        ),
      ),
      const SizedBox(height: 4),
    ];
  }

  List<Widget> _designLayerTools(int page, PromoPageFrame f) {
    final layers = f.designLayers;
    final selected = _designLayerId == null ? null : f.layer(_designLayerId!);
    return [
      Text(
        'أضف صورة تصميم أو أكثر (بانر أعلى + بانر أسفل مثلاً). كل صورة تظهر '
        'بنسبتها الأصلية بدون مط، ويمكن سحبها وتغيير حجمها على الصفحة.',
        style: TextStyle(fontSize: 11.5, color: context.palette.muted),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          FilledButton.tonalIcon(
            key: const Key('design-add-upload'),
            onPressed: _busy ? null : () => unawaited(_pickDesignImages(page)),
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 16),
            label: const Text('+ رفع صورة تصميم (صورة/PDF)'),
          ),
          OutlinedButton.icon(
            key: const Key('design-add-paste'),
            onPressed: () => unawaited(_pasteFrameBackground(page)),
            icon: const Icon(Icons.content_paste_rounded, size: 16),
            label: const Text('+ لصق صورة تصميم (Ctrl+V)'),
          ),
        ],
      ),
      _sectionTitle('لون أساس الصفحة (خلف الصور)'),
      _colorRow(
        key: const Key('page-base-colors'),
        value: f.pageBaseColor,
        swatchKey: (c) => Key('page-base-${c.toARGB32()}'),
        customKey: 'page-base-custom',
        onPick: (c) => _editFrame(page, (f) => f.copyWith(pageBaseColor: c)),
        clearTooltip: 'أبيض (افتراضي)',
        onClear: f.pageBaseColor == null
            ? null
            : () => _editFrame(page, (f) => f.copyWith(clearBaseColor: true)),
      ),
      if (layers.isNotEmpty) ...[
        _sectionTitle('طبقات التصميم (${layers.length}) — الأعلى أولاً'),
        for (var i = layers.length - 1; i >= 0; i--)
          _designLayerRow(i, layers[i], selected: layers[i].id == selected?.id),
      ],
      if (selected != null) ..._designLayerControls(page, selected),
    ];
  }

  Widget _designLayerRow(int index, PromoDesignLayer l,
      {required bool selected}) {
    final where = l.height >= 0.9
        ? 'صفحة كاملة'
        : l.y + l.height / 2 < 0.4
            ? 'أعلى الصفحة'
            : l.y + l.height / 2 > 0.6
                ? 'أسفل الصفحة'
                : 'منتصف الصفحة';
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: InkWell(
        key: Key('design-layer-row-$index'),
        borderRadius: BorderRadius.circular(8),
        onTap: () => _selectDesignLayer(selected ? null : l.id),
        child: Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: selected ? const Color(0xFFEFF6FF) : null,
            border: Border.all(
              color: selected ? _guideColor : context.palette.border,
              width: selected ? 2 : 1,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 56,
                height: 36,
                color: const Color(0xFFF1F5F9),
                child: Image.memory(l.bytes, fit: BoxFit.contain),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'تصميم ${index + 1} • $where'
                  '${l.locked ? ' • 🔒' : ''}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Icon(
                selected ? Icons.check_circle_rounded : Icons.open_with_rounded,
                size: 18,
                color: selected ? _guideColor : context.palette.muted,
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _designLayerControls(int page, PromoDesignLayer l) {
    void edit(PromoDesignLayer Function(PromoDesignLayer l) patch) =>
        _editDesignLayer(page, l.id, patch);
    final layers = _frameOf(page).designLayers;
    final index = layers.indexWhere((e) => e.id == l.id);
    return [
      const Divider(height: 18),
      const Text(
        'الصورة المحددة',
        style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
      ),
      const SizedBox(height: 6),
      Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final p in PromoLayerPreset.values)
            ActionChip(
              key: Key('design-preset-${p.name}'),
              visualDensity: VisualDensity.compact,
              label: Text(p.label, style: const TextStyle(fontSize: 11.5)),
              onPressed: () =>
                  edit((l) => promoApplyLayerPreset(l, p, _pageAspect)),
            ),
        ],
      ),
      SwitchListTile(
        key: const Key('design-lock-aspect'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: const Text('قفل النسبة (بدون مط)'),
        value: l.lockAspect,
        onChanged: (v) => edit((l) {
          if (!v || l.aspect <= 0) return l.copyWith(lockAspect: v);
          final natural = l.copyWith(
            lockAspect: true,
            height:
                PromoDesignLayer.naturalHeight(l.aspect, l.width, _pageAspect),
          );
          return l.keepInside ? promoFitLayerInPage(natural) : natural;
        }),
      ),
      SwitchListTile(
        key: const Key('design-keep-inside'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: const Text('تقييد داخل حدود الصفحة'),
        subtitle: const Text(
          'التحريك وتغيير الحجم لا يخرجان الصورة خارج الصفحة',
          style: TextStyle(fontSize: 11),
        ),
        value: l.keepInside,
        onChanged: (v) => edit((l) => l.copyWith(keepInside: v)),
      ),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: OutlinedButton.icon(
          key: const Key('design-fit-page'),
          onPressed: () => edit(promoFitLayerInPage),
          style: OutlinedButton.styleFrom(
            visualDensity: VisualDensity.compact,
          ),
          icon: const Icon(Icons.fit_screen_rounded, size: 16),
          label: const Text('ملاءمة داخل الصفحة'),
        ),
      ),
      _fitChips(
        l.fit,
        (fit) => edit((l) => l.copyWith(fit: fit)),
        prefix: 'design-fit',
      ),
      _frameSlider(
        key: const Key('design-opacity'),
        label: 'الشفافية',
        value: l.opacity,
        min: 0.05,
        max: 1,
        onPreview: (v) => _designDrag.value = l.copyWith(opacity: v),
        onCommit: (v) => _commitFrame(
          page,
          _frameOf(page).withLayer(l.copyWith(opacity: v)),
        ),
      ),
      SwitchListTile(
        key: const Key('design-locked'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: const Text('تثبيت الصورة (منع التحريك)'),
        value: l.locked,
        onChanged: (v) => edit((l) => l.copyWith(locked: v)),
      ),
      Wrap(
        spacing: 2,
        runSpacing: 2,
        children: [
          TextButton.icon(
            key: const Key('design-up'),
            onPressed: index < layers.length - 1
                ? () => _reorderDesignLayer(page, l.id, up: true)
                : null,
            icon: const Icon(Icons.flip_to_front_rounded, size: 16),
            label: const Text('للأعلى'),
          ),
          TextButton.icon(
            key: const Key('design-down'),
            onPressed: index > 0
                ? () => _reorderDesignLayer(page, l.id, up: false)
                : null,
            icon: const Icon(Icons.flip_to_back_rounded, size: 16),
            label: const Text('للأسفل'),
          ),
          TextButton.icon(
            key: const Key('design-duplicate'),
            onPressed: () => _duplicateDesignLayer(page, l.id),
            icon: const Icon(Icons.copy_rounded, size: 16),
            label: const Text('نسخ'),
          ),
          TextButton.icon(
            key: const Key('design-delete'),
            onPressed: () => _removeDesignLayer(page, l.id),
            style: TextButton.styleFrom(
              foregroundColor: const Color(0xFFDC2626),
            ),
            icon: const Icon(Icons.delete_outline_rounded, size: 16),
            label: const Text('حذف'),
          ),
          TextButton.icon(
            key: const Key('design-done'),
            onPressed: () => _selectDesignLayer(null),
            icon: const Icon(Icons.check_rounded, size: 16),
            label: const Text('تم'),
          ),
        ],
      ),
      const Divider(height: 18),
    ];
  }

  /// «موضع الكارت» in التحرير for the single selected card.
  List<Widget> _cardPositionTools() {
    final id = _movableCardId;
    if (id == null) return const [];
    final moved = _itemOverrides[id]?.hasCardOffset ?? false;
    return [
      Wrap(
        spacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Tooltip(
            message: 'اسحب مقبض ✥ أعلى الكارت لتحريكه بحرية، أو استخدم '
                'الأسهم (Shift = خطوة أكبر)',
            child: Padding(
              padding: EdgeInsetsDirectional.only(end: 4),
              child: Text(
                '✥ موضع الكارت:',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
              ),
            ),
          ),
          TextButton.icon(
            key: const Key('card-center-h'),
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            onPressed: () => _centerCardOnPage(id),
            icon: const Icon(Icons.align_horizontal_center_rounded, size: 16),
            label: const Text('توسيط أفقي بالصفحة'),
          ),
          TextButton.icon(
            key: const Key('card-reset-pos'),
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            onPressed: moved ? () => _resetCardOffset(id) : null,
            icon: const Icon(Icons.restart_alt_rounded, size: 16),
            label: const Text('إعادة ضبط موضع الكارت'),
          ),
        ],
      ),
    ];
  }
}
