import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../../../admin/presentation/widgets/draggable_product_image.dart';
import '../../domain/entities/product.dart';
import 'product_image_actions.dart';
import 'watermarked_product_image.dart';

/// Full-screen prep lightbox: white canvas + pinch-zoom + name/barcode.
Future<void> showProductImageLightbox(
  BuildContext context, {
  required String productName,
  String? imageUrl,
  String? barcode,
  Object? heroTag,
}) {
  final url = imageUrl?.trim();
  if (!Product.isValidImageUrl(url)) return Future.value();

  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.black.withValues(alpha: 0.78),
    transitionDuration: const Duration(milliseconds: 200),
    pageBuilder: (ctx, animation, secondaryAnimation) {
      return _ProductImageLightbox(
        productName: productName,
        imageUrl: url!,
        barcode: barcode?.trim(),
        heroTag: heroTag,
      );
    },
    transitionBuilder: (ctx, animation, secondaryAnimation, child) {
      return FadeTransition(opacity: animation, child: child);
    },
  );
}

class _ProductImageLightbox extends StatelessWidget {
  const _ProductImageLightbox({
    required this.productName,
    required this.imageUrl,
    this.barcode,
    this.heroTag,
  });

  final String productName;
  final String imageUrl;
  final String? barcode;
  final Object? heroTag;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final imageBox = SizedBox(
      width: size.width,
      height: size.height * 0.62,
      child: ColoredBox(
        color: Colors.white,
        // Web: a real draggable `<img>` that carries the baked-in Safeer
        // mark, so dragging it into WhatsApp Web keeps the watermark (an
        // HTML picture can't live inside a pinch-zoom viewer).
        child: kIsWeb
            ? DraggableProductImage(
                imageUrl: imageUrl,
                fit: BoxFit.contain,
                iconSize: 72,
                padding: EdgeInsets.zero,
                bakeEagerly: true,
              )
            : InteractiveViewer(
                minScale: 1.0,
                maxScale: 4.0,
                child: Center(
                  child: WatermarkedProductImage(
                    imageUrl: imageUrl,
                    fit: BoxFit.contain,
                    iconSize: 72,
                    placeholderBackground: false,
                  ),
                ),
              ),
      ),
    );

    return Material(
      type: MaterialType.transparency,
      child: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => Navigator.of(context).pop(),
              ),
            ),
            Center(
              child: GestureDetector(
                onTap: () {}, // absorb taps on the card
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: IconButton(
                            key: const Key('product-image-lightbox-close'),
                            tooltip: 'إغلاق',
                            style: IconButton.styleFrom(
                              backgroundColor: Colors.white,
                              foregroundColor: Colors.black87,
                            ),
                            onPressed: () => Navigator.of(context).pop(),
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ),
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: heroTag == null
                              ? imageBox
                              : Hero(tag: heroTag!, child: imageBox),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          productName,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w900,
                            fontSize: 16,
                            height: 1.3,
                          ),
                        ),
                        if (barcode != null && barcode!.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Directionality(
                            textDirection: TextDirection.ltr,
                            child: Text(
                              barcode!,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.9),
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                                fontFamily: 'monospace',
                                letterSpacing: 0.5,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 14),
                        // Copies / saves the framed image with the logo baked in.
                        ProductImageActions(
                          imageUrl: imageUrl,
                          productName: productName,
                          onDark: true,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
