import 'package:flutter/material.dart';

import '../../domain/entities/product.dart';
import 'product_image.dart';
import 'product_image_lightbox.dart';

/// Square product thumbnail: pure white pad + [BoxFit.contain] so packaging
/// is never cropped. Used on order prep cards and alternatives UI.
class ProductThumb extends StatelessWidget {
  const ProductThumb({
    super.key,
    required this.imageUrl,
    this.size = 48,
    this.iconSize = 20,
    this.padding = 4,
    this.borderRadius = 8,
    this.onTap,
    this.heroTag,
    this.productName,
    this.barcode,
    this.openLightboxOnTap = false,
  });

  final String? imageUrl;
  final double size;
  final double iconSize;
  final double padding;
  final double borderRadius;

  /// Custom tap handler. Ignored when [openLightboxOnTap] is true.
  final VoidCallback? onTap;

  /// Optional [Hero] tag for lightbox transitions.
  final Object? heroTag;

  /// Shown in the lightbox when [openLightboxOnTap] is true.
  final String? productName;
  final String? barcode;

  /// When true and [imageUrl] is valid, tapping opens [showProductImageLightbox].
  final bool openLightboxOnTap;

  @override
  Widget build(BuildContext context) {
    final canLightbox =
        openLightboxOnTap && Product.isValidImageUrl(imageUrl);
    final tap = canLightbox
        ? () => showProductImageLightbox(
              context,
              productName: productName?.trim().isNotEmpty == true
                  ? productName!.trim()
                  : 'منتج',
              imageUrl: imageUrl,
              barcode: barcode,
              heroTag: heroTag,
            )
        : onTap;

    Widget child = ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: ColoredBox(
        color: Colors.white,
        child: SizedBox(
          width: size,
          height: size,
          child: Padding(
            padding: EdgeInsets.all(padding),
            child: ProductImage(
              imageUrl: imageUrl,
              fit: BoxFit.contain,
              iconSize: iconSize,
              placeholderBackground: false,
            ),
          ),
        ),
      ),
    );

    if (heroTag != null && canLightbox) {
      child = Hero(tag: heroTag!, child: child);
    }

    if (tap == null) return child;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: tap,
        borderRadius: BorderRadius.circular(borderRadius),
        child: child,
      ),
    );
  }
}
