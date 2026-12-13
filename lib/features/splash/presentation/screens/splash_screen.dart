import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../../../core/routing/app_router.dart';
import '../../../../core/widgets/app_logo.dart';
import '../../../auth/presentation/providers/auth_providers.dart';
import '../../../home/presentation/providers/products_providers.dart';
import '../../../profile/domain/entities/user_role.dart';
import '../../../profile/presentation/providers/profile_providers.dart';

/// Premium Safeer Market splash — blue ribbons + 3D gold medallion spin.
///
/// Timeline (~2.4s): ribbons + 360° logo spin (0–1.25) → titles (1.1–1.7) →
/// hold while init finishes then [exitTransition] into home.
class SplashScreen extends ConsumerStatefulWidget {
  const SplashScreen({super.key});

  static const duration = Duration(milliseconds: 2400);
  static const exitTransition = Duration(milliseconds: 400);
  static const introDuration = Duration(milliseconds: 1200);

  static const _bgCenter = Color(0xFFFAFBFD);
  static const _bgEdge = Color(0xFFEEF3F9);
  static const _navy = Color(0xFF1B3664);
  static const _ribbonCyan = Color(0xFF00A8E8);
  static const _ribbonRoyal = Color(0xFF1D4ED8);

  /// Metallic gold palette for the 3D emblem.
  static const _goldHighlight = Color(0xFFFFF3B0);
  static const _gold = Color(0xFFD4AF37);
  static const _goldDeep = Color(0xFF8C6209);

  @override
  ConsumerState<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends ConsumerState<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _logoOpacity;
  late final Animation<double> _logoSpin;
  late final Animation<double> _logoSettle;
  late final Animation<double> _ribbons;
  late final Animation<double> _sheen;
  late final Animation<double> _titleOpacity;
  late final Animation<Offset> _titleSlide;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: SplashScreen.duration,
    );

    _ribbons = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.0, 0.58, curve: Curves.easeInOutCubic),
    );
    _logoOpacity = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.0, 0.16, curve: Curves.easeOut),
    );
    _logoSpin = Tween<double>(begin: 0, end: 1).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.52, curve: Curves.easeInOutCubic),
      ),
    );
    _logoSettle = TweenSequence<double>([
      TweenSequenceItem(tween: Tween(begin: 0.9, end: 1.0), weight: 72),
      TweenSequenceItem(
        tween: Tween(begin: 1.0, end: 1.04)
            .chain(CurveTween(curve: Curves.easeOut)),
        weight: 14,
      ),
      TweenSequenceItem(
        tween: Tween(begin: 1.04, end: 1.0)
            .chain(CurveTween(curve: Curves.easeOutBack)),
        weight: 14,
      ),
    ]).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.62, curve: Curves.linear),
      ),
    );
    _sheen = Tween<double>(begin: -0.45, end: 1.45).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.3, 0.58, curve: Curves.easeInOutCubic),
      ),
    );
    _titleOpacity = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.5, 0.74, curve: Curves.easeOut),
    );
    _titleSlide = Tween<Offset>(
      begin: const Offset(0, 0.28),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.5, 0.76, curve: Curves.easeOutCubic),
      ),
    );

    _controller.forward();
    _bootstrapAndLeave();
  }

  Future<void> _bootstrapAndLeave() async {
    final roleFuture = ref
        .read(userRoleProvider.future)
        .timeout(const Duration(seconds: 5))
        .then<UserRole?>((role) => role)
        .catchError((_) => null);

    ref.read(currentUserProvider);
    unawaitedSafe(ref.read(productsProvider.future));
    unawaitedSafe(ref.read(featuredProductsProvider.future));

    await Future.wait<void>([
      Future<void>.delayed(SplashScreen.duration),
      roleFuture.then((_) {}),
    ]);

    final resolved = await roleFuture;
    if (!mounted) return;
    context.go(homeRouteFor(resolved));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final logoSize = (size.shortestSide * 0.36).clamp(120.0, 176.0);

    return Scaffold(
      backgroundColor: SplashScreen._bgCenter,
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment.center,
            radius: 1.08,
            colors: [SplashScreen._bgCenter, SplashScreen._bgEdge],
            stops: [0.32, 1.0],
          ),
        ),
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final angle = _logoSpin.value * math.pi * 2;
            return Stack(
              fit: StackFit.expand,
              children: [
                CustomPaint(
                  painter: _LightRibbonsPainter(
                    progress: _ribbons.value,
                    cyan: SplashScreen._ribbonCyan,
                    royal: SplashScreen._ribbonRoyal,
                  ),
                ),
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Opacity(
                        opacity: _logoOpacity.value.clamp(0.0, 1.0),
                        child: Transform.scale(
                          scale: _logoSettle.value,
                          child: Transform(
                            alignment: Alignment.center,
                            transform: Matrix4.identity()
                              ..setEntry(3, 2, 0.0018)
                              ..rotateY(angle),
                            child: _GoldMedallion(
                              size: logoSize,
                              angle: angle,
                              sheen: _sheen.value,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(height: logoSize * 0.2),
                      SlideTransition(
                        position: _titleSlide,
                        child: Opacity(
                          opacity: _titleOpacity.value.clamp(0.0, 1.0),
                          child: const _BrandTitles(),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

void unawaitedSafe(Future<dynamic> future) {
  future.then((_) {}, onError: (_) {});
}

class _BrandTitles extends StatelessWidget {
  const _BrandTitles();

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) {
            return const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                SplashScreen._navy,
                SplashScreen._navy,
                SplashScreen._goldDeep,
              ],
              stops: [0.0, 0.7, 1.0],
            ).createShader(bounds);
          },
          child: Text(
            'سفير ماركت',
            textAlign: TextAlign.center,
            style: GoogleFonts.cairo(
              fontSize: 32,
              fontWeight: FontWeight.w900,
              height: 1.15,
              color: Colors.white,
              letterSpacing: 0.2,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'SAFEER MARKET',
          textAlign: TextAlign.center,
          style: GoogleFonts.cairo(
            fontSize: 13.5,
            fontWeight: FontWeight.w800,
            letterSpacing: 2.6,
            color: SplashScreen._goldDeep,
          ),
        ),
      ],
    );
  }
}

/// Transparent oval Safeer emblem with extruded gold depth — no white card.
class _GoldMedallion extends StatelessWidget {
  const _GoldMedallion({
    required this.size,
    required this.angle,
    required this.sheen,
  });

  final double size;
  final double angle;
  final double sheen;

  static const _asset = 'assets/images/logo_transparent.png';

  /// Fake Z-extrusion: layers shift sideways with sin(angle).
  static const _depthLayers = 7;

  @override
  Widget build(BuildContext context) {
    final edge = math.sin(angle);

    Widget face({
      required ColorFilter? filter,
      required double opacity,
    }) {
      Widget child = Image.asset(
        _asset,
        width: size,
        height: size,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.high,
        errorBuilder: (_, __, ___) => AppLogo(size: size),
      );
      if (filter != null) {
        child = ColorFiltered(colorFilter: filter, child: child);
      }
      return Opacity(
        opacity: opacity,
        child: ClipOval(child: SizedBox.square(dimension: size, child: child)),
      );
    }

    // Gold grade: highlight → rich gold → bronze shadow.
    const goldFaceFilter = ColorFilter.matrix(<double>[
      0.92, 0.55, 0.08, 0, 36,
      0.62, 0.58, 0.05, 0, 22,
      0.10, 0.22, 0.12, 0, 2,
      0, 0, 0, 1, 0,
    ]);
    const antiqueFilter = ColorFilter.matrix(<double>[
      0.45, 0.28, 0.05, 0, 18,
      0.28, 0.30, 0.04, 0, 10,
      0.05, 0.10, 0.06, 0, 0,
      0, 0, 0, 1, 0,
    ]);

    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          // Extruded antique-gold rim layers (visible when turned sideways).
          for (var i = _depthLayers; i >= 1; i--)
            Transform.translate(
              offset: Offset(-edge * i * 1.35, i * 0.12),
              child: face(
                filter: antiqueFilter,
                opacity: 0.55 + (0.35 * (1 - i / _depthLayers)),
              ),
            ),
          // Beveled outer gold ring (thin oval stroke via soft glow — no cream disc).
          IgnorePointer(
            child: Container(
              width: size * 0.98,
              height: size * 0.98,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: SplashScreen._gold.withValues(alpha: 0.55),
                  width: 1.4,
                ),
                boxShadow: [
                  BoxShadow(
                    color: SplashScreen._goldDeep.withValues(alpha: 0.22),
                    blurRadius: 10,
                    spreadRadius: 0.5,
                  ),
                ],
              ),
            ),
          ),
          // Front metallic face.
          face(filter: goldFaceFilter, opacity: 1),
          // Specular glint sweep.
          ClipOval(
            child: SizedBox.square(
              dimension: size,
              child: ShaderMask(
                blendMode: BlendMode.softLight,
                shaderCallback: (bounds) {
                  return LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      SplashScreen._goldHighlight.withValues(alpha: 0),
                      SplashScreen._goldHighlight.withValues(alpha: 0),
                      SplashScreen._goldHighlight.withValues(alpha: 0.9),
                      SplashScreen._gold.withValues(alpha: 0.35),
                      SplashScreen._goldHighlight.withValues(alpha: 0),
                      SplashScreen._goldHighlight.withValues(alpha: 0),
                    ],
                    stops: const [0.0, 0.32, 0.46, 0.54, 0.68, 1.0],
                    transform: _SlideGradientTransform(sheen),
                  ).createShader(bounds);
                },
                child: Image.asset(
                  _asset,
                  width: size,
                  height: size,
                  fit: BoxFit.contain,
                  filterQuality: FilterQuality.high,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SlideGradientTransform extends GradientTransform {
  const _SlideGradientTransform(this.dx);
  final double dx;

  @override
  Matrix4? transform(Rect bounds, {TextDirection? textDirection}) {
    return Matrix4.translationValues(dx * bounds.width, 0, 0);
  }
}

class _LightRibbonsPainter extends CustomPainter {
  _LightRibbonsPainter({
    required this.progress,
    required this.cyan,
    required this.royal,
  });

  final double progress;
  final Color cyan;
  final Color royal;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0) return;
    final cx = size.width * 0.5;
    final cy = size.height * 0.46;
    final reach = progress.clamp(0.0, 1.0);

    void drawRibbon({
      required Color color,
      required double amp,
      required double phase,
      required double thickness,
      required double opacity,
      required bool flip,
    }) {
      final path = Path();
      final w = size.width * 1.15;
      final startX = cx - w * 0.5;
      const steps = 48;
      for (var i = 0; i <= steps; i++) {
        final t = i / steps;
        if (t > reach) break;
        final x = startX + w * t;
        final wave = math.sin((t * math.pi * 2) + phase) * amp;
        final y = cy + (flip ? -wave : wave) * (0.55 + 0.45 * reach);
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }

      final glow = Paint()
        ..color = color.withValues(alpha: opacity * 0.35 * reach)
        ..style = PaintingStyle.stroke
        ..strokeWidth = thickness * 2.6
        ..strokeCap = StrokeCap.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 16);

      final core = Paint()
        ..shader = ui.Gradient.linear(
          Offset(startX, cy),
          Offset(startX + w, cy),
          [
            color.withValues(alpha: 0),
            color.withValues(alpha: opacity * reach),
            color.withValues(alpha: 0),
          ],
          const [0.0, 0.5, 1.0],
        )
        ..style = PaintingStyle.stroke
        ..strokeWidth = thickness
        ..strokeCap = StrokeCap.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4);

      canvas.drawPath(path, glow);
      canvas.drawPath(path, core);
    }

    drawRibbon(
      color: cyan,
      amp: size.shortestSide * 0.09,
      phase: 0.2,
      thickness: 7,
      opacity: 0.55,
      flip: false,
    );
    drawRibbon(
      color: royal,
      amp: size.shortestSide * 0.07,
      phase: 1.7,
      thickness: 5.5,
      opacity: 0.42,
      flip: true,
    );
    drawRibbon(
      color: cyan,
      amp: size.shortestSide * 0.05,
      phase: 3.1,
      thickness: 3.5,
      opacity: 0.28,
      flip: false,
    );
  }

  @override
  bool shouldRepaint(covariant _LightRibbonsPainter oldDelegate) =>
      oldDelegate.progress != progress;
}
