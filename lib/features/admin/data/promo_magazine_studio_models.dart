import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:shared_preferences/shared_preferences.dart';

import 'promo_price_tag_style.dart';

export 'promo_price_tag_style.dart';

double _finiteRange(Object? raw, double fallback, double min, double max) {
  final value = raw is num ? raw.toDouble() : null;
  if (value == null || !value.isFinite) return fallback;
  return value.clamp(min, max);
}

double? _optFraction(Object? raw) {
  final value = raw is num ? raw.toDouble() : null;
  if (value == null || !value.isFinite) return null;
  return value.clamp(-0.5, 1.5);
}

double? _finiteCardScale(Object? raw) {
  final value = raw is num ? raw.toDouble() : null;
  if (value == null || !value.isFinite) return null;
  return value.clamp(0.65, 1.50);
}

/// Flyer grid / density presets (global or per-page).
enum PromoFlyerLayout {
  large6('6 أصناف كبيرة (2×3)', 6, 3, 2),
  standard9('9 أصناف قياسي (3×3)', 9, 3, 3),
  dense12('12 صنف مكثف (3×4)', 12, 3, 4),
  heroPlus6('تخطيط مجلة احترافي: 1 بطل كبير + 6 أصناف', 7, 3, 3),
  dualPlus6('تخطيط مجلة احترافي: 2 أصناف كبار + 6 أصناف', 8, 3, 3),

  /// Cards keep their own column/row span (`colSpan`/`rowSpan`) and reflow.
  bento('شبكة بنتو مرنة (أحجام مختلفة لكل كارت)', 12, 3, 4);

  const PromoFlyerLayout(this.label, this.capacity, this.cols, this.rowsHint);

  final String label;
  final int capacity;
  final int cols;
  final int rowsHint;

  bool get isProHero => this == heroPlus6;
  bool get isProDual => this == dualPlus6;
  bool get isBento => this == bento;
}

/// Supermarket flyer price stickers. Each sticker draws the offer and the
/// struck-through old price together.
enum PromoPriceBadgeStyle {
  yellowBlueSplit('أصفر × أزرق (شريط متدرج)'),
  tiltedBlackPill('ملصق أسود مائل'),
  creamRedBlock('كريمي × أحمر (بلوك عروض)'),
  creamBlackBlock('كريمي × أسود (فاخر)'),
  redYellowTag('أحمر × أصفر (زاوية دائرية)'),
  classicSafeerSplit('سفير الكلاسيكي (قسمين)'),
  circular('دائري'),
  roundedPill('كبسولة مستديرة'),
  minimal('شفاف / أرقام فقط');

  const PromoPriceBadgeStyle(this.label);
  final String label;

  static PromoPriceBadgeStyle parse(String? raw) {
    switch (raw) {
      case 'classicSafeerSplit':
        return classicSafeerSplit;
      case 'circular':
        return circular;
      case 'roundedPill':
        return roundedPill;
      case 'minimal':
        return minimal;
      case 'yellowBlueSplit':
      case 'modernRed':
      case 'sidePill':
      case 'splitPill':
        return yellowBlueSplit;
      case 'tiltedBlackPill':
      case 'angledCorner':
      case 'burstStar':
        return tiltedBlackPill;
      case 'creamRedBlock':
      case 'stamp':
        return creamRedBlock;
      case 'creamBlackBlock':
      case 'goldExecutive':
        return creamBlackBlock;
      case 'redYellowTag':
        return redYellowTag;
      default:
        return yellowBlueSplit;
    }
  }
}

/// Vector decoration drawn with every price sticker.
enum PromoSeasonalBadgeDecor {
  none('بدون زينة'),
  santaHat('قبعة بابا نويل'),
  ramadanLantern('فانوس رمضان');

  const PromoSeasonalBadgeDecor(this.label);
  final String label;

  static PromoSeasonalBadgeDecor parse(String? raw) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return none;
  }
}

/// Where the price tag sits on the card. Independent of the tag artwork.
enum PromoPriceBadgePosition {
  topLeft('أعلى اليسار (جانبي)'),
  topRight('أعلى اليمين (جانبي)'),
  middleLeft('منتصف الجانب الأيسر'),
  bottomLeft('أسفل اليسار'),
  bottomBar('أسفل الكارت (عرضي)');

  const PromoPriceBadgePosition(this.label);
  final String label;

  static PromoPriceBadgePosition parse(String? raw) {
    for (final position in values) {
      if (position.name == raw) return position;
    }
    return topLeft;
  }
}

/// Artwork of the weight badge on a product card.
enum PromoWeightBadgeShape {
  circle('دائرة سفير'),
  pill('كبسولة'),
  ribbon('شريط تاج'),
  triangle('مثلث الزاوية');

  const PromoWeightBadgeShape(this.label);
  final String label;

  static PromoWeightBadgeShape? tryParse(Object? raw) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return null;
  }
}

/// Card corner holding the weight badge.
enum PromoWeightBadgeCorner {
  topRight('أعلى اليمين'),
  topLeft('أعلى اليسار'),
  bottomRight('أسفل اليمين'),
  bottomLeft('أسفل اليسار');

  const PromoWeightBadgeCorner(this.label);
  final String label;

  bool get isTop => this == topRight || this == topLeft;
  bool get isRight => this == topRight || this == bottomRight;

  static PromoWeightBadgeCorner? tryParse(Object? raw) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return null;
  }

  /// The top corner across from [price], so the two badges never overlap.
  static PromoWeightBadgeCorner oppositeOf(PromoPriceBadgePosition price) =>
      price == PromoPriceBadgePosition.topRight ? topLeft : topRight;
}

/// Weighted-item price unit. Prices are stored per 1 KG and divided.
enum PromoWeightUnit {
  g125(8, '125 جم', '125', 'GM'),
  g250(4, '250 جم', '250', 'GM'),
  g500(2, '500 جم', '500', 'GM'),
  kg1(1, '1 كجم', '1', 'KG');

  const PromoWeightUnit(this.divisor, this.label, this.amount, this.unit);
  final int divisor;
  final String label;
  final String amount;
  final String unit;

  String get badge => '$amount $unit';

  static PromoWeightUnit? tryParse(Object? raw) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return null;
  }
}

/// Optional rounding of a computed weight price.
enum PromoPriceRounding {
  none('بدون تقريب'),
  whole('.00'),
  quarter('.25'),
  half('.50'),
  ninetyFive('.95');

  const PromoPriceRounding(this.label);
  final String label;

  static PromoPriceRounding parse(Object? raw) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return none;
  }

  double apply(double v) {
    final rounded = switch (this) {
      none => v,
      whole => v.roundToDouble(),
      quarter => (v * 4).round() / 4,
      half => (v * 2).round() / 2,
      ninetyFive => v <= 0.95 ? v : v.ceil() - 0.05,
    };
    return (rounded * 100).round() / 100;
  }
}

/// [base] is the 1 KG price; the result is the price for [unit].
double promoWeightPrice(
  double base,
  PromoWeightUnit unit, [
  PromoPriceRounding rounding = PromoPriceRounding.none,
]) =>
    rounding.apply(base / unit.divisor);

const promoWeightBadgeColors = <(String, int)>[
  ('أحمر سفير', 0xFFE31E24),
  ('أخضر', 0xFF15803D),
  ('كحلي', 0xFF0B3D6E),
  ('ذهبي', 0xFFD4A017),
  ('أسود', 0xFF111827),
];

/// Optional corner sticker on a page.
enum PromoPageSticker {
  none('بدون'),
  freeDelivery('توصيل مجاني'),
  limitedStock('لفترة محدودة حتى نفاذ الكمية'),
  weekend('عرض الويك إند');

  const PromoPageSticker(this.label);
  final String label;
}

enum PromoGridGap {
  tight(4, 'متقارب'),
  normal(8, 'عادي'),
  spacious(14, 'واسع');

  const PromoGridGap(this.px, this.label);
  final double px;
  final String label;
}

enum PromoPageBackgroundStyle {
  pureWhite('أبيض نقي'),
  seasonalTint('تظليل موسمي خفيف'),
  customImage('صورة خلفية مخصصة');

  const PromoPageBackgroundStyle(this.label);
  final String label;
}

/// Header / footer / cover image fit inside the A4 page.
enum PromoBleedFit {
  fill('تعبئة كاملة بدون فراغات'),
  contain('احتواء مع الحفاظ على النسبة');

  const PromoBleedFit(this.label);
  final String label;
}

/// Curated supermarket card background swatches for the magazine studio.
const promoCardColorSwatches = <(String, int)>[
  ('أبيض ناصع', 0xFFFFFFFF),
  ('كريمي دافئ', 0xFFFFFBEB),
  ('ذهبي فاتح', 0xFFFEF3C7),
  ('سماوي هادئ', 0xFFE0F2FE),
  ('نعناعي', 0xFFDCFCE7),
  ('وردي ناعم', 0xFFFCE7F3),
  ('أحمر عروض', 0xFFFEE2E2),
  ('كحلي فاخر', 0xFF0F172A),
  ('أسود عصري', 0xFF18181B),
];

/// Magazine-only display overrides for one product (not written to DB).
class PromoItemOverride {
  const PromoItemOverride({
    this.displayName,
    this.ribbon,
    this.hideOldPrice = false,
    this.hideDiscountBadge = false,
    this.hideWeightPill = false,
    this.customImageBytes,
    this.cutoutBytes,
    this.imageZoom = 1.0,
    this.hero = false,
    this.cardBgColor,
    this.isPoppedOut,
    this.cardScale,
    this.priceBadgeStyle,
    this.priceBadgePosition,
    this.hotPrice,
    this.seasonalDecor,
    this.imageOffsetX = 0,
    this.imageOffsetY = 0,
    this.imageRotation = 0,
    this.priceOffsetX = 0,
    this.priceOffsetY = 0,
    this.priceScale = 1,
    this.titleFontSize,
    this.titleBold,
    this.titleAlign,
    this.titleMaxLines,
    this.titleColor,
    this.titleOnTop = false,
    this.currency,
    this.weightText,
    this.hiddenVariantIds = const [],
    this.imageUrl,
    this.colSpan,
    this.rowSpan,
    this.freeX,
    this.freeY,
    this.freeW,
    this.freeH,
    this.showWeightBadge,
    this.weightBadgeShape,
    this.weightBadgePosition,
    this.weightOffsetX = 0,
    this.weightOffsetY = 0,
    this.weightBadgeScale,
    this.weightBadgeColor,
    this.weightDisplayUnit,
    this.baseOriginalPrice,
    this.baseOfferPrice,
    this.weightPriceRounding = PromoPriceRounding.none,
    this.customImages = const [],
    this.cardOffsetX = 0,
    this.cardOffsetY = 0,
    this.priceTag,
    this.showCardFrame,
    this.rectX,
    this.rectY,
    this.rectW,
    this.rectH,
    this.baseRefW,
    this.baseRefH,
    this.isManualItem = false,
  });

  /// Absolute card box on the full page (fractions of page width / height).
  /// Null until the page grid is materialised once; afterwards the only
  /// source of the card's position and size.
  final double? rectX;
  final double? rectY;
  final double? rectW;
  final double? rectH;

  /// Box the card content is laid out in at 100% (fractions of the page).
  final double? baseRefW;
  final double? baseRefH;

  /// Studio-only card added with «إضافة صنف يدوي». Missing on older saves.
  final bool isManualItem;

  bool get hasRect =>
      rectX != null &&
      rectY != null &&
      rectW != null &&
      rectH != null &&
      rectW! > 0 &&
      rectH! > 0;

  /// «إخفاء إطار الكارت»: alse drops the outer box (fill, border, shadow)
  /// even on a white-card page, 	rue forces a frame on a transparent page,
  /// null follows the page card surface.
  final bool? showCardFrame;

  /// Colours, digits, gap, layout and rotation of the price tag; null keeps
  /// the preset look.
  final PromoPriceTagStyle? priceTag;

  /// Free nudge of the whole card in the normal grid, as fractions of the
  /// page width / height («✥ تحريك الكارت»).
  final double cardOffsetX;
  final double cardOffsetY;

  bool get hasCardOffset => cardOffsetX != 0 || cardOffsetY != 0;

  /// User photos for the whole card (pasted / uploaded). When non-empty the
  /// card shows only these: no app photos, merged art, or placeholders.
  final List<Uint8List> customImages;

  /// [customImages], or the legacy single [customImageBytes].
  List<Uint8List> get cardImages {
    if (customImages.isNotEmpty) return customImages;
    final legacy = customImageBytes;
    return legacy != null && legacy.isNotEmpty ? [legacy] : const [];
  }

  /// Null follows the page «إظهار شارات الأوزان» switch.
  final bool? showWeightBadge;

  /// Null fields follow the page weight badge settings.
  final PromoWeightBadgeShape? weightBadgeShape;
  final PromoWeightBadgeCorner? weightBadgePosition;
  final double? weightBadgeScale;
  final Color? weightBadgeColor;

  /// Weight badge drag offset in card pixels.
  final double weightOffsetX;
  final double weightOffsetY;

  /// Weighted pricing: printed prices are the 1 KG base ÷ unit divisor.
  final PromoWeightUnit? weightDisplayUnit;
  final double? baseOriginalPrice;
  final double? baseOfferPrice;
  final PromoPriceRounding weightPriceRounding;

  /// Photo pan inside the card, as a fraction of the photo box (−0.6…0.6).
  final double imageOffsetX;
  final double imageOffsetY;

  /// Photo rotation in degrees.
  final double imageRotation;

  /// Price tag drag offset in card pixels, and its own size (0.5…2.0).
  final double priceOffsetX;
  final double priceOffsetY;
  final double priceScale;

  final double? titleFontSize;
  final bool? titleBold;

  /// `start` / `center` / `end`; null = centered.
  final String? titleAlign;
  final int? titleMaxLines;
  final Color? titleColor;

  /// Title above the photo instead of below it.
  final bool titleOnTop;

  /// Currency printed on the price tag: `EGP`, `ج.م`, or `none`.
  final String? currency;

  /// Custom weight badge text (replaces the auto-detected one).
  final String? weightText;

  /// Merged card: variant ids whose photo is hidden on the card.
  final List<String> hiddenVariantIds;

  /// Pasted image link replacing the product photo.
  final String? imageUrl;

  /// Bento grid span in cells.
  final int? colSpan;
  final int? rowSpan;

  /// Freeform placement as fractions of the page grid area.
  final double? freeX;
  final double? freeY;
  final double? freeW;
  final double? freeH;

  bool get hasFreePlacement =>
      freeX != null && freeY != null && freeW != null && freeH != null;

  final String? displayName;
  final String? ribbon;
  final bool hideOldPrice;
  final bool hideDiscountBadge;
  final bool hideWeightPill;
  final Uint8List? customImageBytes;

  /// Edge-flood white-bg removal result used for merged variant art.
  final Uint8List? cutoutBytes;
  final double imageZoom;
  final bool hero;

  /// Custom card fill; null keeps the default white card.
  final Color? cardBgColor;

  /// `true` = 3D pop-out, `false` = recessed, `null` = normal scale.
  final bool? isPoppedOut;

  /// Outer card frame only. Null follows the global `حجم الكارت`.
  final double? cardScale;
  final PromoPriceBadgeStyle? priceBadgeStyle;
  final PromoPriceBadgePosition? priceBadgePosition;

  /// `true` force HOT PRICE, `false` hide it, null follows the 30% rule.
  final bool? hotPrice;

  /// Null follows the studio-wide seasonal decoration.
  final PromoSeasonalBadgeDecor? seasonalDecor;

  PromoItemOverride copyWith({
    String? displayName,
    String? ribbon,
    bool? hideOldPrice,
    bool? hideDiscountBadge,
    bool? hideWeightPill,
    Uint8List? customImageBytes,
    Uint8List? cutoutBytes,
    double? imageZoom,
    bool? hero,
    Color? cardBgColor,
    bool? isPoppedOut,
    double? cardScale,
    PromoPriceBadgeStyle? priceBadgeStyle,
    PromoPriceBadgePosition? priceBadgePosition,
    bool? hotPrice,
    PromoSeasonalBadgeDecor? seasonalDecor,
    double? imageOffsetX,
    double? imageOffsetY,
    double? imageRotation,
    double? priceOffsetX,
    double? priceOffsetY,
    double? priceScale,
    double? titleFontSize,
    bool? titleBold,
    String? titleAlign,
    int? titleMaxLines,
    Color? titleColor,
    bool? titleOnTop,
    String? currency,
    String? weightText,
    List<String>? hiddenVariantIds,
    String? imageUrl,
    int? colSpan,
    int? rowSpan,
    double? freeX,
    double? freeY,
    double? freeW,
    double? freeH,
    bool? showWeightBadge,
    PromoWeightBadgeShape? weightBadgeShape,
    PromoWeightBadgeCorner? weightBadgePosition,
    double? weightOffsetX,
    double? weightOffsetY,
    double? weightBadgeScale,
    Color? weightBadgeColor,
    PromoWeightUnit? weightDisplayUnit,
    double? baseOriginalPrice,
    double? baseOfferPrice,
    PromoPriceRounding? weightPriceRounding,
    List<Uint8List>? customImages,
    double? cardOffsetX,
    double? cardOffsetY,
    PromoPriceTagStyle? priceTag,
    bool? showCardFrame,
    double? rectX,
    double? rectY,
    double? rectW,
    double? rectH,
    double? baseRefW,
    double? baseRefH,
    bool? isManualItem,
    bool clearRect = false,
    bool clearShowCardFrame = false,
    bool clearPriceTag = false,
    bool clearShowWeightBadge = false,
    bool clearWeightBadgeStyle = false,
    bool clearWeightPricing = false,
    bool clearTitleStyle = false,
    bool clearCurrency = false,
    bool clearWeightText = false,
    bool clearImageUrl = false,
    bool clearSpan = false,
    bool clearFree = false,
    bool clearName = false,
    bool clearRibbon = false,
    bool clearImage = false,
    bool clearCutout = false,
    bool clearCardBg = false,
    bool clearPopOut = false,
    bool clearCardScale = false,
    bool clearPriceBadgeStyle = false,
    bool clearPriceBadgePosition = false,
    bool clearHotPrice = false,
    bool clearSeasonalDecor = false,
  }) {
    return PromoItemOverride(
      displayName: clearName ? null : (displayName ?? this.displayName),
      ribbon: clearRibbon ? null : (ribbon ?? this.ribbon),
      hideOldPrice: hideOldPrice ?? this.hideOldPrice,
      hideDiscountBadge: hideDiscountBadge ?? this.hideDiscountBadge,
      hideWeightPill: hideWeightPill ?? this.hideWeightPill,
      customImageBytes:
          clearImage ? null : (customImageBytes ?? this.customImageBytes),
      cutoutBytes: clearCutout ? null : (cutoutBytes ?? this.cutoutBytes),
      imageZoom: imageZoom ?? this.imageZoom,
      hero: hero ?? this.hero,
      cardBgColor: clearCardBg ? null : (cardBgColor ?? this.cardBgColor),
      isPoppedOut: clearPopOut ? null : (isPoppedOut ?? this.isPoppedOut),
      cardScale: clearCardScale ? null : (cardScale ?? this.cardScale),
      priceBadgeStyle: clearPriceBadgeStyle
          ? null
          : (priceBadgeStyle ?? this.priceBadgeStyle),
      priceBadgePosition: clearPriceBadgePosition
          ? null
          : (priceBadgePosition ?? this.priceBadgePosition),
      hotPrice: clearHotPrice ? null : (hotPrice ?? this.hotPrice),
      seasonalDecor: clearSeasonalDecor
          ? null
          : (seasonalDecor ?? this.seasonalDecor),
      imageOffsetX: imageOffsetX ?? this.imageOffsetX,
      imageOffsetY: imageOffsetY ?? this.imageOffsetY,
      imageRotation: imageRotation ?? this.imageRotation,
      priceOffsetX: priceOffsetX ?? this.priceOffsetX,
      priceOffsetY: priceOffsetY ?? this.priceOffsetY,
      priceScale: priceScale ?? this.priceScale,
      titleFontSize:
          clearTitleStyle ? null : (titleFontSize ?? this.titleFontSize),
      titleBold: clearTitleStyle ? null : (titleBold ?? this.titleBold),
      titleAlign: clearTitleStyle ? null : (titleAlign ?? this.titleAlign),
      titleMaxLines:
          clearTitleStyle ? null : (titleMaxLines ?? this.titleMaxLines),
      titleColor: clearTitleStyle ? null : (titleColor ?? this.titleColor),
      titleOnTop: clearTitleStyle ? false : (titleOnTop ?? this.titleOnTop),
      currency: clearCurrency ? null : (currency ?? this.currency),
      weightText: clearWeightText ? null : (weightText ?? this.weightText),
      hiddenVariantIds: hiddenVariantIds ?? this.hiddenVariantIds,
      imageUrl: clearImageUrl ? null : (imageUrl ?? this.imageUrl),
      colSpan: clearSpan ? null : (colSpan ?? this.colSpan),
      rowSpan: clearSpan ? null : (rowSpan ?? this.rowSpan),
      freeX: clearFree ? null : (freeX ?? this.freeX),
      freeY: clearFree ? null : (freeY ?? this.freeY),
      freeW: clearFree ? null : (freeW ?? this.freeW),
      freeH: clearFree ? null : (freeH ?? this.freeH),
      showWeightBadge: clearShowWeightBadge
          ? null
          : (showWeightBadge ?? this.showWeightBadge),
      weightBadgeShape: clearWeightBadgeStyle
          ? null
          : (weightBadgeShape ?? this.weightBadgeShape),
      weightBadgePosition: clearWeightBadgeStyle
          ? null
          : (weightBadgePosition ?? this.weightBadgePosition),
      weightOffsetX: weightOffsetX ?? this.weightOffsetX,
      weightOffsetY: weightOffsetY ?? this.weightOffsetY,
      weightBadgeScale: clearWeightBadgeStyle
          ? null
          : (weightBadgeScale ?? this.weightBadgeScale),
      weightBadgeColor: clearWeightBadgeStyle
          ? null
          : (weightBadgeColor ?? this.weightBadgeColor),
      weightDisplayUnit: clearWeightPricing
          ? null
          : (weightDisplayUnit ?? this.weightDisplayUnit),
      baseOriginalPrice: clearWeightPricing
          ? null
          : (baseOriginalPrice ?? this.baseOriginalPrice),
      baseOfferPrice:
          clearWeightPricing ? null : (baseOfferPrice ?? this.baseOfferPrice),
      weightPriceRounding: clearWeightPricing
          ? PromoPriceRounding.none
          : (weightPriceRounding ?? this.weightPriceRounding),
      customImages: customImages ?? this.customImages,
      cardOffsetX: (cardOffsetX ?? this.cardOffsetX).clamp(-1.0, 1.0),
      cardOffsetY: (cardOffsetY ?? this.cardOffsetY).clamp(-1.0, 1.0),
      priceTag: clearPriceTag ? null : (priceTag ?? this.priceTag),
      showCardFrame:
          clearShowCardFrame ? null : (showCardFrame ?? this.showCardFrame),
      rectX: clearRect ? null : (rectX ?? this.rectX),
      rectY: clearRect ? null : (rectY ?? this.rectY),
      rectW: clearRect ? null : (rectW ?? this.rectW),
      rectH: clearRect ? null : (rectH ?? this.rectH),
      baseRefW: clearRect ? null : (baseRefW ?? this.baseRefW),
      baseRefH: clearRect ? null : (baseRefH ?? this.baseRefH),
      isManualItem: isManualItem ?? this.isManualItem,
    );
  }

  Map<String, dynamic> toJson() => {
        if (showCardFrame != null) 'showCardFrameOverride': showCardFrame,
        if (hasRect) ...{
          'rectX': rectX,
          'rectY': rectY,
          'rectW': rectW,
          'rectH': rectH,
          if (baseRefW != null) 'baseRefW': baseRefW,
          if (baseRefH != null) 'baseRefH': baseRefH,
        },
        if (priceTag != null && !priceTag!.isDefault)
          'priceTagStyle': priceTag!.toJson(),
        if (cardOffsetX != 0) 'cardOffsetX': cardOffsetX,
        if (cardOffsetY != 0) 'cardOffsetY': cardOffsetY,
        if (imageOffsetX != 0) 'imageOffsetX': imageOffsetX,
        if (imageOffsetY != 0) 'imageOffsetY': imageOffsetY,
        if (imageRotation != 0) 'imageRotation': imageRotation,
        if (priceOffsetX != 0) 'priceOffsetX': priceOffsetX,
        if (priceOffsetY != 0) 'priceOffsetY': priceOffsetY,
        if (priceScale != 1) 'priceScale': priceScale,
        if (titleFontSize != null) 'titleFontSize': titleFontSize,
        if (titleBold != null) 'titleBold': titleBold,
        if (titleAlign != null) 'titleAlign': titleAlign,
        if (titleMaxLines != null) 'titleMaxLines': titleMaxLines,
        if (titleColor != null) 'titleColor': titleColor!.toARGB32(),
        if (titleOnTop) 'titleOnTop': true,
        if (currency != null) 'currency': currency,
        if (weightText != null) 'weightText': weightText,
        if (hiddenVariantIds.isNotEmpty) 'hiddenVariantIds': hiddenVariantIds,
        if (imageUrl != null) 'imageUrl': imageUrl,
        if (colSpan != null) 'colSpan': colSpan,
        if (rowSpan != null) 'rowSpan': rowSpan,
        if (freeX != null) 'freeX': freeX,
        if (freeY != null) 'freeY': freeY,
        if (freeW != null) 'freeW': freeW,
        if (freeH != null) 'freeH': freeH,
        if (displayName != null) 'displayName': displayName,
        if (ribbon != null) 'ribbon': ribbon,
        'hideOldPrice': hideOldPrice,
        'hideDiscountBadge': hideDiscountBadge,
        'hideWeightPill': hideWeightPill,
        if (customImageBytes != null)
          'customImageB64': base64Encode(customImageBytes!),
        if (cutoutBytes != null) 'cutoutB64': base64Encode(cutoutBytes!),
        'imageZoom': imageZoom,
        'hero': hero,
        if (cardBgColor != null) 'cardBgColor': cardBgColor!.toARGB32(),
        if (isPoppedOut != null) 'isPoppedOut': isPoppedOut,
        if (cardScale != null) 'cardScale': cardScale,
        if (priceBadgeStyle != null) 'priceBadgeStyle': priceBadgeStyle!.name,
        if (priceBadgePosition != null)
          'priceBadgePosition': priceBadgePosition!.name,
        if (hotPrice != null) 'hotPrice': hotPrice,
        if (seasonalDecor != null) 'seasonalDecor': seasonalDecor!.name,
        if (showWeightBadge != null) 'showWeightBadge': showWeightBadge,
        if (weightBadgeShape != null)
          'weightBadgeShape': weightBadgeShape!.name,
        if (weightBadgePosition != null)
          'weightBadgePosition': weightBadgePosition!.name,
        if (weightOffsetX != 0) 'weightOffsetX': weightOffsetX,
        if (weightOffsetY != 0) 'weightOffsetY': weightOffsetY,
        if (weightBadgeScale != null) 'weightBadgeScale': weightBadgeScale,
        if (weightBadgeColor != null)
          'weightBadgeColor': weightBadgeColor!.toARGB32(),
        if (weightDisplayUnit != null)
          'weightDisplayUnit': weightDisplayUnit!.name,
        if (baseOriginalPrice != null) 'baseOriginalPrice': baseOriginalPrice,
        if (baseOfferPrice != null) 'baseOfferPrice': baseOfferPrice,
        if (weightPriceRounding != PromoPriceRounding.none)
          'weightPriceRounding': weightPriceRounding.name,
        if (customImages.isNotEmpty)
          'customImagesB64': [for (final b in customImages) base64Encode(b)],
        if (isManualItem) 'isManualItem': true,
      };

  factory PromoItemOverride.fromJson(Map<String, dynamic> json) {
    Uint8List? img;
    final b64 = json['customImageB64']?.toString();
    if (b64 != null && b64.isNotEmpty) {
      try {
        img = base64Decode(b64);
      } catch (_) {}
    }
    Uint8List? cutout;
    final cutB64 = json['cutoutB64']?.toString();
    if (cutB64 != null && cutB64.isNotEmpty) {
      try {
        cutout = base64Decode(cutB64);
      } catch (_) {}
    }
    Color? cardBg;
    final rawBg = json['cardBgColor'];
    if (rawBg is int) {
      cardBg = Color(rawBg);
    } else if (rawBg is num) {
      cardBg = Color(rawBg.toInt());
    }
    bool? popOut;
    if (json.containsKey('isPoppedOut')) {
      popOut = json['isPoppedOut'] == true;
      if (json['isPoppedOut'] == false) popOut = false;
    }
    return PromoItemOverride(
      displayName: json['displayName']?.toString(),
      ribbon: json['ribbon']?.toString(),
      hideOldPrice: json['hideOldPrice'] == true,
      hideDiscountBadge: json['hideDiscountBadge'] == true,
      hideWeightPill: json['hideWeightPill'] == true,
      customImageBytes: img,
      cutoutBytes: cutout,
      imageZoom: _finiteRange(json['imageZoom'], 1.0, 0.5, 2.5),
      imageOffsetX: _finiteRange(json['imageOffsetX'], 0, -0.6, 0.6),
      imageOffsetY: _finiteRange(json['imageOffsetY'], 0, -0.6, 0.6),
      imageRotation: _finiteRange(json['imageRotation'], 0, -180, 180),
      priceOffsetX: _finiteRange(json['priceOffsetX'], 0, -400, 400),
      priceOffsetY: _finiteRange(json['priceOffsetY'], 0, -400, 400),
      priceScale: _finiteRange(json['priceScale'], 1, 0.5, 2.5),
      titleFontSize: json['titleFontSize'] == null
          ? null
          : _finiteRange(json['titleFontSize'], 15, 8, 40),
      titleBold: json['titleBold'] is bool ? json['titleBold'] as bool : null,
      titleAlign: json['titleAlign']?.toString(),
      titleMaxLines: (json['titleMaxLines'] as num?)?.toInt().clamp(1, 4),
      titleColor: json['titleColor'] is num
          ? Color((json['titleColor'] as num).toInt())
          : null,
      titleOnTop: json['titleOnTop'] == true,
      currency: json['currency']?.toString(),
      weightText: json['weightText']?.toString(),
      hiddenVariantIds: [
        for (final id in (json['hiddenVariantIds'] as List? ?? const []))
          '$id',
      ],
      imageUrl: json['imageUrl']?.toString(),
      colSpan: (json['colSpan'] as num?)?.toInt().clamp(1, 12),
      rowSpan: (json['rowSpan'] as num?)?.toInt().clamp(1, 6),
      freeX: _optFraction(json['freeX']),
      freeY: _optFraction(json['freeY']),
      freeW: _optFraction(json['freeW']),
      freeH: _optFraction(json['freeH']),
      hero: json['hero'] == true,
      cardBgColor: cardBg,
      showCardFrame: json['showCardFrameOverride'] is bool
          ? json['showCardFrameOverride'] as bool
          : null,
      isPoppedOut: popOut,
      cardScale: _finiteCardScale(json['cardScale']),
      priceBadgeStyle: json['priceBadgeStyle'] == null
          ? null
          : PromoPriceBadgeStyle.parse(json['priceBadgeStyle']?.toString()),
      priceBadgePosition: json['priceBadgePosition'] == null
          ? null
          : PromoPriceBadgePosition.parse(
              json['priceBadgePosition']?.toString(),
            ),
      hotPrice: json.containsKey('hotPrice')
          ? json['hotPrice'] == true
          : null,
      seasonalDecor: json['seasonalDecor'] == null
          ? null
          : PromoSeasonalBadgeDecor.parse(json['seasonalDecor']?.toString()),
      showWeightBadge: json['showWeightBadge'] is bool
          ? json['showWeightBadge'] as bool
          : null,
      weightBadgeShape: PromoWeightBadgeShape.tryParse(json['weightBadgeShape']),
      weightBadgePosition:
          PromoWeightBadgeCorner.tryParse(json['weightBadgePosition']),
      weightOffsetX: _finiteRange(json['weightOffsetX'], 0, -400, 400),
      weightOffsetY: _finiteRange(json['weightOffsetY'], 0, -400, 400),
      weightBadgeScale: json['weightBadgeScale'] == null
          ? null
          : _finiteRange(json['weightBadgeScale'], 1, 0.5, 2.0),
      weightBadgeColor: json['weightBadgeColor'] is num
          ? Color((json['weightBadgeColor'] as num).toInt())
          : null,
      weightDisplayUnit: PromoWeightUnit.tryParse(json['weightDisplayUnit']),
      baseOriginalPrice: _optPrice(json['baseOriginalPrice']),
      baseOfferPrice: _optPrice(json['baseOfferPrice']),
      weightPriceRounding:
          PromoPriceRounding.parse(json['weightPriceRounding']),
      customImages: _decodeImages(json['customImagesB64']),
      cardOffsetX: _finiteRange(json['cardOffsetX'], 0, -1, 1),
      cardOffsetY: _finiteRange(json['cardOffsetY'], 0, -1, 1),
      priceTag: PromoPriceTagStyle.fromJson(json['priceTagStyle']),
      rectX: _optFraction(json['rectX']),
      rectY: _optFraction(json['rectY']),
      rectW: _optFraction(json['rectW']),
      rectH: _optFraction(json['rectH']),
      baseRefW: _optFraction(json['baseRefW']),
      baseRefH: _optFraction(json['baseRefH']),
      isManualItem: json['isManualItem'] == true,
    );
  }

  /// Base64 strings, with or without a `data:image/...;base64,` prefix.
  static List<Uint8List> _decodeImages(Object? raw) {
    if (raw is! List) return const [];
    final out = <Uint8List>[];
    for (final item in raw) {
      var s = item?.toString() ?? '';
      final comma = s.indexOf(',');
      if (s.startsWith('data:') && comma > 0) s = s.substring(comma + 1);
      if (s.isEmpty) continue;
      try {
        out.add(base64Decode(s));
      } catch (_) {}
    }
    return out;
  }

  static double? _optPrice(Object? raw) {
    if (raw is! num) return null;
    final v = raw.toDouble();
    return v.isFinite && v >= 0 ? v : null;
  }
}

/// Per-theme visual customization persisted in localStorage.
class PromoThemeCustomization {
  const PromoThemeCustomization({
    this.headerBytes,
    this.footerBytes,
    this.primary,
    this.accent,
    this.backgroundStyle = PromoPageBackgroundStyle.pureWhite,
    this.backgroundBytes,
    this.bannerText,
  });

  final Uint8List? headerBytes;
  final Uint8List? footerBytes;
  final Color? primary;
  final Color? accent;
  final PromoPageBackgroundStyle backgroundStyle;
  final Uint8List? backgroundBytes;
  final String? bannerText;

  PromoThemeCustomization copyWith({
    Uint8List? headerBytes,
    Uint8List? footerBytes,
    Color? primary,
    Color? accent,
    PromoPageBackgroundStyle? backgroundStyle,
    Uint8List? backgroundBytes,
    String? bannerText,
    bool clearHeader = false,
    bool clearFooter = false,
    bool clearPrimary = false,
    bool clearAccent = false,
    bool clearBackground = false,
    bool clearBanner = false,
  }) {
    return PromoThemeCustomization(
      headerBytes: clearHeader ? null : (headerBytes ?? this.headerBytes),
      footerBytes: clearFooter ? null : (footerBytes ?? this.footerBytes),
      primary: clearPrimary ? null : (primary ?? this.primary),
      accent: clearAccent ? null : (accent ?? this.accent),
      backgroundStyle: backgroundStyle ?? this.backgroundStyle,
      backgroundBytes:
          clearBackground ? null : (backgroundBytes ?? this.backgroundBytes),
      bannerText: clearBanner ? null : (bannerText ?? this.bannerText),
    );
  }

  Map<String, dynamic> toJson() => {
        if (headerBytes != null) 'headerB64': base64Encode(headerBytes!),
        if (footerBytes != null) 'footerB64': base64Encode(footerBytes!),
        if (primary != null) 'primary': primary!.toARGB32(),
        if (accent != null) 'accent': accent!.toARGB32(),
        'backgroundStyle': backgroundStyle.name,
        if (backgroundBytes != null)
          'backgroundB64': base64Encode(backgroundBytes!),
        if (bannerText != null) 'bannerText': bannerText,
      };

  factory PromoThemeCustomization.fromJson(Map<String, dynamic> json) {
    Uint8List? decode(String key) {
      final raw = json[key]?.toString();
      if (raw == null || raw.isEmpty) return null;
      try {
        return base64Decode(raw);
      } catch (_) {
        return null;
      }
    }

    Color? color(String key) {
      final v = json[key];
      if (v is int) return Color(v);
      if (v is num) return Color(v.toInt());
      return null;
    }

    final bgName = json['backgroundStyle']?.toString();
    final bg = PromoPageBackgroundStyle.values.firstWhere(
      (e) => e.name == bgName,
      orElse: () => PromoPageBackgroundStyle.pureWhite,
    );

    return PromoThemeCustomization(
      headerBytes: decode('headerB64'),
      footerBytes: decode('footerB64'),
      primary: color('primary'),
      accent: color('accent'),
      backgroundStyle: bg,
      backgroundBytes: decode('backgroundB64'),
      bannerText: json['bannerText']?.toString(),
    );
  }
}

/// Global / default style sliders for the studio.
class PromoStudioStyleSettings {
  const PromoStudioStyleSettings({
    this.imageScale = 1.0,
    this.nameFontSize = 15.0,
    this.priceBadgeScale = 1.0,
    this.cardScale = 1.0,
    this.gridGap = PromoGridGap.normal,
    this.priceBadgeStyle = PromoPriceBadgeStyle.yellowBlueSplit,
    this.priceBadgePosition = PromoPriceBadgePosition.topLeft,
    this.seasonalDecor = PromoSeasonalBadgeDecor.none,
    this.layout = PromoFlyerLayout.standard9,
    this.bleedFit = PromoBleedFit.fill,
  });

  final double imageScale; // 0.75–1.30
  final double nameFontSize; // 11–20
  final double priceBadgeScale; // 0.80–1.30

  /// Outer card frame only. Does not scale the photo, title, or price tag.
  final double cardScale; // 0.65–1.50
  final PromoGridGap gridGap;
  final PromoPriceBadgeStyle priceBadgeStyle;
  final PromoPriceBadgePosition priceBadgePosition;
  final PromoSeasonalBadgeDecor seasonalDecor;
  final PromoFlyerLayout layout;
  final PromoBleedFit bleedFit;

  PromoStudioStyleSettings copyWith({
    double? imageScale,
    double? nameFontSize,
    double? priceBadgeScale,
    double? cardScale,
    PromoGridGap? gridGap,
    PromoPriceBadgeStyle? priceBadgeStyle,
    PromoPriceBadgePosition? priceBadgePosition,
    PromoSeasonalBadgeDecor? seasonalDecor,
    PromoFlyerLayout? layout,
    PromoBleedFit? bleedFit,
  }) {
    return PromoStudioStyleSettings(
      imageScale: imageScale ?? this.imageScale,
      nameFontSize: nameFontSize ?? this.nameFontSize,
      priceBadgeScale: priceBadgeScale ?? this.priceBadgeScale,
      cardScale: cardScale ?? this.cardScale,
      gridGap: gridGap ?? this.gridGap,
      priceBadgeStyle: priceBadgeStyle ?? this.priceBadgeStyle,
      priceBadgePosition: priceBadgePosition ?? this.priceBadgePosition,
      seasonalDecor: seasonalDecor ?? this.seasonalDecor,
      layout: layout ?? this.layout,
      bleedFit: bleedFit ?? this.bleedFit,
    );
  }

  Map<String, dynamic> toJson() => {
        'imageScale': imageScale,
        'nameFontSize': nameFontSize,
        'priceBadgeScale': priceBadgeScale,
        'cardScale': cardScale,
        'gridGap': gridGap.name,
        'priceBadgeStyle': priceBadgeStyle.name,
        'priceBadgePosition': priceBadgePosition.name,
        'seasonalDecor': seasonalDecor.name,
        'layout': layout.name,
        'bleedFit': bleedFit.name,
      };

  factory PromoStudioStyleSettings.fromJson(Map<String, dynamic> json) {
    PromoGridGap gap = PromoGridGap.normal;
    for (final g in PromoGridGap.values) {
      if (g.name == json['gridGap']) gap = g;
    }
    final badge = PromoPriceBadgeStyle.parse(json['priceBadgeStyle']?.toString());
    final badgePosition =
        PromoPriceBadgePosition.parse(json['priceBadgePosition']?.toString());
    PromoFlyerLayout layout = PromoFlyerLayout.standard9;
    for (final l in PromoFlyerLayout.values) {
      if (l.name == json['layout']) layout = l;
    }
    PromoBleedFit bleed = PromoBleedFit.fill;
    for (final f in PromoBleedFit.values) {
      if (f.name == json['bleedFit']) bleed = f;
    }
    return PromoStudioStyleSettings(
      imageScale: _finiteRange(json['imageScale'], 1.0, 0.75, 1.30),
      nameFontSize: _finiteRange(json['nameFontSize'], 15.0, 11.0, 20.0),
      priceBadgeScale: _finiteRange(json['priceBadgeScale'], 1.0, 0.80, 1.30),
      cardScale: _finiteRange(json['cardScale'], 1.0, 0.65, 1.50),
      gridGap: gap,
      priceBadgeStyle: badge,
      priceBadgePosition: badgePosition,
      seasonalDecor: PromoSeasonalBadgeDecor.parse(
        json['seasonalDecor']?.toString(),
      ),
      layout: layout,
      bleedFit: bleed,
    );
  }
}

/// localStorage persistence for theme customizations + studio style presets.
abstract final class PromoMagazineStudioStore {
  static const _themePrefix = 'promo_magazine.theme_custom.';
  static const _styleKey = 'promo_magazine.studio_style_v1';
  static const _activeThemeKey = 'promo_magazine.active_theme';
  static const _savedPagesKey = 'promo_magazine.saved_pages_v1';
  static const _overridesKey = 'promo_magazine.item_overrides_v1';

  static String themeKey(String themeId) => '$_themePrefix$themeId';

  static Future<PromoThemeCustomization> loadTheme(String themeId) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(themeKey(themeId));
    if (raw == null || raw.isEmpty) return const PromoThemeCustomization();
    try {
      final map = jsonDecode(raw);
      if (map is Map<String, dynamic>) {
        return PromoThemeCustomization.fromJson(map);
      }
      if (map is Map) {
        return PromoThemeCustomization.fromJson(
          Map<String, dynamic>.from(map),
        );
      }
    } catch (_) {}
    return const PromoThemeCustomization();
  }

  static Future<void> saveTheme(
    String themeId,
    PromoThemeCustomization custom,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(themeKey(themeId), jsonEncode(custom.toJson()));
  }

  static Future<void> resetTheme(String themeId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(themeKey(themeId));
  }

  static Future<PromoStudioStyleSettings> loadStyle() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_styleKey);
    if (raw == null || raw.isEmpty) return const PromoStudioStyleSettings();
    try {
      final map = jsonDecode(raw);
      if (map is Map) {
        return PromoStudioStyleSettings.fromJson(
          Map<String, dynamic>.from(map),
        );
      }
    } catch (_) {}
    return const PromoStudioStyleSettings();
  }

  static Future<void> saveStyle(PromoStudioStyleSettings style) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_styleKey, jsonEncode(style.toJson()));
  }

  /// Per-card studio choices (scale, badge, seasonal decor). Image bytes stay
  /// in the session so localStorage is not filled with product photos.
  static Future<Map<String, PromoItemOverride>> loadOverrides() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_overridesKey);
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      final out = <String, PromoItemOverride>{};
      decoded.forEach((key, value) {
        if (value is Map) {
          out[key.toString()] = PromoItemOverride.fromJson(
            Map<String, dynamic>.from(value),
          );
        }
      });
      return out;
    } catch (_) {
      return const {};
    }
  }

  static Future<void> saveOverrides(
    Map<String, PromoItemOverride> overrides,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = <String, dynamic>{};
    overrides.forEach((id, override) {
      final json = override.toJson()
        ..remove('customImageB64')
        ..remove('customImagesB64')
        ..remove('cutoutB64');
      if (json.isNotEmpty) encoded[id] = json;
    });
    await prefs.setString(_overridesKey, jsonEncode(encoded));
  }

  static Future<String?> loadActiveThemeId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_activeThemeKey);
  }

  static Future<void> saveActiveThemeId(String themeId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_activeThemeKey, themeId);
  }

  static Future<Set<String>> loadSavedPages() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_savedPagesKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final list = jsonDecode(raw);
      if (list is List) return {for (final item in list) '$item'};
    } catch (_) {}
    return {};
  }

  static Future<void> saveSavedPages(Set<String> keys) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_savedPagesKey, jsonEncode(keys.toList()..sort()));
  }
}

/// Ribbon presets for magazine-only item stickers.
const promoItemRibbonPresets = <String>[
  'عرض حصري',
  'كمية محدودة',
  'الأكثر مبيعاً',
  'عرض اليوم',
];
