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

/// Premium Safeer Market splash — blue ribbons + authentic red/blue logo spin.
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

  /// Title accent + medallion rim (silver / Safeer navy — not gold tint).
  static const _goldDeep = Color(0xFF8C6209);
  static const _rimNavy = Color(0xFF0D2B52);
  static const _rimSilver = Color(0xFFE2E8F0);
  static const _ivory = Color(0xFFFFFDF8);

  /// True horizontal oval proportions of the Safeer emblem.
  static const medallionAspect = 1.65;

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
    final logoW = (size.shortestSide * 0.52).clamp(180.0, 248.0);
    final logoH = logoW / SplashScreen.medallionAspect;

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
                              ..setEntry(3, 2, 0.0016)
                              ..rotateY(angle),
                            child: _GoldMedallion(
                              width: logoW,
                              height: logoH,
                              angle: angle,
                              sheen: _sheen.value,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(height: logoH * 0.28),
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

/// Solid opaque horizontal-oval medallion with authentic Safeer logo colors.
///
/// Stack: navy depth rim → solid white/ivory plate → original logo → sheen.
/// Back-face flip keeps `safeer` readable L→R.
class _GoldMedallion extends StatelessWidget {
  const _GoldMedallion({
    required this.width,
    required this.height,
    required this.angle,
    required this.sheen,
  });

  final double width;
  final double height;
  final double angle;
  final double sheen;

  static const _asset = 'assets/images/logo_transparent.png';
  static const _depthLayers = 6;

  @override
  Widget build(BuildContext context) {
    final edge = math.sin(angle);
    final facingBack = math.cos(angle) < 0;
    final logoPad = EdgeInsets.symmetric(
      horizontal: width * 0.08,
      vertical: height * 0.12,
    );

    Widget logoArt({required double opacity}) {
      Widget child = Padding(
        padding: logoPad,
        child: Image.asset(
          _asset,
          width: width,
          height: height,
          fit: BoxFit.contain,
          alignment: Alignment.center,
          filterQuality: FilterQuality.high,
          errorBuilder: (_, __, ___) =>
              AppLogo(size: math.min(width, height) * 0.7),
        ),
      );
      // Keep lettering forward when the back of the medallion faces camera.
      if (facingBack) {
        child = Transform(
          alignment: Alignment.center,
          transform: Matrix4.rotationY(math.pi),
          child: child,
        );
      }
      return Opacity(
        opacity: opacity,
        child: ClipOval(
          child: SizedBox(width: width, height: height, child: child),
        ),
      );
    }

    Widget solidPlate({
      required Color color,
      required double opacity,
    }) {
      return Opacity(
        opacity: opacity,
        child: ClipOval(
          child: Container(
            width: width,
            height: height,
            color: color,
          ),
        ),
      );
    }

    return SizedBox(
      width: width,
      height: height,
      child: Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          // Soft ambient drop shadow under the oval.
          IgnorePointer(
            child: Transform.translate(
              offset: const Offset(0, 10),
              child: ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 10),
                child: Opacity(
                  opacity: 0.28,
                  child: ClipOval(
                    child: Container(
                      width: width * 0.92,
                      height: height * 0.55,
                      color: SplashScreen._rimNavy,
                    ),
                  ),
                ),
              ),
            ),
          ),
          // Extruded navy rim (solid edge when sideways).
          for (var i = _depthLayers; i >= 1; i--)
            Transform.translate(
              offset: Offset(-edge * i * 1.55, i * 0.1),
              child: solidPlate(
                color: SplashScreen._rimNavy,
                opacity: 0.45 + (0.4 * (1 - i / _depthLayers)),
              ),
            ),
          // Solid white / ivory face — waves never show through.
          ClipOval(
            child: Container(
              width: width,
              height: height,
              color: SplashScreen._ivory,
            ),
          ),
          // Subtle silver / navy outer ring.
          IgnorePointer(
            child: CustomPaint(
              size: Size(width, height),
              painter: const _MedallionRimPainter(),
            ),
          ),
          // Depth echo of the emblem (untinted original colors).
          for (var i = 2; i >= 1; i--)
            Transform.translate(
              offset: Offset(-edge * i * 0.9, 0),
              child: logoArt(opacity: 0.28 + 0.18 * (1 - i / 2)),
            ),
          // Authentic Safeer logo — original red / blue, no gold tint.
          logoArt(opacity: 1),
          // Soft silver-white specular band (no gold recolor).
          IgnorePointer(
            child: ClipOval(
              child: SizedBox(
                width: width,
                height: height,
                child: Transform.translate(
                  offset: Offset((sheen - 0.5) * width * 1.2, 0),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [
                          Colors.transparent,
                          SplashScreen._rimSilver.withValues(alpha: 0.0),
                          Colors.white.withValues(alpha: 0.5),
                          SplashScreen._rimSilver.withValues(alpha: 0.35),
                          Colors.transparent,
                        ],
                        stops: const [0.0, 0.38, 0.48, 0.56, 1.0],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MedallionRimPainter extends CustomPainter {
  const _MedallionRimPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final inset = Rect.fromLTWH(1.5, 1.5, size.width - 3, size.height - 3);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.0
      ..shader = ui.Gradient.linear(
        const Offset(0, 0),
        Offset(size.width, size.height),
        const [
          SplashScreen._rimSilver,
          Colors.white,
          SplashScreen._rimNavy,
          SplashScreen._rimSilver,
          Colors.white,
        ],
        const [0.0, 0.28, 0.5, 0.72, 1.0],
      );
    canvas.drawOval(inset, paint);

    final inner = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0
      ..color = SplashScreen._rimSilver.withValues(alpha: 0.85);
    canvas.drawOval(inset.deflate(2.4), inner);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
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
