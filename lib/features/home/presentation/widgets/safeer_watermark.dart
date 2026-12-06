import 'package:flutter/material.dart';

/// A product photo shown full-size on pure white, with the faded Safeer
/// Market mark laid over its top-right corner.
///
/// [child] fills the whole box (no inset, so the product is never shrunk);
/// the mark floats on top of it and never takes taps. Boxes narrower than
/// [SafeerWatermark.minWidth] (thumbnails) get [child] unchanged. Set
/// [showMark] to false when the picture already has the mark baked in.
class SafeerWatermarkFrame extends StatelessWidget {
  const SafeerWatermarkFrame({
    super.key,
    required this.child,
    this.alignment = Alignment.topRight,
    this.inset = SafeerWatermark.frameInset,
    this.showMark = true,
  });

  final Widget child;
  final Alignment alignment;
  final double inset;
  final bool showMark;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        if (!width.isFinite || width < SafeerWatermark.minWidth) return child;
        return Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Color(0xFFFFFFFF)),
            child,
            if (showMark) SafeerWatermark(alignment: alignment, inset: inset),
          ],
        );
      },
    );
  }
}
/// Faint Safeer Market oval logo laid over a product photo.
///
/// Put it in a [Stack] that is as big as the photo (e.g. inside
/// `Positioned.fill`). It sizes itself from the space it gets, never takes
/// taps ([IgnorePointer]) and draws nothing on thumbnails narrower than
/// [minImageWidth], so small list icons stay clean.
class SafeerWatermark extends StatelessWidget {
  const SafeerWatermark({
    super.key,
    this.alignment = Alignment.topRight,
    this.opacity = defaultOpacity,
    this.widthFactor = defaultWidthFactor,
    this.inset = frameInset,
    this.minImageWidth = minWidth,
  });

  /// Default gap between the logo and the corner.
  static const frameInset = 6.0;

  /// Oval emblem cropped from `logo.png` (transparent background).
  static const asset = 'assets/images/logo_watermark.png';

  /// Width / height of [asset].
  static const aspectRatio = 376 / 242;

  /// Below this image width no watermark is drawn.
  static const minWidth = 56.0;

  static const defaultOpacity = 0.32;
  static const defaultWidthFactor = 0.28;

  /// Corner of the photo the mark sits in (physical, not RTL-mirrored).
  final Alignment alignment;
  final double opacity;

  /// Logo width as a fraction of the image width.
  final double widthFactor;

  /// Gap between the logo and the corner.
  final double inset;
  final double minImageWidth;

  /// Logo width for an image [imageWidth] wide.
  static double markWidthFor(double imageWidth, double widthFactor) =>
      (imageWidth * widthFactor).clamp(12.0, 260.0).toDouble();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        if (!width.isFinite || width < minImageWidth) {
          return const SizedBox.shrink();
        }
        return IgnorePointer(
          child: ExcludeSemantics(
            child: Align(
              alignment: alignment,
              child: Padding(
                padding: EdgeInsets.all(inset),
                child: Opacity(
                  opacity: opacity,
                  child: Image.asset(
                    asset,
                    width: markWidthFor(width, widthFactor),
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.medium,
                    gaplessPlayback: true,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
