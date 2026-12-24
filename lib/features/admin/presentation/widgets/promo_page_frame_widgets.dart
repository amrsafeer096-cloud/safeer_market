part of 'promotional_magazine_generator.dart';

BoxFit _frameBoxFit(PromoPageBgFit fit) => switch (fit) {
      PromoPageBgFit.cover => BoxFit.cover,
      PromoPageBgFit.contain => BoxFit.contain,
      PromoPageBgFit.fill => BoxFit.fill,
    };

const _guideColor = Color(0xFF2563EB);

/// Product area of a page with a company frame: cards live strictly inside
/// the safe rectangle (or its brand zones) and are clipped to it.
extension _FlyerPageFrame on _FlyerPage {
  Widget _framedContent(PromoPageFrame frame) {
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth;
        final h = box.maxHeight;
        if (!w.isFinite || !h.isFinite || w <= 0 || h <= 0) {
          return const SizedBox.shrink();
        }
        final safe = Rect.fromLTRB(
          w * frame.safeLeft,
          h * frame.safeTop,
          w * (1 - frame.safeRight),
          h * (1 - frame.safeBottom),
        );
        final body = frame.split == PromoZoneSplit.none
            ? _buildProductGrid()
            : _zonesBody(frame, safe.size);
        final live = frameEditing ? onFrameLive : null;
        return Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            Positioned.fromRect(
              key: const ValueKey('page-safe-area'),
              rect: safe,
              child: ClipRect(child: body),
            ),
            if (live != null && frame.showsGuides)
              Positioned.fill(
                child: _SafeAreaGuides(
                  frame: frame,
                  safe: safe,
                  size: Size(w, h),
                  onChanged: live,
                  onEnd: onFrameCommit,
                  onActive: onFrameDragActive,
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _zonesBody(PromoPageFrame frame, Size size) {
    final rects =
        promoZoneRects(frame.split, frame.ratios, size, frame.zoneGap);
    final byId = {for (final p in products) p.id: p};
    final buckets = frame.bucket([for (final p in products) p.id]);
    final live = frameEditing ? onFrameLive : null;
    return Stack(
      children: [
        for (var i = 0; i < rects.length; i++)
          Positioned.fromRect(
            key: ValueKey('brand-zone-$i'),
            rect: rects[i],
            child: _zoneBox(
              i,
              frame.zoneAt(i),
              [
                for (final id in buckets[i])
                  if (byId[id] case final p?) p,
              ],
            ),
          ),
        if (live != null)
          for (final d in promoZoneDividers(frame.split, frame.ratios, size))
            _ZoneDividerHandle(
              key: ValueKey('zone-divider-${d.ratio}-${d.horizontal}'),
              divider: d,
              share: frame.ratio(d.ratio),
              onDrag: (delta) => live(
                frame.copyWith(
                  ratios: promoDragRatio(
                    frame.split,
                    frame.ratios,
                    d,
                    delta,
                    d.horizontal ? size.height : size.width,
                  ),
                ),
              ),
              onEnd: onFrameCommit,
              onActive: onFrameDragActive,
            ),
      ],
    );
  }

  Widget _zoneBox(int index, PromoPageZone zone, List<Product> items) {
    final selected = frameEditing && selectedZone == index;
    final bg = zone.bgColor;
    final radius = BorderRadius.circular(zone.radius);
    final decoration = BoxDecoration(
      color: zone.bgColor2 == null ? bg : null,
      gradient: bg != null && zone.bgColor2 != null
          ? LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [bg, zone.bgColor2!],
            )
          : null,
      borderRadius: radius,
      border: zone.borderWidth > 0
          ? Border.all(
              color: zone.borderColor ?? effectivePrimary,
              width: zone.borderWidth,
            )
          : null,
    );
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown:
          onZoneSelect == null ? null : (_) => onZoneSelect!(index),
      child: LayoutBuilder(
        builder: (context, box) {
          final zw = box.maxWidth;
          final zh = box.maxHeight;
          if (!zw.isFinite || !zh.isFinite || zw <= 0 || zh <= 0) {
            return const SizedBox.shrink();
          }
          return DecoratedBox(
            decoration: decoration,
            child: ClipRRect(
              borderRadius: radius,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (zone.backgroundBytes != null)
                    Image.memory(
                      zone.backgroundBytes!,
                      fit: _frameBoxFit(zone.bgFit),
                      gaplessPlayback: true,
                      filterQuality: FilterQuality.high,
                    ),
                  Column(
                    children: [
                      if (zone.hasLogoStrip)
                        SizedBox(
                          height: zh * zone.logoHeight,
                          child: _zoneLogoStrip(zone),
                        ),
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            zw * zone.padSide,
                            zh * zone.padTop,
                            zw * zone.padSide,
                            zh * zone.padBottom,
                          ),
                          child: ClipRect(child: _zoneGrid(zone, items)),
                        ),
                      ),
                    ],
                  ),
                  if (frameEditing && items.isEmpty)
                    Center(
                      child: Text(
                        'المنطقة ${index + 1}\nأضف أصنافاً من «توزيع أصناف الصفحة على المناطق»',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Color(0xFF64748B),
                          fontWeight: FontWeight.w800,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  if (selected)
                    IgnorePointer(
                      child: CustomPaint(
                        key: ValueKey('brand-zone-selected-$index'),
                        painter: _DashedRectPainter(
                          color: effectiveAccent,
                          radius: zone.radius,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _zoneLogoStrip(PromoPageZone zone) {
    final title = zone.title.trim();
    final base = zone.bgColor;
    final dark = base != null && _isDarkCardBg(base);
    final align = switch (zone.logoAlign) {
      PromoZoneLogoAlign.start => AlignmentDirectional.centerStart,
      PromoZoneLogoAlign.center => AlignmentDirectional.center,
      PromoZoneLogoAlign.end => AlignmentDirectional.centerEnd,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: Align(
        alignment: align,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (zone.logoBytes != null)
              Flexible(
                child: Image.memory(
                  zone.logoBytes!,
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                  filterQuality: FilterQuality.high,
                ),
              ),
            if (zone.logoBytes != null && title.isNotEmpty)
              const SizedBox(width: 8),
            if (title.isNotEmpty)
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    title,
                    maxLines: 1,
                    style: TextStyle(
                      color: dark ? Colors.white : _titleNavy,
                      fontWeight: FontWeight.w900,
                      fontSize: 24,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Auto-fit grid of one zone: columns from its own size and card count
  /// (or the manual override), text and badges scaled to the cell.
  Widget _zoneGrid(PromoPageZone zone, List<Product> items) {
    if (items.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth;
        final h = box.maxHeight;
        if (!w.isFinite || !h.isFinite || w <= 0 || h <= 0) {
          return const SizedBox.shrink();
        }
        final gap = _gap.clamp(3.0, 10.0);
        final hero = zone.heroFirst && items.length > 2;
        final slots = items.length + (hero ? 1 : 0);
        final cols = zone.columns > 0
            ? zone.columns
            : promoAutoColumns(slots, w, h, gap: gap);
        final rows = <List<({Product product, int span})>>[];
        var row = <({Product product, int span})>[];
        var used = 0;
        for (var i = 0; i < items.length; i++) {
          final span = hero && i == 0 ? math.min(2, cols) : 1;
          if (used > 0 && used + span > cols) {
            rows.add(row);
            row = [];
            used = 0;
          }
          row.add((product: items[i], span: span));
          used += span;
          if (used >= cols) {
            rows.add(row);
            row = [];
            used = 0;
          }
        }
        if (row.isNotEmpty) rows.add(row);
        final cellW = (w - (cols - 1) * gap) / cols;
        final cellH = (h - (rows.length - 1) * gap) / rows.length;
        final textScale =
            math.min(cellH / 190, cellW / 150).clamp(0.62, 1.0).toDouble();
        final compact = cellH < 170 || cellW < 125;
        return Column(
          children: [
            for (var r = 0; r < rows.length; r++) ...[
              if (r > 0) SizedBox(height: gap),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var c = 0; c < rows[r].length; c++) ...[
                      if (c > 0) SizedBox(width: gap),
                      Expanded(
                        flex: rows[r][c].span,
                        child: _productCard(
                          rows[r][c].product,
                          compact: compact && rows[r][c].span == 1,
                          enlarged: rows[r][c].span > 1,
                          textScale: textScale,
                          surface: zone.surface,
                        ),
                      ),
                    ],
                    if (cols - rows[r].fold<int>(0, (s, e) => s + e.span) >
                        0) ...[
                      SizedBox(width: gap),
                      Expanded(
                        flex: cols -
                            rows[r].fold<int>(0, (s, e) => s + e.span),
                        child: const SizedBox.shrink(),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Non-printable safe-area bounds with drag handles (current page only).
class _SafeAreaGuides extends StatelessWidget {
  const _SafeAreaGuides({
    required this.frame,
    required this.safe,
    required this.size,
    required this.onChanged,
    this.onEnd,
    this.onActive,
  });

  final PromoPageFrame frame;
  final Rect safe;
  final Size size;
  final ValueChanged<PromoPageFrame> onChanged;
  final VoidCallback? onEnd;
  final ValueChanged<bool>? onActive;

  @override
  Widget build(BuildContext context) {
    final cx = safe.center.dx;
    final cy = safe.center.dy;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(painter: _SafeAreaPainter(safe)),
          ),
        ),
        Positioned(
          left: cx - 60,
          top: safe.top - 13,
          child: _GuideHandle(
            key: const Key('safe-guide-top'),
            label: '↑↓ حد علوي',
            vertical: true,
            onDelta: (d) =>
                onChanged(frame.copyWith(safeTop: frame.safeTop + d / size.height)),
            onEnd: onEnd,
            onActive: onActive,
          ),
        ),
        Positioned(
          left: cx - 60,
          top: safe.bottom - 13,
          child: _GuideHandle(
            key: const Key('safe-guide-bottom'),
            label: '↑↓ حد سفلي',
            vertical: true,
            onDelta: (d) => onChanged(
                frame.copyWith(safeBottom: frame.safeBottom - d / size.height)),
            onEnd: onEnd,
            onActive: onActive,
          ),
        ),
        Positioned(
          left: safe.left - 8,
          top: cy - 13,
          child: _GuideHandle(
            key: const Key('safe-guide-sides'),
            label: '←→ هوامش جانبية',
            vertical: false,
            onDelta: (d) {
              final side = frame.safeLeft + d / size.width;
              onChanged(frame.copyWith(safeLeft: side, safeRight: side));
            },
            onEnd: onEnd,
            onActive: onActive,
          ),
        ),
      ],
    );
  }
}

class _GuideHandle extends StatelessWidget {
  const _GuideHandle({
    super.key,
    required this.label,
    required this.vertical,
    required this.onDelta,
    this.onEnd,
    this.onActive,
  });

  final String label;
  final bool vertical;
  final ValueChanged<double> onDelta;
  final VoidCallback? onEnd;
  final ValueChanged<bool>? onActive;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: vertical
          ? SystemMouseCursors.resizeUpDown
          : SystemMouseCursors.resizeLeftRight,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (_) => onActive?.call(true),
        onPanUpdate: (d) => onDelta(vertical ? d.delta.dy : d.delta.dx),
        onPanEnd: (_) {
          onActive?.call(false);
          onEnd?.call();
        },
        onPanCancel: () => onActive?.call(false),
        child: Container(
          height: 26,
          constraints: const BoxConstraints(minWidth: 120),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _guideColor,
            borderRadius: BorderRadius.circular(999),
            boxShadow: const [
              BoxShadow(color: Color(0x33000000), blurRadius: 6),
            ],
          ),
          child: Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11.5,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ),
    );
  }
}

/// Draggable split between two brand zones (non-printable).
class _ZoneDividerHandle extends StatelessWidget {
  const _ZoneDividerHandle({
    super.key,
    required this.divider,
    required this.share,
    required this.onDrag,
    this.onEnd,
    this.onActive,
  });

  final PromoZoneDivider divider;
  final double share;
  final ValueChanged<double> onDrag;
  final VoidCallback? onEnd;
  final ValueChanged<bool>? onActive;

  @override
  Widget build(BuildContext context) {
    final d = divider;
    const thick = 18.0;
    final first = (share * 100).round();
    final label = d.horizontal
        ? '⇅ $first% / ${100 - first}%'
        : '⇆ $first% / ${100 - first}%';
    Widget drag(Widget child) => MouseRegion(
          cursor: d.horizontal
              ? SystemMouseCursors.resizeRow
              : SystemMouseCursors.resizeColumn,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (_) => onActive?.call(true),
            onPanUpdate: (u) =>
                onDrag(d.horizontal ? u.delta.dy : u.delta.dx),
            onPanEnd: (_) {
              onActive?.call(false);
              onEnd?.call();
            },
            onPanCancel: () => onActive?.call(false),
            child: child,
          ),
        );
    final line = drag(
      CustomPaint(
        painter: _DashedLinePainter(horizontal: d.horizontal),
        size: Size.infinite,
      ),
    );
    final pill = drag(
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(
          color: _guideColor,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
    return d.horizontal
        ? Positioned(
            left: d.start,
            width: d.end - d.start,
            top: d.position - thick / 2,
            height: thick,
            child: Stack(
              alignment: Alignment.center,
              children: [Positioned.fill(child: line), pill],
            ),
          )
        : Positioned(
            top: d.start,
            height: d.end - d.start,
            left: d.position - 45,
            width: 90,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Positioned(
                  top: 0,
                  bottom: 0,
                  left: 45 - thick / 2,
                  width: thick,
                  child: line,
                ),
                pill,
              ],
            ),
          );
  }
}

class _SafeAreaPainter extends CustomPainter {
  _SafeAreaPainter(this.safe);

  final Rect safe;

  @override
  void paint(Canvas canvas, Size size) {
    final shade = Paint()..color = const Color(0x1A2563EB);
    final outer = Path()..addRect(Offset.zero & size);
    final inner = Path()..addRect(safe);
    canvas.drawPath(
      Path.combine(PathOperation.difference, outer, inner),
      shade,
    );
    _dashedRect(canvas, safe, _guideColor, 0);
  }

  @override
  bool shouldRepaint(_SafeAreaPainter old) => old.safe != safe;
}

class _DashedRectPainter extends CustomPainter {
  _DashedRectPainter({required this.color, required this.radius});

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) =>
      _dashedRect(canvas, (Offset.zero & size).deflate(1.5), color, radius);

  @override
  bool shouldRepaint(_DashedRectPainter old) =>
      old.color != color || old.radius != radius;
}

class _DashedLinePainter extends CustomPainter {
  _DashedLinePainter({required this.horizontal});

  final bool horizontal;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = _guideColor
      ..strokeWidth = 2;
    final length = horizontal ? size.width : size.height;
    for (var t = 0.0; t < length; t += 12) {
      final end = math.min(t + 7, length);
      if (horizontal) {
        final y = size.height / 2;
        canvas.drawLine(Offset(t, y), Offset(end, y), paint);
      } else {
        final x = size.width / 2;
        canvas.drawLine(Offset(x, t), Offset(x, end), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedLinePainter old) => old.horizontal != horizontal;
}

void _dashedRect(Canvas canvas, Rect rect, Color color, double radius) {
  final paint = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2;
  final path = Path()
    ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
  for (final metric in path.computeMetrics()) {
    for (var d = 0.0; d < metric.length; d += 12) {
      canvas.drawPath(
        metric.extractPath(d, math.min(d + 7, metric.length)),
        paint,
      );
    }
  }
}
