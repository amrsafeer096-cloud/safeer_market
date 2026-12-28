import 'package:flutter/material.dart';

import '../../../../core/constants/app_currency.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../home/domain/entities/product.dart';

double? parseAdminLastCost(Object? value) {
  final parsed = switch (value) {
    final num n => n.toDouble(),
    final String s => double.tryParse(s.trim()),
    _ => null,
  };
  return parsed != null && parsed.isFinite ? parsed : null;
}

/// Selling price, last supplier cost and stock. Admin-only.
class AdminProductMetrics extends StatelessWidget {
  const AdminProductMetrics({
    super.key,
    required this.product,
    this.centered = false,
  });

  final Product product;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final cost = product.lastCost;
    final stock = product.stockQuantity;
    final hasCost = cost != null && cost.isFinite && cost > 0;
    final costColor =
        palette.isDark ? const Color(0xFFC7D2FE) : const Color(0xFF4338CA);
    final stockColor = stock > 0
        ? (palette.isDark ? const Color(0xFF86EFAC) : const Color(0xFF15803D))
        : (palette.isDark ? const Color(0xFFFCA5A5) : const Color(0xFFDC2626));

    Widget pill(String text, Color color, Key key) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            text,
            key: key,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: 12,
              fontWeight: FontWeight.w800,
            ),
          ),
        );

    final alignment = centered ? WrapAlignment.center : WrapAlignment.start;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment:
          centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      children: [
        Wrap(
          alignment: alignment,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 5,
          runSpacing: 2,
          children: [
            Text(
              'سعر البيع:',
              style: TextStyle(fontSize: 11, color: palette.muted),
            ),
            if (product.hasActiveOffer) ...[
              Text(
                AppCurrency.of(product.price),
                style: TextStyle(
                  color: palette.muted,
                  fontSize: 12,
                  decoration: TextDecoration.lineThrough,
                ),
              ),
              Text(
                AppCurrency.of(product.discountPrice!),
                key: Key('admin-product-price-${product.id}'),
                style: TextStyle(
                  color: palette.isDark
                      ? const Color(0xFFF87171)
                      : const Color(0xFFDC2626),
                  fontWeight: FontWeight.w900,
                  fontSize: 15,
                ),
              ),
            ] else
              Text(
                AppCurrency.of(product.price),
                key: Key('admin-product-price-${product.id}'),
                style: TextStyle(
                  color: palette.accent,
                  fontWeight: FontWeight.w900,
                  fontSize: 15,
                ),
              ),
          ],
        ),
        if (product.hasActiveOffer)
          Text(
            product.offerValidityLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: centered ? TextAlign.center : TextAlign.start,
            style: TextStyle(fontSize: 10, color: palette.muted),
          ),
        const SizedBox(height: 4),
        Wrap(
          alignment: alignment,
          spacing: 5,
          runSpacing: 4,
          children: [
            pill(
              hasCost ? 'التكلفة: ${AppCurrency.of(cost)}' : 'التكلفة: —',
              costColor,
              Key('admin-product-cost-${product.id}'),
            ),
            pill(
              'المخزون: $stock',
              stockColor,
              Key('admin-product-stock-${product.id}'),
            ),
          ],
        ),
      ],
    );
  }
}
