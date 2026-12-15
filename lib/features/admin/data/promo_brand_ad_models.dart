import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:shared_preferences/shared_preferences.dart';

/// Per-page supplier / brand co-op ad zone layout.
enum PromoBrandPageLayout {
  standardSafeer('صفحة مجلة قياسية (هيدر وفوتر سفير ماركت)'),
  fullBrand('صفحة كاملة لشركة'),
  halfHalf('نص صفحة لشركتين (50% علوي + 50% سفلي)'),
  quad2x2('ربع صفحة لـ 4 شركات (شبكة 2×2)'),
  hybridHalfQuarters('تخطيط مختلط: نص صفحة + ربعين');

  const PromoBrandPageLayout(this.label);
  final String label;

  bool get isBrandAd => this != standardSafeer;
}

enum PromoBrandZoneId {
  full,
  topHalf,
  bottomHalf,
  topStart,
  topEnd,
  bottomStart,
  bottomEnd,
  hybridHalf,
  hybridQ1,
  hybridQ2,
}

extension PromoBrandZoneIdX on PromoBrandZoneId {
  String get labelAr => switch (this) {
        PromoBrandZoneId.full => 'المنطقة الكاملة',
        PromoBrandZoneId.topHalf => 'النصف العلوي',
        PromoBrandZoneId.bottomHalf => 'النصف السفلي',
        PromoBrandZoneId.topStart => 'الربع العلوي يمين',
        PromoBrandZoneId.topEnd => 'الربع العلوي يسار',
        PromoBrandZoneId.bottomStart => 'الربع السفلي يمين',
        PromoBrandZoneId.bottomEnd => 'الربع السفلي يسار',
        PromoBrandZoneId.hybridHalf => 'النصف المختلط',
        PromoBrandZoneId.hybridQ1 => 'الربع المختلط 1',
        PromoBrandZoneId.hybridQ2 => 'الربع المختلط 2',
      };
}

List<PromoBrandZoneId> zonesForLayout(PromoBrandPageLayout layout) =>
    switch (layout) {
      PromoBrandPageLayout.standardSafeer => const [],
      PromoBrandPageLayout.fullBrand => const [PromoBrandZoneId.full],
      PromoBrandPageLayout.halfHalf => const [
          PromoBrandZoneId.topHalf,
          PromoBrandZoneId.bottomHalf,
        ],
      PromoBrandPageLayout.quad2x2 => const [
          PromoBrandZoneId.topStart,
          PromoBrandZoneId.topEnd,
          PromoBrandZoneId.bottomStart,
          PromoBrandZoneId.bottomEnd,
        ],
      PromoBrandPageLayout.hybridHalfQuarters => const [
          PromoBrandZoneId.hybridHalf,
          PromoBrandZoneId.hybridQ1,
          PromoBrandZoneId.hybridQ2,
        ],
    };

/// Normalized rect inside the A4 page (0–1).
({double left, double top, double width, double height}) zoneRect(
  PromoBrandPageLayout layout,
  PromoBrandZoneId zone,
) {
  switch (layout) {
    case PromoBrandPageLayout.standardSafeer:
      return (left: 0, top: 0, width: 1, height: 1);
    case PromoBrandPageLayout.fullBrand:
      return (left: 0, top: 0, width: 1, height: 1);
    case PromoBrandPageLayout.halfHalf:
      return zone == PromoBrandZoneId.topHalf
          ? (left: 0, top: 0, width: 1, height: 0.5)
          : (left: 0, top: 0.5, width: 1, height: 0.5);
    case PromoBrandPageLayout.quad2x2:
      return switch (zone) {
        PromoBrandZoneId.topStart =>
          (left: 0.5, top: 0, width: 0.5, height: 0.5),
        PromoBrandZoneId.topEnd => (left: 0, top: 0, width: 0.5, height: 0.5),
        PromoBrandZoneId.bottomStart =>
          (left: 0.5, top: 0.5, width: 0.5, height: 0.5),
        PromoBrandZoneId.bottomEnd =>
          (left: 0, top: 0.5, width: 0.5, height: 0.5),
        _ => (left: 0, top: 0, width: 1, height: 1),
      };
    case PromoBrandPageLayout.hybridHalfQuarters:
      return switch (zone) {
        PromoBrandZoneId.hybridHalf =>
          (left: 0, top: 0, width: 1, height: 0.5),
        PromoBrandZoneId.hybridQ1 =>
          (left: 0.5, top: 0.5, width: 0.5, height: 0.5),
        PromoBrandZoneId.hybridQ2 =>
          (left: 0, top: 0.5, width: 0.5, height: 0.5),
        _ => (left: 0, top: 0, width: 1, height: 1),
      };
  }
}

enum PromoZoneProductMode {
  cutout('صورة مفرغة + شارة سعر حرة'),
  boxedCard('كارت منتج كامل');

  const PromoZoneProductMode(this.label);
  final String label;
}

enum PromoZonePlacementMode {
  autoGrid('ترتيب تلقائي منتظم'),
  freeDrag('تحريك وتكبير حر');

  const PromoZonePlacementMode(this.label);
  final String label;
}

enum PromoZoneBgFit {
  fill('تعبئة كاملة بدون فراغات'),
  cover('تغطية'),
  contain('احتواء مع الحفاظ على النسبة');

  const PromoZoneBgFit(this.label);
  final String label;
}

enum PromoFloatingBadgeShape {
  pill('دائري / بيضاوي'),
  sharpRect('مستطيل حاد'),
  stamp('شارة طابع');

  const PromoFloatingBadgeShape(this.label);
  final String label;
}

enum PromoFloatingBadgeSide {
  endOfImage('يمين الصورة'),
  startOfImage('يسار الصورة'),
  belowImage('أسفل الصورة');

  const PromoFloatingBadgeSide(this.label);
  final String label;
}

/// Free-placed product inside a brand zone (normalized 0–1 coords).
class PromoZoneItemPlacement {
  const PromoZoneItemPlacement({
    required this.productId,
    this.x = 0.5,
    this.y = 0.5,
    this.scale = 1.0,
    this.cutout = true,
    this.badgeSide = PromoFloatingBadgeSide.belowImage,
    this.badgeShape = PromoFloatingBadgeShape.pill,
    this.badgeColor,
    this.textColor,
    this.cutoutBytes,
    this.autoCutout = true,
  });

  final String productId;
  final double x;
  final double y;
  final double scale;
  final bool cutout;
  final PromoFloatingBadgeSide badgeSide;
  final PromoFloatingBadgeShape badgeShape;
  final Color? badgeColor;
  final Color? textColor;
  final Uint8List? cutoutBytes;
  final bool autoCutout;

  PromoZoneItemPlacement copyWith({
    double? x,
    double? y,
    double? scale,
    bool? cutout,
    PromoFloatingBadgeSide? badgeSide,
    PromoFloatingBadgeShape? badgeShape,
    Color? badgeColor,
    Color? textColor,
    Uint8List? cutoutBytes,
    bool? autoCutout,
    bool clearCutout = false,
    bool clearBadgeColor = false,
    bool clearTextColor = false,
  }) {
    return PromoZoneItemPlacement(
      productId: productId,
      x: x ?? this.x,
      y: y ?? this.y,
      scale: scale ?? this.scale,
      cutout: cutout ?? this.cutout,
      badgeSide: badgeSide ?? this.badgeSide,
      badgeShape: badgeShape ?? this.badgeShape,
      badgeColor: clearBadgeColor ? null : (badgeColor ?? this.badgeColor),
      textColor: clearTextColor ? null : (textColor ?? this.textColor),
      cutoutBytes: clearCutout ? null : (cutoutBytes ?? this.cutoutBytes),
      autoCutout: autoCutout ?? this.autoCutout,
    );
  }

  Map<String, dynamic> toJson() => {
        'productId': productId,
        'x': x,
        'y': y,
        'scale': scale,
        'cutout': cutout,
        'badgeSide': badgeSide.name,
        'badgeShape': badgeShape.name,
        if (badgeColor != null) 'badgeColor': badgeColor!.toARGB32(),
        if (textColor != null) 'textColor': textColor!.toARGB32(),
        if (cutoutBytes != null) 'cutoutB64': base64Encode(cutoutBytes!),
        'autoCutout': autoCutout,
      };

  factory PromoZoneItemPlacement.fromJson(Map<String, dynamic> json) {
    Uint8List? cutout;
    final b64 = json['cutoutB64']?.toString();
    if (b64 != null && b64.isNotEmpty) {
      try {
        cutout = base64Decode(b64);
      } catch (_) {}
    }
    Color? color(String key) {
      final v = json[key];
      if (v is int) return Color(v);
      if (v is num) return Color(v.toInt());
      return null;
    }

    PromoFloatingBadgeSide side = PromoFloatingBadgeSide.belowImage;
    for (final s in PromoFloatingBadgeSide.values) {
      if (s.name == json['badgeSide']) side = s;
    }
    PromoFloatingBadgeShape shape = PromoFloatingBadgeShape.pill;
    for (final s in PromoFloatingBadgeShape.values) {
      if (s.name == json['badgeShape']) shape = s;
    }
    return PromoZoneItemPlacement(
      productId: '${json['productId'] ?? ''}',
      x: ((json['x'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
      y: ((json['y'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
      scale: ((json['scale'] as num?)?.toDouble() ?? 1.0).clamp(0.5, 1.8),
      cutout: json['cutout'] != false,
      badgeSide: side,
      badgeShape: shape,
      badgeColor: color('badgeColor'),
      textColor: color('textColor'),
      cutoutBytes: cutout,
      autoCutout: json['autoCutout'] != false,
    );
  }
}

/// Standalone floating price/text overlay on brand artwork.
class PromoFloatingOverlay {
  const PromoFloatingOverlay({
    required this.id,
    this.x = 0.5,
    this.y = 0.5,
    this.scale = 1.0,
    this.title = '',
    this.priceText = '',
    this.oldPriceText = '',
    this.badgeColor,
    this.textColor,
  });

  final String id;
  final double x;
  final double y;
  final double scale;
  final String title;
  final String priceText;
  final String oldPriceText;
  final Color? badgeColor;
  final Color? textColor;

  PromoFloatingOverlay copyWith({
    double? x,
    double? y,
    double? scale,
    String? title,
    String? priceText,
    String? oldPriceText,
    Color? badgeColor,
    Color? textColor,
    bool clearBadgeColor = false,
    bool clearTextColor = false,
  }) {
    return PromoFloatingOverlay(
      id: id,
      x: x ?? this.x,
      y: y ?? this.y,
      scale: scale ?? this.scale,
      title: title ?? this.title,
      priceText: priceText ?? this.priceText,
      oldPriceText: oldPriceText ?? this.oldPriceText,
      badgeColor: clearBadgeColor ? null : (badgeColor ?? this.badgeColor),
      textColor: clearTextColor ? null : (textColor ?? this.textColor),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'x': x,
        'y': y,
        'scale': scale,
        'title': title,
        'priceText': priceText,
        'oldPriceText': oldPriceText,
        if (badgeColor != null) 'badgeColor': badgeColor!.toARGB32(),
        if (textColor != null) 'textColor': textColor!.toARGB32(),
      };

  factory PromoFloatingOverlay.fromJson(Map<String, dynamic> json) {
    Color? color(String key) {
      final v = json[key];
      if (v is int) return Color(v);
      if (v is num) return Color(v.toInt());
      return null;
    }

    return PromoFloatingOverlay(
      id: '${json['id'] ?? ''}',
      x: ((json['x'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
      y: ((json['y'] as num?)?.toDouble() ?? 0.5).clamp(0.0, 1.0),
      scale: ((json['scale'] as num?)?.toDouble() ?? 1.0).clamp(0.5, 1.8),
      title: '${json['title'] ?? ''}',
      priceText: '${json['priceText'] ?? ''}',
      oldPriceText: '${json['oldPriceText'] ?? ''}',
      badgeColor: color('badgeColor'),
      textColor: color('textColor'),
    );
  }
}

class PromoBrandZoneConfig {
  const PromoBrandZoneConfig({
    required this.zoneId,
    this.backgroundBytes,
    this.bgFit = PromoZoneBgFit.fill,
    this.bgScale = 1.0,
    this.bgOffsetX = 0.0,
    this.bgOffsetY = 0.0,
    this.productIds = const [],
    this.placements = const [],
    this.overlays = const [],
    this.productMode = PromoZoneProductMode.cutout,
    this.placementMode = PromoZonePlacementMode.autoGrid,
    this.columns = 3,
    this.itemScale = 1.0,
    this.brandName = '',
  });

  final PromoBrandZoneId zoneId;
  final Uint8List? backgroundBytes;
  final PromoZoneBgFit bgFit;
  final double bgScale;
  final double bgOffsetX;
  final double bgOffsetY;
  final List<String> productIds;
  final List<PromoZoneItemPlacement> placements;
  final List<PromoFloatingOverlay> overlays;
  final PromoZoneProductMode productMode;
  final PromoZonePlacementMode placementMode;
  final int columns;
  final double itemScale;
  final String brandName;

  PromoBrandZoneConfig copyWith({
    Uint8List? backgroundBytes,
    PromoZoneBgFit? bgFit,
    double? bgScale,
    double? bgOffsetX,
    double? bgOffsetY,
    List<String>? productIds,
    List<PromoZoneItemPlacement>? placements,
    List<PromoFloatingOverlay>? overlays,
    PromoZoneProductMode? productMode,
    PromoZonePlacementMode? placementMode,
    int? columns,
    double? itemScale,
    String? brandName,
    bool clearBackground = false,
  }) {
    return PromoBrandZoneConfig(
      zoneId: zoneId,
      backgroundBytes:
          clearBackground ? null : (backgroundBytes ?? this.backgroundBytes),
      bgFit: bgFit ?? this.bgFit,
      bgScale: bgScale ?? this.bgScale,
      bgOffsetX: bgOffsetX ?? this.bgOffsetX,
      bgOffsetY: bgOffsetY ?? this.bgOffsetY,
      productIds: productIds ?? this.productIds,
      placements: placements ?? this.placements,
      overlays: overlays ?? this.overlays,
      productMode: productMode ?? this.productMode,
      placementMode: placementMode ?? this.placementMode,
      columns: columns ?? this.columns,
      itemScale: itemScale ?? this.itemScale,
      brandName: brandName ?? this.brandName,
    );
  }

  Map<String, dynamic> toJson() => {
        'zoneId': zoneId.name,
        if (backgroundBytes != null)
          'backgroundB64': base64Encode(backgroundBytes!),
        'bgFit': bgFit.name,
        'bgScale': bgScale,
        'bgOffsetX': bgOffsetX,
        'bgOffsetY': bgOffsetY,
        'productIds': productIds,
        'placements': [for (final p in placements) p.toJson()],
        'overlays': [for (final o in overlays) o.toJson()],
        'productMode': productMode.name,
        'placementMode': placementMode.name,
        'columns': columns,
        'itemScale': itemScale,
        'brandName': brandName,
      };

  factory PromoBrandZoneConfig.fromJson(Map<String, dynamic> json) {
    PromoBrandZoneId zone = PromoBrandZoneId.full;
    for (final z in PromoBrandZoneId.values) {
      if (z.name == json['zoneId']) zone = z;
    }
    Uint8List? bg;
    final b64 = json['backgroundB64']?.toString();
    if (b64 != null && b64.isNotEmpty) {
      try {
        bg = base64Decode(b64);
      } catch (_) {}
    }
    PromoZoneBgFit fit = PromoZoneBgFit.fill;
    for (final f in PromoZoneBgFit.values) {
      if (f.name == json['bgFit']) fit = f;
    }
    PromoZoneProductMode mode = PromoZoneProductMode.cutout;
    for (final m in PromoZoneProductMode.values) {
      if (m.name == json['productMode']) mode = m;
    }
    PromoZonePlacementMode place = PromoZonePlacementMode.autoGrid;
    for (final p in PromoZonePlacementMode.values) {
      if (p.name == json['placementMode']) place = p;
    }
    final placementsRaw = json['placements'];
    final overlaysRaw = json['overlays'];
    final idsRaw = json['productIds'];
    return PromoBrandZoneConfig(
      zoneId: zone,
      backgroundBytes: bg,
      bgFit: fit,
      bgScale: ((json['bgScale'] as num?)?.toDouble() ?? 1.0).clamp(0.8, 1.6),
      bgOffsetX:
          ((json['bgOffsetX'] as num?)?.toDouble() ?? 0.0).clamp(-0.4, 0.4),
      bgOffsetY:
          ((json['bgOffsetY'] as num?)?.toDouble() ?? 0.0).clamp(-0.4, 0.4),
      productIds: [
        if (idsRaw is List)
          for (final id in idsRaw)
            if ('$id'.trim().isNotEmpty) '$id'.trim(),
      ],
      placements: [
        if (placementsRaw is List)
          for (final row in placementsRaw)
            if (row is Map)
              PromoZoneItemPlacement.fromJson(Map<String, dynamic>.from(row)),
      ],
      overlays: [
        if (overlaysRaw is List)
          for (final row in overlaysRaw)
            if (row is Map)
              PromoFloatingOverlay.fromJson(Map<String, dynamic>.from(row)),
      ],
      productMode: mode,
      placementMode: place,
      columns: ((json['columns'] as num?)?.toInt() ?? 3).clamp(1, 5),
      itemScale:
          ((json['itemScale'] as num?)?.toDouble() ?? 1.0).clamp(0.6, 1.5),
      brandName: '${json['brandName'] ?? ''}',
    );
  }
}

class PromoBrandPageConfig {
  const PromoBrandPageConfig({
    this.layout = PromoBrandPageLayout.standardSafeer,
    this.zones = const {},
  });

  final PromoBrandPageLayout layout;
  final Map<PromoBrandZoneId, PromoBrandZoneConfig> zones;

  PromoBrandPageConfig copyWith({
    PromoBrandPageLayout? layout,
    Map<PromoBrandZoneId, PromoBrandZoneConfig>? zones,
  }) {
    return PromoBrandPageConfig(
      layout: layout ?? this.layout,
      zones: zones ?? this.zones,
    );
  }

  PromoBrandZoneConfig zone(PromoBrandZoneId id) =>
      zones[id] ?? PromoBrandZoneConfig(zoneId: id);

  Map<String, dynamic> toJson() => {
        'layout': layout.name,
        'zones': {
          for (final e in zones.entries) e.key.name: e.value.toJson(),
        },
      };

  factory PromoBrandPageConfig.fromJson(Map<String, dynamic> json) {
    PromoBrandPageLayout layout = PromoBrandPageLayout.standardSafeer;
    for (final l in PromoBrandPageLayout.values) {
      if (l.name == json['layout']) layout = l;
    }
    final zones = <PromoBrandZoneId, PromoBrandZoneConfig>{};
    final raw = json['zones'];
    if (raw is Map) {
      for (final e in raw.entries) {
        PromoBrandZoneId? id;
        for (final z in PromoBrandZoneId.values) {
          if (z.name == e.key) id = z;
        }
        if (id == null || e.value is! Map) continue;
        zones[id] = PromoBrandZoneConfig.fromJson(
          Map<String, dynamic>.from(e.value as Map),
        );
      }
    }
    return PromoBrandPageConfig(layout: layout, zones: zones);
  }
}

/// Persist brand page configs keyed by magazine session page index.
abstract final class PromoBrandAdStore {
  static const _key = 'promo_magazine.brand_pages_v1';

  static Future<Map<int, PromoBrandPageConfig>> loadAll() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final out = <int, PromoBrandPageConfig>{};
      for (final e in decoded.entries) {
        final index = int.tryParse('${e.key}');
        if (index == null || e.value is! Map) continue;
        out[index] = PromoBrandPageConfig.fromJson(
          Map<String, dynamic>.from(e.value as Map),
        );
      }
      return out;
    } catch (_) {
      return {};
    }
  }

  static Future<void> saveAll(Map<int, PromoBrandPageConfig> pages) async {
    final prefs = await SharedPreferences.getInstance();
    final payload = <String, dynamic>{
      for (final e in pages.entries) '${e.key}': e.value.toJson(),
    };
    await prefs.setString(_key, jsonEncode(payload));
  }
}
