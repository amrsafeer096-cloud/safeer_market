import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Whole-screen zoom of the preparer's order page (Talabat / Instashop
/// style): the image, name, barcode, unit and quantity all scale together.
///
/// Pinch on touch screens, `−` / `100%` / `+` in the header for one-handed
/// and mouse use. Normal scrolling is untouched at 100 %.
class PreparerZoomController extends ChangeNotifier {
  PreparerZoomController(this.vsync) {
    transformation.addListener(_onTransform);
    _animation = AnimationController(
      vsync: vsync,
      duration: const Duration(milliseconds: 180),
    )
      ..addListener(_onAnimationTick)
      ..addStatusListener((status) {
        // Lets the page settle its bottom room once the glide ends.
        if (!_disposed && !_animation.isAnimating) notifyListeners();
      });
  }

  final TickerProvider vsync;

  /// What the [InteractiveViewer] drives.
  final transformation = TransformationController();

  static const minScale = 1.0;

  /// Pinch limit (500 %).
  static const maxScale = 5.0;

  /// Largest zoom the `+` button steps to (also 500 %).
  static const maxButtonScale = 5.0;

  /// Below this the buttons step by 25 %, above it by 50 %.
  static const fineStepLimit = 2.0;
  static const step = 0.25;

  /// Panning is only worth enabling past this (keeps 100 % scroll-only).
  static const zoomedThreshold = 1.02;

  late final AnimationController _animation;
  Matrix4? _from;
  Matrix4? _to;
  Size viewportSize = Size.zero;
  var _disposed = false;

  bool get isAnimating => _animation.isAnimating;

  double get scale => transformation.value.getMaxScaleOnAxis();
  bool get isZoomed => scale > zoomedThreshold;
  bool get canZoomIn => scale < maxButtonScale - 0.001;
  bool get canZoomOut => scale > minScale + 0.001;

  /// «100%» label.
  String get percentLabel => '${(scale * 100).round()}%';

  void _onTransform() {
    if (!_disposed) notifyListeners();
  }

  void zoomIn() {
    final s = scale;
    _zoomTo(s < fineStepLimit - 0.001
        ? math.min(fineStepLimit, ((s * 4 + 1e-4).floor() + 1) / 4)
        : ((s * 2 + 1e-4).floor() + 1) / 2);
  }

  void zoomOut() {
    final s = scale;
    _zoomTo(s > fineStepLimit + 0.001
        ? math.max(fineStepLimit, ((s * 2 - 1e-4).ceil() - 1) / 2)
        : ((s * 4 - 1e-4).ceil() - 1) / 4);
  }

  /// Back to 100 %.
  void reset({bool animate = true}) {
    if (!animate) {
      _animation.stop();
      transformation.value = Matrix4.identity();
      return;
    }
    _animateTo(Matrix4.identity());
  }

  /// A matrix for [target] zoom that keeps the page's top edge in place and
  /// the horizontal centre of the view fixed. Vertical movement is left to
  /// the page's own scrolling.
  Matrix4 matrixFor(double target) {
    final s = target.clamp(minScale, maxScale).toDouble();
    final width = viewportSize.width;
    final tx = _clampTx(width * (1 - s) / 2, s);
    return _matrix(s, tx);
  }

  double _clampTx(double tx, double s) {
    final min = viewportSize.width * (1 - s);
    return tx.clamp(math.min(min, 0), 0).toDouble();
  }

  void _zoomTo(double target) {
    final s = target.clamp(minScale, maxButtonScale).toDouble();
    if (s <= minScale) {
      reset();
    } else {
      _animateTo(matrixFor(s));
    }
  }

  /// After a pinch / drag: pin the page back to its top edge (vertical
  /// position belongs to the scroll view) and keep it inside the view.
  void settle() {
    final s = scale;
    if (s <= zoomedThreshold) {
      // Snap a near-miss back to exactly 100 %.
      if (s != minScale) reset();
      return;
    }
    final m = transformation.value;
    final tx = _clampTx(m.getTranslation().x, s);
    final ty = m.getTranslation().y;
    if (ty.abs() < 0.5 && (tx - m.getTranslation().x).abs() < 0.5) return;
    _animateTo(_matrix(s, tx));
  }

  /// Uniform scale [s] with the page pinned to the top and shifted [tx].
  static Matrix4 _matrix(double s, double tx) =>
      Matrix4.diagonal3Values(s, s, 1)..setTranslationRaw(tx, 0, 0);

  void _animateTo(Matrix4 target) {
    if (_disposed) return;
    _from = transformation.value.clone();
    _to = target;
    _animation
      ..stop()
      ..value = 0
      ..forward();
  }

  void _onAnimationTick() {
    final from = _from;
    final to = _to;
    if (from == null || to == null || _disposed) return;
    final t = Curves.easeOutCubic.transform(_animation.value);
    final a = from.storage;
    final b = to.storage;
    final out = Matrix4.zero();
    for (var i = 0; i < 16; i++) {
      out.storage[i] = a[i] + (b[i] - a[i]) * t;
    }
    transformation.value = out;
  }

  @override
  void dispose() {
    _disposed = true;
    _animation.dispose();
    transformation
      ..removeListener(_onTransform)
      ..dispose();
    super.dispose();
  }
}

/// The zoom controller of the preparer page that is on screen (null when
/// none is), so the header's `− 100% +` bar can drive it.
final preparerZoomProvider =
    StateProvider<PreparerZoomController?>((ref) => null);

/// Wraps the order page in an [InteractiveViewer].
///
/// [builder] builds the page's scrollable content; it receives the extra
/// bottom padding to add, so that with the page enlarged the last rows can
/// still be scrolled up into view. Give it a `ValueKey(orderId)`: switching
/// orders then disposes this zoom and starts the next one at 100 %.
class PreparerZoomable extends ConsumerStatefulWidget {
  const PreparerZoomable({super.key, required this.builder});

  /// Build the scrollable page. Give its scroll view the [ScrollPhysics]
  /// passed in: they freeze scrolling the instant a second finger lands, so
  /// the pinch wins the gesture arena on the very first try.
  final Widget Function(
    BuildContext context,
    double extraBottom,
    ScrollPhysics physics,
  ) builder;

  @override
  ConsumerState<PreparerZoomable> createState() => _PreparerZoomableState();
}

class _PreparerZoomableState extends ConsumerState<PreparerZoomable>
    with SingleTickerProviderStateMixin {
  late final PreparerZoomController _zoom;
  late final StateController<PreparerZoomController?> _registry;
  var _zoomed = false;
  var _extraBottom = 0.0;

  /// Fingers currently on the screen (by pointer id, so a lost event can't
  /// skew a counter).
  final _pointers = <int>{};
  int get _activePointers => _pointers.length;
  var _pinchLock = false;

  void _pointerDown(PointerDownEvent e) {
    _pointers.add(e.pointer);
    _syncPinchLock();
  }

  void _pointerEnd(PointerEvent e) {
    _pointers.remove(e.pointer);
    _syncPinchLock();
  }

  /// Two fingers down → the list stops competing for the drag at once.
  void _syncPinchLock() {
    final lock = _activePointers >= 2;
    if (lock != _pinchLock && mounted) setState(() => _pinchLock = lock);
  }

  static const _scrollPhysics =
      ClampingScrollPhysics(parent: AlwaysScrollableScrollPhysics());

  @override
  void initState() {
    super.initState();
    _zoom = PreparerZoomController(this);
    _zoom.addListener(_onZoomChanged);
    // Provider state can't change while the tree is building.
    _registry = ref.read(preparerZoomProvider.notifier);
    Future.microtask(() {
      if (mounted && _registry.mounted) _registry.state = _zoom;
    });
  }

  void _onZoomChanged() {
    final zoomed = _zoom.isZoomed;
    final extra = _extraBottomFor(_zoom.scale);
    // Rebuild the page only when panning flips on/off or, once the gesture
    // has settled, the room under the last row changes.
    final settled = !_gestureActive && !_zoom.isAnimating;
    if (zoomed != _zoomed || (settled && extra != _extraBottom)) {
      setState(() {
        _zoomed = zoomed;
        _extraBottom = extra;
      });
    }
  }

  var _gestureActive = false;

  double _extraBottomFor(double scale) {
    final height = _zoom.viewportSize.height;
    if (scale <= PreparerZoomController.zoomedThreshold || height <= 0) {
      return 0;
    }
    return (height * (1 - 1 / scale)).roundToDouble();
  }

  @override
  void dispose() {
    // Release the header bar first (only if it is still pointing at us),
    // then the controller.
    final registry = _registry;
    final zoom = _zoom;
    Future.microtask(() {
      // The whole app (and its container) may already be gone.
      if (registry.mounted && identical(registry.state, zoom)) {
        registry.state = null;
      }
    });
    zoom
      ..removeListener(_onZoomChanged)
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _zoom.viewportSize = constraints.biggest;
        // Counts fingers from anywhere on the screen (opaque to nothing: it
        // only observes).
        return Listener(
          key: const Key('preparer-zoom-pointers'),
          behavior: HitTestBehavior.translucent,
          onPointerDown: _pointerDown,
          onPointerUp: _pointerEnd,
          onPointerCancel: _pointerEnd,
          child: _viewer(context),
        );
      },
    );
  }

  Widget _viewer(BuildContext context) {
    return Builder(
      builder: (context) {
        return InteractiveViewer(
          key: const Key('preparer-zoom-viewer'),
          transformationController: _zoom.transformation,
          minScale: PreparerZoomController.minScale,
          maxScale: PreparerZoomController.maxScale,
          scaleEnabled: true,
          // Free panning only while enlarged: at 100 % the page just scrolls.
          panEnabled: _zoomed,
          // Up/down is the page's own scrolling; zoomed, the view only
          // slides sideways.
          panAxis: PanAxis.horizontal,
          boundaryMargin: EdgeInsets.zero,
          onInteractionStart: (_) => _gestureActive = true,
          onInteractionEnd: (_) {
            _gestureActive = false;
            _zoom.settle();
            _onZoomChanged();
          },
          // The mouse wheel must scroll the page, not zoom it: take the
          // wheel event first when the page can't use it (list at its end),
          // so the viewer's own wheel-zoom never fires. Zoom stays on pinch
          // and the header buttons.
          child: Listener(
            onPointerSignal: (event) {
              if (event is PointerScrollEvent) {
                GestureBinding.instance.pointerSignalResolver
                    .register(event, (_) {});
              }
            },
            child: widget.builder(
              context,
              _extraBottom,
              _pinchLock
                  ? const NeverScrollableScrollPhysics()
                  : _scrollPhysics,
            ),
          ),
        );
      },
    );
  }
}

/// The header's compact `−  100%  +` bar. Shows nothing while no preparer
/// order page is open.
class PreparerZoomBar extends ConsumerWidget {
  const PreparerZoomBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zoom = ref.watch(preparerZoomProvider);
    if (zoom == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: zoom,
      builder: (context, _) {
        final zoomed = zoom.isZoomed;
        return Directionality(
          textDirection: TextDirection.ltr,
          child: Container(
            key: const Key('preparer-zoom-bar'),
            margin: EdgeInsets.symmetric(
              horizontal: MediaQuery.sizeOf(context).width < 420 ? 1 : 4,
            ),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(99),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _ZoomButton(
                  key: const Key('prep-zoom-out'),
                  icon: Icons.remove_rounded,
                  tooltip: 'تصغير',
                  onPressed: zoom.canZoomOut ? zoom.zoomOut : null,
                ),
                Tooltip(
                  message: 'العودة إلى 100%',
                  child: InkWell(
                    key: const Key('prep-zoom-reset'),
                    borderRadius: BorderRadius.circular(99),
                    onTap: zoomed ? zoom.reset : null,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 6,
                      ),
                      child: Text(
                        zoom.percentLabel,
                        key: const Key('prep-zoom-label'),
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w900,
                          decoration: zoomed ? TextDecoration.underline : null,
                          decorationColor: Colors.white70,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                ),
                _ZoomButton(
                  key: const Key('prep-zoom-in'),
                  icon: Icons.add_rounded,
                  tooltip: 'تكبير',
                  onPressed: zoom.canZoomIn ? zoom.zoomIn : null,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ZoomButton extends StatelessWidget {
  const _ZoomButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        minimumSize: const Size(34, 34),
        fixedSize: const Size(34, 34),
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
      ),
      constraints: const BoxConstraints.tightFor(width: 34, height: 34),
      iconSize: 20,
      color: Colors.white,
      disabledColor: Colors.white38,
      icon: Icon(icon),
    );
  }
}
