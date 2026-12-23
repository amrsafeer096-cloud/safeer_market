part of 'promotional_magazine_generator.dart';

/// One card's cell rectangle in a bento grid (row / column in cells).
typedef _BentoSlot = ({String id, int row, int col, int w, int h});

/// First-fit packing of [items] (id, colSpan, rowSpan) into [cols] columns.
/// With [centerHero] the first item is pinned centred on the top rows.
({List<_BentoSlot> slots, int rows}) packBentoGrid(
  List<({String id, int w, int h})> items,
  int cols, {
  bool centerHero = false,
}) {
  final grid = <List<bool>>[];
  void ensureRows(int n) {
    while (grid.length < n) {
      grid.add(List<bool>.filled(cols, false));
    }
  }

  bool fits(int r, int c, int w, int h) {
    if (c + w > cols) return false;
    ensureRows(r + h);
    for (var y = r; y < r + h; y++) {
      for (var x = c; x < c + w; x++) {
        if (grid[y][x]) return false;
      }
    }
    return true;
  }

  void occupy(int r, int c, int w, int h) {
    ensureRows(r + h);
    for (var y = r; y < r + h; y++) {
      for (var x = c; x < c + w; x++) {
        grid[y][x] = true;
      }
    }
  }

  final slots = <_BentoSlot>[];
  var rows = 0;
  for (var i = 0; i < items.length; i++) {
    final item = items[i];
    final w = item.w.clamp(1, cols);
    final h = item.h.clamp(1, 6);
    var placed = false;
    if (i == 0 && centerHero) {
      final c = ((cols - w) / 2).floor().clamp(0, cols - w);
      occupy(0, c, w, h);
      slots.add((id: item.id, row: 0, col: c, w: w, h: h));
      placed = true;
    }
    for (var r = 0; !placed; r++) {
      for (var c = 0; c <= cols - w; c++) {
        if (fits(r, c, w, h)) {
          occupy(r, c, w, h);
          slots.add((id: item.id, row: r, col: c, w: w, h: h));
          placed = true;
          break;
        }
      }
    }
    final s = slots.last;
    if (s.row + s.h > rows) rows = s.row + s.h;
  }
  return (slots: slots, rows: rows);
}

/// Bento / freeform product area of a flyer page.
class _BentoGrid extends StatelessWidget {
  const _BentoGrid({
    required this.products,
    required this.cols,
    required this.centerHero,
    required this.freeform,
    required this.gap,
    required this.itemOverrides,
    required this.editable,
    required this.snap,
    required this.isSelected,
    required this.cardBuilder,
    this.onSwap,
    this.onSpan,
    this.onFreeMove,
    this.onGestureEnd,
  });

  final List<Product> products;
  final int cols;
  final bool centerHero;
  final bool freeform;
  final double gap;
  final Map<String, PromoItemOverride> itemOverrides;
  final bool editable;
  final bool snap;
  final bool Function(String id) isSelected;
  final Widget Function(Product product, {required bool large, required bool compact})
      cardBuilder;
  final void Function(String a, String b)? onSwap;
  final void Function(String id, int w, int h)? onSpan;

  /// Freeform: new rect as fractions of the grid area.
  final void Function(String id, Rect rect)? onFreeMove;
  final VoidCallback? onGestureEnd;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final height = constraints.maxHeight;
          if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
            return const SizedBox.shrink();
          }
          final packed = packBentoGrid(
            [
              for (final p in products)
                (
                  id: p.id,
                  w: itemOverrides[p.id]?.colSpan ??
                      (itemOverrides[p.id]?.hero == true ? 2 : 1),
                  h: itemOverrides[p.id]?.rowSpan ??
                      (itemOverrides[p.id]?.hero == true ? 2 : 1),
                ),
            ],
            cols,
            centerHero: centerHero,
          );
          final hint = cols <= 2 ? 3 : cols;
          final rows = math.max(packed.rows, hint);
          final cw = (width - gap * (cols - 1)) / cols;
          final ch = (height - gap * (rows - 1)) / rows;
          final byId = {for (final p in products) p.id: p};
          return Stack(
            clipBehavior: Clip.none,
            children: [
              for (final slot in packed.slots)
                if (byId[slot.id] case final product?)
                  _cell(
                    product,
                    slot,
                    gridRect(slot, width, cw, ch),
                    width,
                    height,
                    cw,
                    ch,
                  ),
            ],
          );
        },
      ),
    );
  }

  /// Slot rectangle in RTL (column 0 on the right).
  Rect gridRect(_BentoSlot slot, double width, double cw, double ch) {
    final w = slot.w * cw + (slot.w - 1) * gap;
    final h = slot.h * ch + (slot.h - 1) * gap;
    final left = width - (slot.col * (cw + gap)) - w;
    final top = slot.row * (ch + gap);
    return Rect.fromLTWH(left, top, w, h);
  }

  Widget _cell(
    Product product,
    _BentoSlot slot,
    Rect gridBox,
    double width,
    double height,
    double cw,
    double ch,
  ) {
    final o = itemOverrides[product.id];
    var rect = gridBox;
    if (freeform && o != null && o.hasFreePlacement) {
      rect = Rect.fromLTWH(
        o.freeX! * width,
        o.freeY! * height,
        o.freeW! * width,
        o.freeH! * height,
      );
    }
    final selected = editable && isSelected(product.id);
    Widget card = cardBuilder(
      product,
      large: slot.w > 1 || slot.h > 1 || (freeform && rect.width > cw * 1.5),
      compact: cols >= 4 && slot.w == 1,
    );

    if (editable && freeform) {
      Rect fractions(Rect r) => Rect.fromLTWH(
            r.left / width,
            r.top / height,
            r.width / width,
            r.height / height,
          );
      card = Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.deferToChild,
              onPanUpdate: (d) => onFreeMove?.call(
                product.id,
                fractions(rect.shift(d.delta)),
              ),
              onPanEnd: (_) {
                if (snap) {
                  const step = 8.0;
                  double s(double v) => (v / step).roundToDouble() * step;
                  onFreeMove?.call(
                    product.id,
                    fractions(Rect.fromLTWH(
                      s(rect.left),
                      s(rect.top),
                      s(rect.width),
                      s(rect.height),
                    )),
                  );
                }
                onGestureEnd?.call();
              },
              child: card,
            ),
          ),
          if (selected)
            Positioned(
              left: -7,
              bottom: -7,
              child: _CornerDragHandle(
                onDrag: (delta) {
                  final next = Rect.fromLTRB(
                    rect.left + delta.dx,
                    rect.top,
                    rect.right,
                    rect.bottom + delta.dy,
                  );
                  if (next.width < 60 || next.height < 70) return;
                  onFreeMove?.call(product.id, fractions(next));
                },
                onEnd: (_) => onGestureEnd?.call(),
              ),
            ),
        ],
      );
    } else if (editable) {
      if (!selected && onSwap != null) {
        card = Draggable<String>(
          data: '$_cardDragPrefix${product.id}',
          dragAnchorStrategy: pointerDragAnchorStrategy,
          feedback: Material(
            color: Colors.transparent,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: const Color(0xFF2563EB),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                product.name,
                maxLines: 1,
                textDirection: TextDirection.rtl,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                  fontSize: 12,
                ),
              ),
            ),
          ),
          childWhenDragging: Opacity(opacity: 0.35, child: card),
          child: card,
        );
      }
      if (onSwap != null) {
        final inner = card;
        card = DragTarget<String>(
          onWillAcceptWithDetails: (d) =>
              d.data.startsWith(_cardDragPrefix) &&
              d.data.substring(_cardDragPrefix.length) != product.id,
          onAcceptWithDetails: (d) => onSwap!(
            d.data.substring(_cardDragPrefix.length),
            product.id,
          ),
          builder: (context, candidates, _) => candidates.isEmpty
              ? inner
              : DecoratedBox(
                  position: DecorationPosition.foreground,
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: const Color(0xFFF59E0B),
                      width: 3,
                    ),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: inner,
                ),
        );
      }
      if (selected && onSpan != null) {
        card = Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(child: card),
            Positioned(
              left: -7,
              bottom: -7,
              child: _CornerDragHandle(
                label: (total) {
                  final dw = (-total.dx / (cw + gap)).round();
                  final dh = (total.dy / (ch + gap)).round();
                  final w = (slot.w + dw).clamp(1, cols);
                  final h = (slot.h + dh).clamp(1, 4);
                  return '$w×$h';
                },
                onEnd: (total) {
                  final dw = (-total.dx / (cw + gap)).round();
                  final dh = (total.dy / (ch + gap)).round();
                  if (dw == 0 && dh == 0) return;
                  onSpan!(
                    product.id,
                    (slot.w + dw).clamp(1, cols),
                    (slot.h + dh).clamp(1, 4),
                  );
                },
              ),
            ),
          ],
        );
      }
    }
    return Positioned.fromRect(rect: rect, child: card);
  }
}

/// Bottom-left corner grip (RTL end corner). Reports live deltas and the
/// total drag on release; [label] shows a live hint such as «2×1».
class _CornerDragHandle extends StatefulWidget {
  const _CornerDragHandle({this.onDrag, required this.onEnd, this.label});

  final ValueChanged<Offset>? onDrag;
  final ValueChanged<Offset> onEnd;
  final String Function(Offset total)? label;

  @override
  State<_CornerDragHandle> createState() => _CornerDragHandleState();
}

class _CornerDragHandleState extends State<_CornerDragHandle> {
  Offset _total = Offset.zero;
  var _dragging = false;

  @override
  Widget build(BuildContext context) {
    final hint = _dragging ? widget.label?.call(_total) : null;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeUpRightDownLeft,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (_) => setState(() {
          _total = Offset.zero;
          _dragging = true;
        }),
        onPanUpdate: (d) {
          widget.onDrag?.call(d.delta);
          setState(() => _total += d.delta);
        },
        onPanEnd: (_) {
          final total = _total;
          setState(() {
            _dragging = false;
            _total = Offset.zero;
          });
          widget.onEnd(total);
        },
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                color: Colors.white,
                border: Border.all(color: const Color(0xFF2563EB), width: 2.5),
                borderRadius: BorderRadius.circular(4),
              ),
              child: const Icon(
                Icons.open_in_full_rounded,
                size: 11,
                color: Color(0xFF2563EB),
              ),
            ),
            if (hint != null)
              Container(
                margin: const EdgeInsets.only(left: 4),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFF2563EB),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  hint,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    fontSize: 12,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
