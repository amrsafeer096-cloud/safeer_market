import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:shared_preferences/shared_preferences.dart';

import 'promo_magazine_studio_models.dart';

/// What a free layer draws on top of a magazine page.
enum PromoLayerKind {
  text('نص'),
  price('سعر حر'),
  image('صورة / شارة');

  const PromoLayerKind(this.label);
  final String label;
}

double _num(Object? raw, double fallback, double min, double max) {
  final value = raw is num ? raw.toDouble() : null;
  if (value == null || !value.isFinite) return fallback;
  return value.clamp(min, max);
}

/// A freely placed text / price stamp / image on one page. Position is the
/// layer centre as a fraction of the page; [width] is a fraction of the page
/// width (text box / image), price stamps size with [scale].
class PromoFreeLayer {
  const PromoFreeLayer({
    required this.id,
    required this.kind,
    this.x = 0.5,
    this.y = 0.5,
    this.width = 0.3,
    this.scale = 1,
    this.rotation = 0,
    this.text = '',
    this.fontSize = 28,
    this.color = const Color(0xFF0F172A),
    this.bold = true,
    this.bgColor,
    this.price,
    this.oldPrice,
    this.badgeStyle = PromoPriceBadgeStyle.yellowBlueSplit,
    this.currency,
    this.linkedProductId,
    this.imageBytes,
    this.tagStyle = PromoPriceTagStyle.none,
    this.transferred = false,
  });

  /// Price stamps: colours, digits, gap, layout (rotation is [rotation]).
  final PromoPriceTagStyle tagStyle;

  /// Linked stamp that moved its item off the original promo page («إزالة
  /// الأصناف المنقولة»). Deleting the stamp (or undo) brings the item back.
  final bool transferred;

  final String id;
  final PromoLayerKind kind;
  final double x;
  final double y;
  final double width;
  final double scale;

  /// Degrees.
  final double rotation;
  final String text;
  final double fontSize;
  final Color color;
  final bool bold;
  final Color? bgColor;
  final double? price;
  final double? oldPrice;
  final PromoPriceBadgeStyle badgeStyle;
  final String? currency;

  /// Price stamp copied from this magazine product; «تحديث الأسعار المرتبطة»
  /// refreshes [price] / [oldPrice] from it.
  final String? linkedProductId;
  final Uint8List? imageBytes;

  PromoFreeLayer copyWith({
    String? id,
    double? x,
    double? y,
    double? width,
    double? scale,
    double? rotation,
    String? text,
    double? fontSize,
    Color? color,
    bool? bold,
    Color? bgColor,
    double? price,
    double? oldPrice,
    PromoPriceBadgeStyle? badgeStyle,
    String? currency,
    String? linkedProductId,
    Uint8List? imageBytes,
    PromoPriceTagStyle? tagStyle,
    bool? transferred,
    bool clearBg = false,
    bool clearOldPrice = false,
    bool clearLink = false,
  }) {
    return PromoFreeLayer(
      id: id ?? this.id,
      kind: kind,
      x: x ?? this.x,
      y: y ?? this.y,
      width: width ?? this.width,
      scale: scale ?? this.scale,
      rotation: rotation ?? this.rotation,
      text: text ?? this.text,
      fontSize: fontSize ?? this.fontSize,
      color: color ?? this.color,
      bold: bold ?? this.bold,
      bgColor: clearBg ? null : (bgColor ?? this.bgColor),
      price: price ?? this.price,
      oldPrice: clearOldPrice ? null : (oldPrice ?? this.oldPrice),
      badgeStyle: badgeStyle ?? this.badgeStyle,
      currency: currency ?? this.currency,
      linkedProductId:
          clearLink ? null : (linkedProductId ?? this.linkedProductId),
      imageBytes: imageBytes ?? this.imageBytes,
      tagStyle: tagStyle ?? this.tagStyle,
      transferred: clearLink ? false : (transferred ?? this.transferred),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': kind.name,
        'x': x,
        'y': y,
        'width': width,
        'scale': scale,
        'rotation': rotation,
        if (text.isNotEmpty) 'text': text,
        'fontSize': fontSize,
        'color': color.toARGB32(),
        'bold': bold,
        if (bgColor != null) 'bgColor': bgColor!.toARGB32(),
        if (price != null) 'price': price,
        if (oldPrice != null) 'oldPrice': oldPrice,
        'badgeStyle': badgeStyle.name,
        if (currency != null) 'currency': currency,
        if (linkedProductId != null) 'linkedProductId': linkedProductId,
        if (imageBytes != null) 'imageB64': base64Encode(imageBytes!),
        if (!tagStyle.isDefault) 'priceTagStyle': tagStyle.toJson(),
        if (transferred) 'transferredFromSource': true,
      };

  static PromoFreeLayer? fromJson(Map<String, dynamic> json) {
    final id = json['id']?.toString();
    if (id == null || id.isEmpty) return null;
    var kind = PromoLayerKind.text;
    for (final k in PromoLayerKind.values) {
      if (k.name == json['kind']) kind = k;
    }
    Uint8List? bytes;
    final b64 = json['imageB64']?.toString();
    if (b64 != null && b64.isNotEmpty) {
      try {
        bytes = base64Decode(b64);
      } catch (_) {}
    }
    if (kind == PromoLayerKind.image && bytes == null) return null;
    return PromoFreeLayer(
      id: id,
      kind: kind,
      x: _num(json['x'], 0.5, -0.2, 1.2),
      y: _num(json['y'], 0.5, -0.2, 1.2),
      width: _num(json['width'], 0.3, 0.03, 1.5),
      scale: _num(json['scale'], 1, 0.3, 4),
      rotation: _num(json['rotation'], 0, -180, 180),
      text: json['text']?.toString() ?? '',
      fontSize: _num(json['fontSize'], 28, 6, 160),
      color: json['color'] is num
          ? Color((json['color'] as num).toInt())
          : const Color(0xFF0F172A),
      bold: json['bold'] != false,
      bgColor:
          json['bgColor'] is num ? Color((json['bgColor'] as num).toInt()) : null,
      price: (json['price'] as num?)?.toDouble(),
      oldPrice: (json['oldPrice'] as num?)?.toDouble(),
      badgeStyle: PromoPriceBadgeStyle.parse(json['badgeStyle']?.toString()),
      currency: json['currency']?.toString(),
      linkedProductId: json['linkedProductId']?.toString(),
      imageBytes: bytes,
      tagStyle: PromoPriceTagStyle.fromJson(json['priceTagStyle']) ??
          PromoPriceTagStyle.none,
      transferred: json['transferredFromSource'] == true &&
          json['linkedProductId'] != null,
    );
  }
}

/// localStorage draft of free layers and export-hidden pages, keyed by
/// magazine page index (same convention as the brand-ad page store).
abstract final class PromoFreeLayerStore {
  static const _layersKey = 'promo_magazine.page_layers_v1';
  static const _hiddenKey = 'promo_magazine.hidden_pages_v1';

  static Future<Map<int, List<PromoFreeLayer>>> loadLayers() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_layersKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final out = <int, List<PromoFreeLayer>>{};
      decoded.forEach((key, value) {
        final page = int.tryParse('$key');
        if (page == null || value is! List) return;
        final layers = <PromoFreeLayer>[
          for (final item in value)
            if (item is Map)
              if (PromoFreeLayer.fromJson(Map<String, dynamic>.from(item))
                  case final layer?)
                layer,
        ];
        if (layers.isNotEmpty) out[page] = layers;
      });
      return out;
    } catch (_) {
      return {};
    }
  }

  static Future<void> saveLayers(Map<int, List<PromoFreeLayer>> layers) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = <String, dynamic>{
      for (final entry in layers.entries)
        if (entry.value.isNotEmpty)
          '${entry.key}': [for (final l in entry.value) l.toJson()],
    };
    await prefs.setString(_layersKey, jsonEncode(encoded));
  }

  static Future<Set<int>> loadHidden() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_hiddenKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final list = jsonDecode(raw);
      if (list is List) {
        return {
          for (final v in list)
            if (int.tryParse('$v') case final i?) i,
        };
      }
    } catch (_) {}
    return {};
  }

  static Future<void> saveHidden(Set<int> pages) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_hiddenKey, jsonEncode(pages.toList()..sort()));
  }
}
