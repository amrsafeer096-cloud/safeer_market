import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../../core/widgets/app_logo.dart';
import '../../../home/presentation/widgets/product_image.dart';

enum ShelfTagTemplate {
  classic('سفير كلاسيك شيك'),
  promoRed('أحمر عروض قوي'),
  navy('عصري فاخر'),
  minimal('بسيط أنيق');

  const ShelfTagTemplate(this.label);
  final String label;
}

enum ShelfSavingsMode { percent, amount, hidden }

/// One printed shelf tag. Prices are already the shelf prices (weight applied).
class ShelfTagData {
  const ShelfTagData({
    required this.id,
    required this.title,
    required this.offer,
    required this.oldPrice,
    required this.barcode,
    required this.imageUrl,
    required this.imageBytes,
    this.imageUrls = const [],
    this.imageBytesList = const [],
    required this.weightLabel,
    required this.validUntil,
    required this.showImage,
  });

  final String id;
  final String title;
  final double offer;
  final double? oldPrice;
  final String barcode;
  final String? imageUrl;
  final Uint8List? imageBytes;
  final List<String> imageUrls;
  final List<Uint8List> imageBytesList;
  final String? weightLabel;
  final String? validUntil;
  final bool showImage;
}

class ShelfTagStyle {
  const ShelfTagStyle({
    required this.template,
    required this.accent,
    required this.showOldPrice,
    required this.savings,
    required this.showLogo,
    required this.showBarcode,
    required this.showDate,
    required this.compact,
    this.imageScale = 1,
    this.titleScale = 1,
    this.titleBold = true,
    this.titleLines = 2,
    this.offerScale = 1,
    this.oldPriceScale = 1,
    this.logoScale = 1,
    this.badgeScale = 1,
    this.logoBytes,
  });

  final ShelfTagTemplate template;
  final Color accent;
  final bool showOldPrice;
  final ShelfSavingsMode savings;
  final bool showLogo;
  final bool showBarcode;
  final bool showDate;
  final bool compact;
  final double imageScale;
  final double titleScale;
  final bool titleBold;
  final int titleLines;
  final double offerScale;
  final double oldPriceScale;
  final double logoScale;
  final double badgeScale;
  final Uint8List? logoBytes;
}

/// Printable shelf talker. [compact] stacks photo above the title (3-col).
class ShelfLabelTag extends StatelessWidget {
  const ShelfLabelTag({
    super.key,
    required this.data,
    required this.style,
  });

  final ShelfTagData data;
  final ShelfTagStyle style;

  bool get _showOld {
    final old = data.oldPrice;
    return style.showOldPrice && old != null && old > data.offer + 0.009;
  }

  @override
  Widget build(BuildContext context) {
    final palette = _palette(style.template, style.accent);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: palette.border, width: 0.8),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(palette),
          Expanded(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                style.compact ? 3 : 6,
                2,
                style.compact ? 3 : 6,
                2,
              ),
              child: style.compact ? _vertical(palette) : _horizontal(palette),
            ),
          ),
          _footer(palette),
        ],
        ),
      ),
    );
  }

  Widget _header(_TagPalette palette) {
    final logoH = ((style.compact ? 18.0 : 22.0) * style.logoScale).clamp(12.0, 42.0);
    final darkHeader = palette.header.computeLuminance() < 0.55;
    return Container(
      height: (style.showLogo ? logoH + 4 : (style.compact ? 14.0 : 18.0)),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      color: palette.header,
      child: Row(
        children: [
          Flexible(
            child: Text(
              'عرض خاص',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: palette.headerText,
                fontWeight: FontWeight.w900,
                fontSize: style.compact ? 8 : 10,
                height: 1,
              ),
            ),
          ),
          const SizedBox(width: 4),
          if (style.showDate && (data.validUntil ?? '').isNotEmpty)
            Flexible(
              child: Text(
                data.validUntil!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.headerText.withValues(alpha: 0.9),
                  fontSize: style.compact ? 7 : 8,
                  fontWeight: FontWeight.w700,
                  height: 1,
                ),
              ),
            ),
          if (style.showLogo) ...[
            const SizedBox(width: 4),
            _logo(logoH, darkHeader, palette.headerText),
          ],
        ],
      ),
    );
  }

  Widget _logo(double height, bool darkHeader, Color fallback) {
    final bytes = style.logoBytes;
    final image = bytes != null && bytes.isNotEmpty
        ? Image.memory(bytes, fit: BoxFit.contain, gaplessPlayback: true)
        : Image.asset(
            AppLogo.assetPath,
            fit: BoxFit.contain,
            filterQuality: FilterQuality.high,
            gaplessPlayback: true,
            errorBuilder: (_, __, ___) => Icon(
              Icons.storefront_rounded,
              size: height * 0.8,
              color: fallback,
            ),
          );
    return Container(
      height: height,
      width: height * 1.15,
      padding: const EdgeInsets.all(1),
      decoration: BoxDecoration(
        color: darkHeader ? Colors.white : Colors.transparent,
        borderRadius: BorderRadius.circular(3),
      ),
      child: image,
    );
  }

  Widget _horizontal(_TagPalette palette) {
    final photoW = ((style.compact ? 46.0 : 62.0) * style.imageScale).clamp(24.0, 120.0);
    return Row(
      children: [
        if (data.showImage) ...[
          _photo(palette, photoW),
          const SizedBox(width: 4),
        ],
        Expanded(child: _copy(palette)),
      ],
    );
  }

  Widget _vertical(_TagPalette palette) {
    final photoFlex = (5 * style.imageScale).round().clamp(2, 9);
    return Column(
      children: [
        if (data.showImage) ...[
          Expanded(flex: photoFlex, child: _photo(palette, double.infinity)),
          const SizedBox(height: 2),
        ],
        Expanded(flex: 6, child: _copy(palette)),
      ],
    );
  }

  Widget _photo(_TagPalette palette, double width) {
    final bytes = [
      for (final b in data.imageBytesList)
        if (b.isNotEmpty) b,
      if (data.imageBytesList.isEmpty &&
          data.imageBytes != null &&
          data.imageBytes!.isNotEmpty)
        data.imageBytes!,
    ];
    final urls = [
      for (final url in data.imageUrls)
        if (url.trim().isNotEmpty) url.trim(),
      if (data.imageUrls.isEmpty && (data.imageUrl ?? '').trim().isNotEmpty)
        data.imageUrl!.trim(),
    ];
    final Widget child;
    if (bytes.length > 1) {
      child = Row(
        children: [
          for (final b in bytes.take(4))
            Expanded(
              child: Image.memory(b, fit: BoxFit.contain, gaplessPlayback: true),
            ),
        ],
      );
    } else if (bytes.length == 1) {
      child = Image.memory(bytes.first, fit: BoxFit.contain, gaplessPlayback: true);
    } else if (urls.length > 1) {
      child = Row(
        children: [
          for (final url in urls.take(4))
            Expanded(
              child: ProductImage(
                imageUrl: url,
                fit: BoxFit.contain,
                placeholderBackground: false,
              ),
            ),
        ],
      );
    } else {
      child = ProductImage(
        imageUrl: urls.isEmpty ? data.imageUrl : urls.first,
        fit: BoxFit.contain,
        placeholderBackground: false,
      );
    }
    return Container(
      width: width.isFinite ? width : null,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: palette.border),
      ),
      clipBehavior: Clip.antiAlias,
      padding: const EdgeInsets.all(2),
      child: child,
    );
  }

  Widget _copy(_TagPalette palette) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Text(
            data.title,
            maxLines: style.titleLines.clamp(1, 3),
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.right,
            style: TextStyle(
              color: palette.title,
              fontWeight: style.titleBold ? FontWeight.w800 : FontWeight.w500,
              fontSize: (style.compact ? 9.0 : 11.5) * style.titleScale,
              height: 1.1,
            ),
          ),
        ),
        Flexible(
          child: LayoutBuilder(
            builder: (context, box) {
              return FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.bottomCenter,
                child: SizedBox(
                  width: box.maxWidth,
                  child: _priceBlock(palette),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _priceBlock(_TagPalette palette) {
    final save = _savingsText();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_showOld)
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    data.oldPrice!.toStringAsFixed(2),
                    style: TextStyle(
                      color: palette.muted,
                      fontSize: (style.compact ? 8.0 : 10.0) * style.oldPriceScale,
                      decoration: TextDecoration.lineThrough,
                      fontWeight: FontWeight.w700,
                      height: 1,
                    ),
                  ),
                ),
              if (save != null)
                Container(
                  margin: const EdgeInsets.only(top: 2),
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                  decoration: BoxDecoration(
                    color: palette.saveBg,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    save,
                    style: TextStyle(
                      color: palette.saveFg,
                      fontSize: (style.compact ? 7.0 : 8.5) * style.badgeScale,
                      fontWeight: FontWeight.w800,
                      height: 1.1,
                    ),
                  ),
                ),
            ],
          ),
        ),
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: _OfferPrice(
              value: data.offer,
              color: palette.price,
              highlight: palette.priceBg,
              compact: style.compact,
              scale: style.offerScale,
            ),
          ),
        ),
      ],
    );
  }

  String? _savingsText() {
    if (style.savings == ShelfSavingsMode.hidden || !_showOld) return null;
    final old = data.oldPrice!;
    if (style.savings == ShelfSavingsMode.percent) {
      final pct = ((old - data.offer) / old * 100).round();
      if (pct <= 0) return null;
      return '-$pct%';
    }
    final amount = old - data.offer;
    if (amount <= 0) return null;
    return 'وفّر ${amount.toStringAsFixed(amount >= 10 ? 0 : 2)} ج.م';
  }

  Widget _footer(_TagPalette palette) {
    final weight = data.weightLabel?.trim() ?? '';
    final barcode = style.showBarcode ? data.barcode.trim() : '';
    if (weight.isEmpty && barcode.isEmpty) {
      return const SizedBox(height: 3);
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      color: palette.footer,
      child: Row(
        children: [
          if (weight.isNotEmpty)
            Text(
              weight,
              style: TextStyle(
                color: palette.footerText,
                fontSize: (style.compact ? 7.0 : 8.5) * style.badgeScale,
                fontWeight: FontWeight.w800,
                height: 1,
              ),
            ),
          const Spacer(),
          if (barcode.isNotEmpty)
            Flexible(
              child: Text(
                barcode,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.left,
                style: TextStyle(
                  color: palette.muted,
                  fontSize: style.compact ? 6.5 : 8,
                  fontWeight: FontWeight.w600,
                  height: 1,
                  letterSpacing: 0.2,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _OfferPrice extends StatelessWidget {
  const _OfferPrice({
    required this.value,
    required this.color,
    required this.highlight,
    required this.compact,
    required this.scale,
  });

  final double value;
  final Color color;
  final Color? highlight;
  final bool compact;
  final double scale;

  @override
  Widget build(BuildContext context) {
    final whole = value.floor();
    final frac = ((value - whole) * 100).round().clamp(0, 99);
    final price = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '$whole',
          style: TextStyle(
            color: color,
            fontWeight: FontWeight.w900,
            fontSize: (compact ? 16.0 : 22.0) * scale,
            height: 0.9,
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '.${frac.toString().padLeft(2, '0')}',
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.w900,
                  fontSize: (compact ? 8.0 : 10.0) * scale,
                  height: 1,
                ),
              ),
              Text(
                'ج.م',
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.w800,
                  fontSize: (compact ? 7.0 : 8.0) * scale,
                  height: 1,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    if (highlight == null) return price;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: highlight,
        borderRadius: BorderRadius.circular(6),
      ),
      child: price,
    );
  }
}

class _TagPalette {
  const _TagPalette({
    required this.card,
    required this.border,
    required this.header,
    required this.headerText,
    required this.title,
    required this.muted,
    required this.price,
    required this.priceBg,
    required this.saveBg,
    required this.saveFg,
    required this.footer,
    required this.footerText,
  });

  final Color card;
  final Color border;
  final Color header;
  final Color headerText;
  final Color title;
  final Color muted;
  final Color price;
  final Color? priceBg;
  final Color saveBg;
  final Color saveFg;
  final Color footer;
  final Color footerText;
}

_TagPalette _palette(ShelfTagTemplate template, Color accent) {
  switch (template) {
    case ShelfTagTemplate.classic:
      return _TagPalette(
        card: Colors.white,
        border: const Color(0xFFE5E7EB),
        header: accent,
        headerText: Colors.white,
        title: const Color(0xFF111827),
        muted: const Color(0xFF6B7280),
        price: accent,
        priceBg: null,
        saveBg: accent.withValues(alpha: 0.12),
        saveFg: accent,
        footer: const Color(0xFFF8FAFC),
        footerText: const Color(0xFF334155),
      );
    case ShelfTagTemplate.promoRed:
      return const _TagPalette(
        card: Colors.white,
        border: Color(0xFFFECACA),
        header: Color(0xFFDC2626),
        headerText: Colors.white,
        title: Color(0xFF111827),
        muted: Color(0xFF6B7280),
        price: Color(0xFF991B1B),
        priceBg: Color(0xFFFDE047),
        saveBg: Color(0xFFFEE2E2),
        saveFg: Color(0xFFB91C1C),
        footer: Color(0xFFFFF7ED),
        footerText: Color(0xFF9A3412),
      );
    case ShelfTagTemplate.navy:
      return const _TagPalette(
        card: Colors.white,
        border: Color(0xFFCBD5E1),
        header: Color(0xFF0F2744),
        headerText: Color(0xFFF8E7B0),
        title: Color(0xFF0F172A),
        muted: Color(0xFF64748B),
        price: Color(0xFFF8E7B0),
        priceBg: Color(0xFF0F2744),
        saveBg: Color(0xFFFEF3C7),
        saveFg: Color(0xFF92400E),
        footer: Color(0xFFF1F5F9),
        footerText: Color(0xFF0F2744),
      );
    case ShelfTagTemplate.minimal:
      return _TagPalette(
        card: const Color(0xFFFFFCF8),
        border: const Color(0xFFE7E5E4),
        header: const Color(0xFFF5F5F4),
        headerText: accent,
        title: const Color(0xFF1C1917),
        muted: const Color(0xFF78716C),
        price: accent,
        priceBg: accent.withValues(alpha: 0.10),
        saveBg: const Color(0xFFF5F5F4),
        saveFg: const Color(0xFF44403C),
        footer: const Color(0xFFFAFAF9),
        footerText: const Color(0xFF57534E),
      );
  }
}
