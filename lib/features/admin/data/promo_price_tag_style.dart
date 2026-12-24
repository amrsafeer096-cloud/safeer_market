import 'dart:ui' show Color;

/// How the old (struck) and offer prices stack inside a price tag.
enum PromoPriceTagLayout {
  vertical('عمودي (البدل فوق العرض)'),
  verticalReversed('عمودي معكوس (العرض فوق البدل)'),
  horizontal('أفقي (جنب بعض)');

  const PromoPriceTagLayout(this.label);
  final String label;

  static PromoPriceTagLayout? tryParse(Object? raw) {
    for (final v in values) {
      if (v.name == raw) return v;
    }
    return null;
  }
}

/// «سمك الخط» choices for price digits.
const promoPriceTagWeights = <(String, int)>[
  ('عادي', 400),
  ('متوسط', 600),
  ('عريض', 700),
  ('ثقيل جداً', 900),
];

/// Quick colours for price digits on supplier artwork.
const promoPriceTagSwatches = <(String, int)>[
  ('أبيض', 0xFFFFFFFF),
  ('أسود', 0xFF111827),
  ('بني غامق', 0xFF4E2A12),
  ('ذهبي', 0xFFD4A017),
  ('أحمر', 0xFFD32F2F),
  ('كحلي', 0xFF0B3D6E),
  ('أخضر', 0xFF15803D),
];

double _num(Object? raw, double fallback, double min, double max) {
  final v = raw is num ? raw.toDouble() : null;
  if (v == null || !v.isFinite) return fallback;
  return v.clamp(min, max);
}

Color? _color(Object? raw) => raw is num ? Color(raw.toInt()) : null;

/// Fine styling of one price tag (card badge or poster price stamp), on top
/// of its preset ([PromoPriceBadgeStyle]). Null / default fields keep the
/// preset's own look, so old projects render exactly as before.
class PromoPriceTagStyle {
  const PromoPriceTagStyle({
    this.offerColor,
    this.oldColor,
    this.strikeColor,
    this.bgColor,
    this.bg2Color,
    this.outlineColor,
    this.outlineWidth = 0,
    this.offerSize = 1,
    this.oldSize = 1,
    this.fontWeight,
    this.gap,
    this.layout,
    this.rotation = 0,
    this.hideOld = false,
  });

  static const none = PromoPriceTagStyle();

  static const minGap = -6.0;
  static const maxGap = 24.0;

  final Color? offerColor;
  final Color? oldColor;

  /// Strike line; null = [oldColor] when set, else the preset red.
  final Color? strikeColor;

  /// Box / split colours (ignored by «شفاف / أرقام فقط»).
  final Color? bgColor;
  final Color? bg2Color;

  /// Stroke around the digits (0 = none, up to 4 px).
  final Color? outlineColor;
  final double outlineWidth;

  /// Offer / old digit size factors (0.5–2).
  final double offerSize;
  final double oldSize;

  /// 400 / 600 / 700 / 900; null = preset (900).
  final int? fontWeight;

  /// Space between old and offer price in px (−6…24); null = preset.
  final double? gap;
  final PromoPriceTagLayout? layout;

  /// Degrees (−180…180).
  final double rotation;

  /// «إظهار سعر البدل المشطوب» off (stamps; cards use their own switch).
  final bool hideOld;

  bool get isDefault => toJson().isEmpty;

  PromoPriceTagStyle copyWith({
    Color? offerColor,
    Color? oldColor,
    Color? strikeColor,
    Color? bgColor,
    Color? bg2Color,
    Color? outlineColor,
    double? outlineWidth,
    double? offerSize,
    double? oldSize,
    int? fontWeight,
    double? gap,
    PromoPriceTagLayout? layout,
    double? rotation,
    bool? hideOld,
    bool clearOfferColor = false,
    bool clearOldColor = false,
    bool clearStrikeColor = false,
    bool clearBg = false,
    bool clearBg2 = false,
    bool clearOutline = false,
    bool clearFontWeight = false,
    bool clearGap = false,
    bool clearLayout = false,
  }) {
    return PromoPriceTagStyle(
      offerColor: clearOfferColor ? null : (offerColor ?? this.offerColor),
      oldColor: clearOldColor ? null : (oldColor ?? this.oldColor),
      strikeColor: clearStrikeColor ? null : (strikeColor ?? this.strikeColor),
      bgColor: clearBg ? null : (bgColor ?? this.bgColor),
      bg2Color: clearBg2 ? null : (bg2Color ?? this.bg2Color),
      outlineColor: clearOutline ? null : (outlineColor ?? this.outlineColor),
      outlineWidth: clearOutline
          ? 0
          : (outlineWidth ?? this.outlineWidth).clamp(0.0, 4.0),
      offerSize: (offerSize ?? this.offerSize).clamp(0.5, 2.0),
      oldSize: (oldSize ?? this.oldSize).clamp(0.5, 2.0),
      fontWeight: clearFontWeight ? null : (fontWeight ?? this.fontWeight),
      gap: clearGap ? null : (gap ?? this.gap)?.clamp(minGap, maxGap),
      layout: clearLayout ? null : (layout ?? this.layout),
      rotation: (rotation ?? this.rotation).clamp(-180.0, 180.0),
      hideOld: hideOld ?? this.hideOld,
    );
  }

  Map<String, dynamic> toJson() => {
        if (offerColor != null) 'offerTextColor': offerColor!.toARGB32(),
        if (oldColor != null) 'oldPriceTextColor': oldColor!.toARGB32(),
        if (strikeColor != null) 'strikethroughColor': strikeColor!.toARGB32(),
        if (bgColor != null) 'backgroundColor': bgColor!.toARGB32(),
        if (bg2Color != null) 'secondaryBackgroundColor': bg2Color!.toARGB32(),
        if (outlineColor != null && outlineWidth > 0) ...{
          'textOutlineColor': outlineColor!.toARGB32(),
          'textOutlineWidth': outlineWidth,
        },
        if (offerSize != 1) 'offerFontSize': offerSize,
        if (oldSize != 1) 'oldFontSize': oldSize,
        if (fontWeight != null) 'fontWeight': fontWeight,
        if (gap != null) 'priceGap': gap,
        if (layout != null) 'layoutDirection': layout!.name,
        if (rotation != 0) 'rotationDegrees': rotation,
        if (hideOld) 'showOldPrice': false,
      };

  static PromoPriceTagStyle? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final j = Map<String, dynamic>.from(raw);
    final weight = (j['fontWeight'] as num?)?.toInt();
    final style = PromoPriceTagStyle(
      offerColor: _color(j['offerTextColor']),
      oldColor: _color(j['oldPriceTextColor']),
      strikeColor: _color(j['strikethroughColor']),
      bgColor: _color(j['backgroundColor']),
      bg2Color: _color(j['secondaryBackgroundColor']),
      outlineColor: _color(j['textOutlineColor']),
      outlineWidth: _num(j['textOutlineWidth'], 0, 0, 4),
      offerSize: _num(j['offerFontSize'], 1, 0.5, 2),
      oldSize: _num(j['oldFontSize'], 1, 0.5, 2),
      fontWeight: weight == null ? null : weight.clamp(100, 900),
      gap:
          j['priceGap'] == null ? null : _num(j['priceGap'], 0, minGap, maxGap),
      layout: PromoPriceTagLayout.tryParse(j['layoutDirection']),
      rotation: _num(j['rotationDegrees'], 0, -180, 180),
      hideOld: j['showOldPrice'] == false,
    );
    return style.isDefault ? null : style;
  }
}
