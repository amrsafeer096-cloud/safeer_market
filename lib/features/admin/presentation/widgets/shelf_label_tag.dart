import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../../core/widgets/app_logo.dart';
import '../../../home/presentation/widgets/product_image.dart';

enum ShelfTagTemplate {
  signature('تيكيت سفير الرسمي'),
  classic('سفير كلاسيك شيك'),
  promoRed('أحمر عروض قوي'),
  navy('عصري فاخر'),
  minimal('بسيط أنيق');

  const ShelfTagTemplate(this.label);
  final String label;
}

enum ShelfSavingsMode { percent, amount, hidden }

enum ShelfBurstMode {
  offers,
  special,
  offersAr,
  savePercent,
  saveAmount,
  hidden
}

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
    this.backgroundBytes,
    this.contentTopInset = 0.24,
    this.burst = ShelfBurstMode.offers,
    this.textGlow = true,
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
  final Uint8List? backgroundBytes;
  final double contentTopInset;
  final ShelfBurstMode burst;
  final bool textGlow;
}

const safeerTicketRed = Color(0xFFD31820);
const safeerTicketNavy = Color(0xFF1B5698);
const safeerStarburstRed = Color(0xFFCC141B);
const safeerLogoAsset = 'assets/images/logo_transparent.png';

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
    if (style.template == ShelfTagTemplate.signature) {
      return _SignatureTicket(data: data, style: style, showOld: _showOld);
    }
    final palette = _palette(style.template, style.accent);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: palette.border, width: 1.1),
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
                  style.compact ? 4 : 7,
                  3,
                  style.compact ? 4 : 7,
                  3,
                ),
                child:
                    style.compact ? _vertical(palette) : _horizontal(palette),
              ),
            ),
            _footer(palette),
          ],
        ),
      ),
    );
  }

  Widget _header(_TagPalette palette) {
    final logoH =
        ((style.compact ? 26.0 : 36.0) * style.logoScale).clamp(16.0, 56.0);
    final darkHeader = palette.header.computeLuminance() < 0.55;
    return Container(
      height: (style.showLogo ? logoH + 8 : (style.compact ? 18.0 : 24.0)),
      padding: const EdgeInsets.symmetric(horizontal: 5),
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
                fontSize: style.compact ? 10 : 13,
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
                  fontSize: style.compact ? 8 : 9,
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
    return SizedBox(
      height: height,
      width: height * 1.7,
      child: image,
    );
  }

  Widget _horizontal(_TagPalette palette) {
    return Row(
      children: [
        if (data.showImage) ...[
          Expanded(
            flex: 5,
            child: _ShelfPhoto(data: data, scale: style.imageScale),
          ),
          const SizedBox(width: 6),
        ],
        Expanded(flex: 6, child: _copy(palette)),
      ],
    );
  }

  Widget _vertical(_TagPalette palette) {
    final photoFlex = (6 * style.imageScale).round().clamp(3, 10);
    return Column(
      children: [
        if (data.showImage) ...[
          Expanded(
            flex: photoFlex,
            child: _ShelfPhoto(data: data, scale: style.imageScale),
          ),
          const SizedBox(height: 2),
        ],
        Expanded(flex: 6, child: _copy(palette)),
      ],
    );
  }

  Widget _copy(_TagPalette palette) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              return FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: SizedBox(
                  width: box.maxWidth,
                  child: Text(
                    data.title,
                    maxLines: style.titleLines.clamp(1, 3),
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      color: palette.title,
                      fontWeight:
                          style.titleBold ? FontWeight.w900 : FontWeight.w600,
                      fontSize:
                          (style.compact ? 12.0 : 17.0) * style.titleScale,
                      height: 1.05,
                    ),
                  ),
                ),
              );
            },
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
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_showOld)
                _DiagonalOldPrice(
                  value: data.oldPrice!,
                  fontSize: (style.compact ? 12.0 : 16.0) * style.oldPriceScale,
                  color: palette.muted,
                ),
              if (save != null)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    save,
                    style: TextStyle(
                      color: palette.saveFg,
                      fontSize: (style.compact ? 9.0 : 11.0) * style.badgeScale,
                      fontWeight: FontWeight.w900,
                      height: 1.1,
                    ),
                  ),
                ),
            ],
          ),
        ),
        Flexible(
          flex: 3,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: ShelfOfferPrice(
              value: data.offer,
              color: palette.price,
              fontSize: (style.compact ? 28.0 : 38.0) * style.offerScale,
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
      return 'وفّر $pct%';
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 0, 6, 3),
      child: Row(
        children: [
          if (weight.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF4D6),
                borderRadius: BorderRadius.circular(8),
                border:
                    Border.all(color: safeerTicketNavy.withValues(alpha: 0.35)),
              ),
              child: Text(
                weight,
                style: TextStyle(
                  color: safeerTicketNavy,
                  fontSize: (style.compact ? 8.0 : 10.0) * style.badgeScale,
                  fontWeight: FontWeight.w900,
                  height: 1,
                ),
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
                  fontSize: style.compact ? 7 : 8.5,
                  fontWeight: FontWeight.w600,
                  height: 1,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SignatureTicket extends StatelessWidget {
  const _SignatureTicket({
    required this.data,
    required this.style,
    required this.showOld,
  });

  final ShelfTagData data;
  final ShelfTagStyle style;
  final bool showOld;

  @override
  Widget build(BuildContext context) {
    // Preview and PDF capture sit under different parents; pin one text
    // style so both lay out identically.
    final base = Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    return MediaQuery.withNoTextScaling(
      child: DefaultTextStyle(
        style: base.copyWith(letterSpacing: 0),
        child: _ticket(),
      ),
    );
  }

  Widget _ticket() {
    return LayoutBuilder(
      builder: (context, box) {
        final h = box.maxHeight;
        final w = box.maxWidth;
        final custom = style.backgroundBytes;
        final hasCustom = custom != null && custom.isNotEmpty;
        final inset =
            hasCustom ? (h * style.contentTopInset).clamp(8.0, h * 0.48) : 0.0;
        final edge = (math.min(w, h) * 0.035).clamp(3.0, 8.0);
        return Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Colors.white),
            if (hasCustom)
              Image.memory(
                custom,
                fit: BoxFit.fill,
                gaplessPlayback: true,
                filterQuality: FilterQuality.high,
              )
            else
              const CustomPaint(painter: _SafeerFramePainter()),
            Padding(
              padding: EdgeInsets.fromLTRB(edge, inset, edge, edge * 0.7),
              child: Column(
                children: [
                  if (!hasCustom)
                    SizedBox(
                      height: h * (style.compact ? 0.22 : 0.24),
                      child: DecoratedBox(
                        decoration: const BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                              color: safeerTicketNavy,
                              width: 1.6,
                            ),
                          ),
                        ),
                        child: _SignatureHeader(
                          style: style,
                          cardW: w,
                          edge: edge,
                        ),
                      ),
                    ),
                  if (style.showDate && (data.validUntil ?? '').isNotEmpty)
                    Text(
                      data.validUntil!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: safeerTicketNavy,
                        fontSize: (h * 0.035).clamp(7.0, 11.0),
                        fontWeight: FontWeight.w800,
                        height: 1,
                      ),
                    ),
                  Expanded(child: _body(h, w)),
                  if (style.showBarcode && data.barcode.trim().isNotEmpty)
                    Text(
                      data.barcode.trim(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: const Color(0xFF94A3B8),
                        fontSize: (h * 0.028).clamp(6.0, 9.0),
                        fontWeight: FontWeight.w600,
                        height: 1,
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _body(double tagH, double tagW) {
    final weight = (data.weightLabel ?? '').trim();
    final pill = weight.isEmpty
        ? null
        : _WeightPill(label: weight, scale: style.badgeScale, tagH: tagH);
    final burst = _burstLabel();
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 62,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (data.showImage)
                  Expanded(
                    flex: 47,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(2, 3, 3, 3),
                      child: LayoutBuilder(
                        builder: (context, box) => Stack(
                          children: [
                            Positioned.fill(
                              child: _ShelfPhoto(
                                data: data,
                                scale: style.imageScale,
                              ),
                            ),
                            if (pill != null)
                              Positioned(
                                left: 0,
                                bottom: 0,
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: box.maxWidth,
                                    maxHeight: box.maxHeight * 0.35,
                                  ),
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: Alignment.bottomLeft,
                                    child: pill,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  )
                else if (pill != null)
                  Align(
                    alignment: Alignment.bottomLeft,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(2, 0, 4, 3),
                      child: pill,
                    ),
                  ),
                Expanded(flex: 53, child: _prices(tagH)),
              ],
            ),
          ),
          Expanded(
            flex: 38,
            child: LayoutBuilder(
              builder: (context, box) {
                final pad = (tagW * 0.02).clamp(4.0, 8.0);
                final gap = (tagW * 0.018).clamp(3.0, 6.0);
                final base = math.min(tagW * 0.19, box.maxHeight * 0.9);
                final side = burst == null
                    ? 0.0
                    : (base * style.badgeScale.clamp(0.6, 1.6))
                        .clamp(0.0, math.min(box.maxHeight, tagW * 0.3))
                        .toDouble();
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          pad,
                          1,
                          burst == null ? pad : gap,
                          2,
                        ),
                        child: Directionality(
                          textDirection: TextDirection.rtl,
                          child: _SignatureTitle(
                            title: data.title,
                            maxLines: style.titleLines.clamp(1, 3),
                            style: TextStyle(
                              color: Colors.black,
                              fontWeight: style.titleBold
                                  ? FontWeight.w900
                                  : FontWeight.w700,
                              fontSize: (tagH * 0.078 * style.titleScale)
                                  .clamp(9.0, 24.0),
                              height: 1.1,
                              shadows: style.textGlow
                                  ? const [
                                      Shadow(
                                        color: Color(0x88E53935),
                                        blurRadius: 5,
                                      ),
                                    ]
                                  : const <Shadow>[],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (burst != null)
                      Align(
                        alignment: Alignment.bottomRight,
                        child: SizedBox.square(
                          dimension: side,
                          child: _StarburstBadge(label: burst, scale: 1),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _prices(double tagH) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(3, 3, 3, 2),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            flex: 70,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: ShelfOfferPrice(
                key: const Key('shelf-offer-price'),
                value: data.offer,
                color: Colors.black,
                fontSize: (tagH * 0.28 * style.offerScale).clamp(18.0, 64.0),
                glow: style.textGlow,
              ),
            ),
          ),
          if (showOld)
            Flexible(
              flex: 30,
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: _DiagonalOldPrice(
                    key: const Key('shelf-old-price'),
                    value: data.oldPrice!,
                    fontSize:
                        (tagH * 0.09 * style.oldPriceScale).clamp(10.0, 26.0),
                    color: Colors.black,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  String? _burstLabel() {
    switch (style.burst) {
      case ShelfBurstMode.hidden:
        return null;
      case ShelfBurstMode.offers:
        return 'OFFERS';
      case ShelfBurstMode.special:
        return 'عرض خاص';
      case ShelfBurstMode.offersAr:
        return 'عروض';
      case ShelfBurstMode.savePercent:
        final old = data.oldPrice;
        if (old == null || old <= data.offer) return 'وفّر %';
        final pct = ((old - data.offer) / old * 100).round();
        return 'وفّر $pct%';
      case ShelfBurstMode.saveAmount:
        final old = data.oldPrice;
        if (old == null || old <= data.offer) return 'وفّر ج.م';
        final amount = old - data.offer;
        final text = amount >= 10
            ? amount.toStringAsFixed(0)
            : amount.toStringAsFixed(2);
        return 'وفّر $text ج.م';
    }
  }
}

class _SignatureTitle extends StatelessWidget {
  const _SignatureTitle({
    required this.title,
    required this.maxLines,
    required this.style,
  });

  final String title;
  final int maxLines;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final base = DefaultTextStyle.of(context).style.merge(style);
    return ListenableBuilder(
      listenable: PaintingBinding.instance.systemFonts,
      builder: (context, _) => _fit(base),
    );
  }

  Widget _fit(TextStyle base) {
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth;
        final height = box.maxHeight;
        if (width <= 0 || height <= 0) return const SizedBox.shrink();

        final start = base.fontSize ?? 14;
        final floor = math.max(6.0, start * 0.6);
        var size = start;
        var fitted = false;
        while (true) {
          final painter = TextPainter(
            text: TextSpan(text: title, style: base.copyWith(fontSize: size)),
            textDirection: TextDirection.rtl,
            textAlign: TextAlign.center,
            maxLines: maxLines,
          )..layout(maxWidth: width);
          fitted = !painter.didExceedMaxLines && painter.height <= height;
          painter.dispose();
          if (fitted || size <= floor) break;
          size = math.max(floor, size * 0.94);
        }

        final text = Text(
          title,
          key: const Key('shelf-signature-title'),
          maxLines: maxLines,
          overflow: TextOverflow.clip,
          textAlign: TextAlign.center,
          textDirection: TextDirection.rtl,
          style: base.copyWith(fontSize: size),
        );
        if (fitted) return Center(child: SizedBox(width: width, child: text));

        // Still too long at the floor: lay out wider and scale the whole
        // block down so every word stays visible.
        var layoutW = width;
        while (layoutW < width * 6) {
          layoutW *= 1.1;
          final painter = TextPainter(
            text: TextSpan(text: title, style: base.copyWith(fontSize: size)),
            textDirection: TextDirection.rtl,
            textAlign: TextAlign.center,
            maxLines: maxLines,
          )..layout(maxWidth: layoutW);
          final ratio = width / layoutW;
          final ok =
              !painter.didExceedMaxLines && painter.height * ratio <= height;
          painter.dispose();
          if (ok) break;
        }
        return Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: SizedBox(width: layoutW, child: text),
          ),
        );
      },
    );
  }
}

class _SignatureHeader extends StatelessWidget {
  const _SignatureHeader({
    required this.style,
    required this.cardW,
    required this.edge,
  });

  final ShelfTagStyle style;
  final double cardW;
  final double edge;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth;
        final h = box.maxHeight;
        final scale = style.logoScale.clamp(0.6, 2.0);
        final logoH = (h * 0.88 * scale).clamp(0.0, h).toDouble();
        final logoW = style.showLogo
            ? math.min(logoH * 1.65, cardW * (0.26 * scale).clamp(0.16, 0.4))
            : 0.0;
        final word = (h * 0.34 * scale).clamp(7.0, 22.0).toDouble();
        final gap = (cardW * 0.015).clamp(2.0, 6.0).toDouble();
        final zoneEnd = math.max(0.0, (w - logoW) / 2 - gap);
        final tabRight = 1.2 + _SafeerFramePainter.tabWidth(cardW);
        final leftStart = math.max(gap, tabRight - edge + gap);
        final rightStart = (cardW * 0.02).clamp(3.0, 8.0).toDouble();

        Widget zone(double left, double right, Widget child) {
          final width = math.max(0.0, w - left - right);
          return Positioned(
            left: left,
            width: width,
            top: 0,
            bottom: 2,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.center,
              child: child,
            ),
          );
        }

        return Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            fit: StackFit.expand,
            children: [
              zone(
                leftStart,
                w - zoneEnd,
                _wordmark(
                  direction: TextDirection.ltr,
                  first: 'SAFEER',
                  firstColor: safeerTicketNavy,
                  second: 'MARKET',
                  secondColor: safeerTicketRed,
                  size: word,
                ),
              ),
              zone(
                w - zoneEnd,
                rightStart,
                _wordmark(
                  direction: TextDirection.rtl,
                  first: 'سفير',
                  firstColor: safeerTicketRed,
                  second: 'ماركت',
                  secondColor: safeerTicketNavy,
                  size: word * 1.15,
                ),
              ),
              if (style.showLogo)
                Align(
                  alignment: Alignment.center,
                  child: SizedBox(
                    key: const Key('shelf-signature-logo'),
                    width: logoW,
                    height: logoH,
                    child: _signatureLogo(),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _wordmark({
    required TextDirection direction,
    required String first,
    required Color firstColor,
    required String second,
    required Color secondColor,
    required double size,
  }) {
    Widget part(String text, Color color) => Text(
          text,
          maxLines: 1,
          softWrap: false,
          textDirection: direction,
          style: TextStyle(
            color: color,
            fontWeight: FontWeight.w900,
            fontSize: size,
            height: 1.15,
          ),
        );
    return Row(
      mainAxisSize: MainAxisSize.min,
      textDirection: direction,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        part(first, firstColor),
        SizedBox(width: size * 0.28),
        part(second, secondColor),
      ],
    );
  }

  Widget _signatureLogo() {
    final bytes = style.logoBytes;
    if (bytes != null && bytes.isNotEmpty) {
      return Image.memory(bytes, fit: BoxFit.contain, gaplessPlayback: true);
    }
    return Image.asset(
      safeerLogoAsset,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.high,
      gaplessPlayback: true,
      errorBuilder: (_, __, ___) => Image.asset(
        AppLogo.assetPath,
        fit: BoxFit.contain,
      ),
    );
  }
}

class _ShelfPhoto extends StatelessWidget {
  const _ShelfPhoto({required this.data, required this.scale});

  final ShelfTagData data;
  final double scale;

  @override
  Widget build(BuildContext context) {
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
              child:
                  Image.memory(b, fit: BoxFit.contain, gaplessPlayback: true),
            ),
        ],
      );
    } else if (bytes.length == 1) {
      child =
          Image.memory(bytes.first, fit: BoxFit.contain, gaplessPlayback: true);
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
    return ClipRect(
      child: Transform.scale(
        scale: scale.clamp(0.5, 1.8),
        child: child,
      ),
    );
  }
}

/// Bold retail price: giant whole number, smaller fraction on the baseline,
/// and a quiet `ج.م` beside it.
class ShelfOfferPrice extends StatelessWidget {
  const ShelfOfferPrice({
    super.key,
    required this.value,
    required this.color,
    required this.fontSize,
    this.glow = false,
  });

  final double value;
  final Color color;
  final double fontSize;
  final bool glow;

  @override
  Widget build(BuildContext context) {
    final whole = value.floor();
    final frac = ((value - whole) * 100).round().clamp(0, 99);
    final wholeText = _groupThousands(whole);
    final shadows =
        glow ? const [Shadow(color: Color(0x99E53935), blurRadius: 7)] : null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      textDirection: TextDirection.ltr,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(
          wholeText,
          style: TextStyle(
            color: color,
            fontWeight: FontWeight.w900,
            fontSize: fontSize,
            height: 1,
            shadows: shadows,
          ),
        ),
        Text(
          '.${frac.toString().padLeft(2, '0')}',
          style: TextStyle(
            color: color,
            fontWeight: FontWeight.w900,
            fontSize: fontSize * 0.52,
            height: 1,
            shadows: shadows,
          ),
        ),
        Padding(
          padding: EdgeInsets.only(left: fontSize * 0.08),
          child: Text(
            'ج.م',
            style: TextStyle(
              color: color.withValues(alpha: 0.82),
              fontWeight: FontWeight.w800,
              fontSize: fontSize * 0.28,
              height: 1,
            ),
          ),
        ),
      ],
    );
  }
}

String _groupThousands(int value) {
  final raw = '$value';
  final buf = StringBuffer();
  for (var i = 0; i < raw.length; i++) {
    final left = raw.length - i;
    buf.write(raw[i]);
    if (left > 1 && left % 3 == 1) buf.write(',');
  }
  return buf.toString();
}

class _DiagonalOldPrice extends StatelessWidget {
  const _DiagonalOldPrice({
    super.key,
    required this.value,
    required this.fontSize,
    required this.color,
  });

  final double value;
  final double fontSize;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      foregroundPainter: const _DiagonalStrikePainter(),
      child: Text(
        value.toStringAsFixed(2),
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w600,
          fontSize: fontSize,
          height: 1,
        ),
      ),
    );
  }
}

class _DiagonalStrikePainter extends CustomPainter {
  const _DiagonalStrikePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = const Color(0xFF111111)
      ..strokeWidth = math.max(1.4, size.height * 0.08)
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(0, size.height * 0.82),
      Offset(size.width, size.height * 0.18),
      paint,
    );
    final accent = Paint()
      ..color = safeerTicketRed.withValues(alpha: 0.85)
      ..strokeWidth = math.max(0.8, size.height * 0.035)
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(0, size.height * 0.9),
      Offset(size.width, size.height * 0.26),
      accent,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _StarburstBadge extends StatelessWidget {
  const _StarburstBadge({required this.label, required this.scale});

  final String label;
  final double scale;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final maxSide = math.min(box.maxWidth, box.maxHeight);
        final side = (maxSide * scale.clamp(0.6, 1.6)).clamp(0.0, maxSide);
        return SizedBox(
          key: const Key('shelf-starburst'),
          width: side,
          height: side,
          child: CustomPaint(
            painter: const _StarburstPainter(),
            child: Center(
              child: Padding(
                padding: EdgeInsets.all(side * 0.22),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w900,
                      fontSize: side * 0.22,
                      height: 1,
                    ),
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

class _StarburstPainter extends CustomPainter {
  const _StarburstPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final outer = size.shortestSide / 2;
    const points = 14;
    final path = Path();
    for (var i = 0; i < points * 2; i++) {
      final angle = -math.pi / 2 + (i * math.pi / points);
      final wobble = i.isEven ? (i % 4 == 0 ? 1.0 : 0.92) : 0.62;
      final radius = outer * wobble;
      final point = Offset(
        center.dx + math.cos(angle) * radius,
        center.dy + math.sin(angle) * radius,
      );
      if (i == 0) {
        path.moveTo(point.dx, point.dy);
      } else {
        path.lineTo(point.dx, point.dy);
      }
    }
    path.close();
    canvas.drawPath(path, Paint()..color = safeerStarburstRed);
    canvas.drawPath(
      path,
      Paint()
        ..color = const Color(0xFF8F0E14)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _SafeerFramePainter extends CustomPainter {
  const _SafeerFramePainter();

  static double tabWidth(double cardW) => (cardW * 0.055).clamp(6.0, 22.0);

  @override
  void paint(Canvas canvas, Size size) {
    final outer = Paint()
      ..color = safeerTicketRed
      ..style = PaintingStyle.stroke
      ..strokeWidth = (size.shortestSide * 0.018).clamp(1.6, 3.2);
    final inner = Paint()
      ..color = safeerTicketNavy
      ..style = PaintingStyle.stroke
      ..strokeWidth = (size.shortestSide * 0.012).clamp(1.2, 2.4);
    final outerRect =
        Rect.fromLTWH(1.2, 1.2, size.width - 2.4, size.height - 2.4);
    final inset = outer.strokeWidth + 1.4;
    final innerRect = outerRect.deflate(inset);
    canvas.drawRRect(
      RRect.fromRectAndRadius(outerRect, const Radius.circular(3)),
      outer,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(innerRect, const Radius.circular(2)),
      inner,
    );

    final tabW = tabWidth(size.width);
    final tabH = size.height * 0.24 * 0.3;
    final tab = Path()
      ..moveTo(outerRect.left, outerRect.top)
      ..lineTo(outerRect.left + tabW, outerRect.top)
      ..lineTo(outerRect.left + tabW * 0.55, outerRect.top + tabH)
      ..lineTo(outerRect.left, outerRect.top + tabH)
      ..close();
    canvas.drawPath(tab, Paint()..color = safeerTicketRed);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _WeightPill extends StatelessWidget {
  const _WeightPill({
    required this.label,
    required this.scale,
    required this.tagH,
  });

  final String label;
  final double scale;
  final double tagH;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF4D6),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: safeerTicketNavy),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: safeerTicketNavy,
          fontWeight: FontWeight.w900,
          fontSize: (tagH * 0.045 * scale).clamp(7.0, 13.0),
          height: 1,
        ),
      ),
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
    required this.saveFg,
  });

  final Color card;
  final Color border;
  final Color header;
  final Color headerText;
  final Color title;
  final Color muted;
  final Color price;
  final Color saveFg;
}

_TagPalette _palette(ShelfTagTemplate template, Color accent) {
  switch (template) {
    case ShelfTagTemplate.signature:
    case ShelfTagTemplate.classic:
      return _TagPalette(
        card: Colors.white,
        border: safeerTicketNavy,
        header: accent,
        headerText: Colors.white,
        title: const Color(0xFF111827),
        muted: const Color(0xFF374151),
        price: Colors.black,
        saveFg: accent,
      );
    case ShelfTagTemplate.promoRed:
      return const _TagPalette(
        card: Colors.white,
        border: Color(0xFFFECACA),
        header: Color(0xFFDC2626),
        headerText: Colors.white,
        title: Color(0xFF111827),
        muted: Color(0xFF374151),
        price: Color(0xFF991B1B),
        saveFg: Color(0xFFB91C1C),
      );
    case ShelfTagTemplate.navy:
      return const _TagPalette(
        card: Colors.white,
        border: Color(0xFFCBD5E1),
        header: Color(0xFF0F2744),
        headerText: Color(0xFFF8E7B0),
        title: Color(0xFF0F172A),
        muted: Color(0xFF334155),
        price: Color(0xFF0F2744),
        saveFg: Color(0xFF92400E),
      );
    case ShelfTagTemplate.minimal:
      return _TagPalette(
        card: const Color(0xFFFFFCF8),
        border: const Color(0xFFE7E5E4),
        header: const Color(0xFFF5F5F4),
        headerText: accent,
        title: const Color(0xFF1C1917),
        muted: const Color(0xFF57534E),
        price: accent,
        saveFg: const Color(0xFF44403C),
      );
  }
}
