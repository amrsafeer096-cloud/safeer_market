import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../../../core/routing/app_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/widgets/app_logo.dart';
import '../../../auth/presentation/providers/auth_providers.dart';
import '../../../home/presentation/providers/products_providers.dart';
import '../../../profile/domain/entities/user_role.dart';
import '../../../profile/presentation/providers/profile_providers.dart';

/// Premium Safeer Market splash — ribbons, logo sheen, then home reveal.
///
/// Timeline (~2.3s): ribbons + logo (0–0.9) → sheen + titles (0.8–1.5) →
/// hold while init finishes (1.6–2.3) then [exitTransition] into home.
class SplashScreen extends ConsumerStatefulWidget {
  const SplashScreen({super.key});

  /// Full brand beat before navigating away (tests pump this duration).
  static const duration = Duration(milliseconds: 2300);

  /// Home / auth reveal after the splash content holds.
  static const exitTransition = Duration(milliseconds: 400);

  /// Kept for older call sites; intro aligns with stage-1 logo reveal.
  static const introDuration = Duration(milliseconds: 900);

  static const _bgCenter = Color(0xFFFFFFFF);
  static const _bgEdge = Color(0xFFF3F6FA);
  static const _navy = Color(0xFF1B3664);
  static const _ribbonCyan = Color(0xFF00A8E8);
  static const _ribbonRoyal = Color(0xFF1D4ED8);

  @override
  ConsumerState<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends ConsumerState<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  late final Animation<double> _logoScale;
  late final Animation<double> _logoOpacity;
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

    // Stage 1: 0.0 – 0.9s  →  0.00 – 0.391 of master
    _ribbons = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.0, 0.42, curve: Curves.easeInOutCubic),
    );
    _logoOpacity = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.0, 0.35, curve: Curves.easeOut),
    );
    _logoScale = Tween<double>(begin: 0.78, end: 1.0).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.39, curve: Curves.easeOutBack),
      ),
    );

    // Stage 2: 0.8 – 1.5s  →  0.35 – 0.65
    _sheen = Tween<double>(begin: -0.35, end: 1.35).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.35, 0.65, curve: Curves.easeInOutCubic),
      ),
    );
    _titleOpacity = CurvedAnimation(
      parent: _controller,
      curve: const Interval(0.38, 0.62, curve: Curves.easeOut),
    );
    _titleSlide = Tween<Offset>(
      begin: const Offset(0, 0.22),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.38, 0.65, curve: Curves.easeOutCubic),
      ),
    );

    _controller.forward();
    _bootstrapAndLeave();
  }

  /// Warm auth / catalog in parallel with the animation, then leave.
  Future<void> _bootstrapAndLeave() async {
    final roleFuture = ref
        .read(userRoleProvider.future)
        .timeout(const Duration(seconds: 5))
        .then<UserRole?>((role) => role)
        .catchError((_) => null);

    // Touch session + kick product cache; failures never block the splash.
    ref.read(currentUserProvider);
    unawaitedSafe(ref.read(productsProvider.future));
    unawaitedSafe(ref.read(featuredProductsProvider.future));

    // Hold for the full brand beat (animation runs on [_controller]).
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
    final logoSize = (size.shortestSide * 0.34).clamp(112.0, 168.0);

    return Scaffold(
      backgroundColor: SplashScreen._bgCenter,
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment.center,
            radius: 1.05,
            colors: [
              SplashScreen._bgCenter,
              SplashScreen._bgEdge,
            ],
            stops: [0.35, 1.0],
          ),
        ),
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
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
                          scale: _logoScale.value,
                          child: _SheenLogo(
                            size: logoSize,
                            sheen: _sheen.value,
                          ),
                        ),
                      ),
                      SizedBox(height: logoSize * 0.18),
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
        Text(
          'سفير ماركت',
          textAlign: TextAlign.center,
          style: GoogleFonts.cairo(
            fontSize: 30,
            fontWeight: FontWeight.w900,
            height: 1.15,
            color: SplashScreen._navy,
            letterSpacing: 0.2,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'SAFEER MARKET',
          textAlign: TextAlign.center,
          style: GoogleFonts.cairo(
            fontSize: 13.5,
            fontWeight: FontWeight.w800,
            letterSpacing: 2.4,
            color: AppColors.secondary,
          ),
        ),
      ],
    );
  }
}

class _SheenLogo extends StatelessWidget {
  const _SheenLogo({
    required this.size,
    required this.sheen,
  });

  final double size;
  final double sheen;

  @override
  Widget build(BuildContext context) {
    final logo = Image.asset(
      'assets/images/logo_source.webp',
      width: size,
      height: size,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.high,
      errorBuilder: (_, __, ___) => AppLogo(size: size),
    );

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.22),
        boxShadow: [
          BoxShadow(
            color: SplashScreen._ribbonRoyal.withValues(alpha: 0.14),
            blurRadius: 28,
            spreadRadius: 2,
            offset: const Offset(0, 14),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Padding(
        padding: EdgeInsets.all(size * 0.04),
        child: ShaderMask(
          blendMode: BlendMode.srcATop,
          shaderCallback: (bounds) {
            return LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Colors.white.withValues(alpha: 0.0),
                Colors.white.withValues(alpha: 0.0),
                Colors.white.withValues(alpha: 0.65),
                Colors.white.withValues(alpha: 0.0),
                Colors.white.withValues(alpha: 0.0),
              ],
              stops: const [0.0, 0.38, 0.5, 0.62, 1.0],
              transform: _SlideGradientTransform(sheen),
            ).createShader(bounds);
          },
          child: logo,
        ),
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

/// Soft cyan / royal ribbons sweeping behind the logo.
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
      final steps = 48;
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
