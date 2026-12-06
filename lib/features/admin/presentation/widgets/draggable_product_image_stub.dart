import 'package:flutter/material.dart';

import '../../../home/presentation/widgets/watermarked_product_image.dart';

/// Non-web fallback: standard Flutter product image (not natively draggable).
class DraggableProductImage extends StatelessWidget {
  const DraggableProductImage({
    super.key,
    required this.imageUrl,
    this.fit = BoxFit.contain,
    this.iconSize = 56,
    this.padding = const EdgeInsets.all(8),
    this.onTap,
    this.bakeEagerly = false,
  });

  /// Web only (bakes the watermark into the draggable `<img>` up front).
  final bool bakeEagerly;

  final String? imageUrl;
  final BoxFit fit;
  final double iconSize;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final image = WatermarkedProductImage(
      imageUrl: imageUrl,
      fit: fit,
      iconSize: iconSize,
      padding: padding,
      placeholderBackground: true,
    );
    if (onTap == null) return image;
    return GestureDetector(onTap: onTap, child: image);
  }
}
