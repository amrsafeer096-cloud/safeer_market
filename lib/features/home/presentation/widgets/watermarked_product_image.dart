import 'package:flutter/material.dart';

import 'product_image.dart';

/// A [ProductImage] in a pure-white frame with the Safeer Market logo
/// floating in the top-right corner above the photo (see
/// `SafeerWatermarkFrame`). Placeholders and images narrower than 56 px stay
/// clean.
class WatermarkedProductImage extends StatelessWidget {
  const WatermarkedProductImage({
    super.key,
    this.imageUrl,
    this.iconSize = 40,
    this.fit = BoxFit.contain,
    this.padding = EdgeInsets.zero,
    this.placeholderBackground = false,
    this.onLoadFailed,
    this.watermarkAlignment = Alignment.topRight,
  });

  final String? imageUrl;
  final double iconSize;
  final BoxFit fit;
  final EdgeInsetsGeometry padding;
  final bool placeholderBackground;
  final ValueChanged<String>? onLoadFailed;
  final Alignment watermarkAlignment;

  @override
  Widget build(BuildContext context) {
    return ProductImage(
      imageUrl: imageUrl,
      iconSize: iconSize,
      fit: fit,
      padding: padding,
      placeholderBackground: placeholderBackground,
      onLoadFailed: onLoadFailed,
      watermark: true,
      watermarkAlignment: watermarkAlignment,
    );
  }
}
