import 'package:flutter/material.dart';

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
    this.inset = 5,
    this.minImageWidth = minWidth,
  });

  /// Oval emblem cropped from `logo.png` (transparent background).
  static const asset = 'assets/images/logo_watermark.png';

  /// Width / height of [asset].
  static const aspectRatio = 376 / 242;

  /// Below this image width no watermark is drawn.
  static const minWidth = 56.0;

  static const defaultOpacity = 0.26;
  static const defaultWidthFactor = 0.20;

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
      (imageWidth * widthFactor).clamp(12.0, 140.0).toDouble();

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
