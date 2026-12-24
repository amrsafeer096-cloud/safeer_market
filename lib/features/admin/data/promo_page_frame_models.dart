import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Color, Rect, Size;

/// How a company background fills its page / zone.
enum PromoPageBgFit {
  cover('تعبئة كاملة (Cover)'),
  contain('احتواء كامل (Contain)'),
  fill('تمديد لإطار الصفحة (Fill)');

  const PromoPageBgFit(this.label);
  final String label;
}

/// «خلفية منطقة الأصناف»: how the image fills the band behind the cards.
enum PromoContentBgFit {
  cover('تعبئة'),
  contain('احتواء'),
  fill('تمديد'),
  tile('تكرار باترن');

  const PromoContentBgFit(this.label);
  final String label;
}

/// Card look on a branded background.
enum PromoCardSurface {
  transparent('شفاف (مباشرة على الخلفية)'),
  white('كروت بيضاء ناعمة'),
  glass('كروت شبه شفافة (زجاجي)');

  const PromoCardSurface(this.label);
  final String label;
}

/// «تقسيم الصفحة لشركات».
enum PromoZoneSplit {
  none('صفحة واحدة (بدون تقسيم)', 1),
  halves('شركتين — نصف فوق + نصف تحت (2 × 1/2)', 2),
  sideBySide('شركتين — يمين + يسار', 2),
  halfTwoQuarters('3 شركات — نصف فوق + ربعين تحت', 3),
  twoQuartersHalf('3 شركات — ربعين فوق + نصف تحت', 3),
  thirds('3 شركات — 3 شرائح أفقية (أثلاث)', 3),
  quad('4 شركات — 4 أرباع (2×2)', 4);

  const PromoZoneSplit(this.label, this.zoneCount);
  final String label;
  final int zoneCount;

  /// Default split ratios ([r0, r1]); see [promoZoneRects].
  List<double> get defaultRatios => switch (this) {
        PromoZoneSplit.thirds => const [1 / 3, 2 / 3],
        _ => const [0.5, 0.5],
      };
}

/// «محاذاة الصف الأخير»: where an incomplete row sits (RTL: start = right).
enum PromoRowAlign {
  start('يمين'),
  center('توسيط'),
  end('يسار');

  const PromoRowAlign(this.label);
  final String label;
}

enum PromoZoneLogoAlign {
  start('يمين'),
  center('وسط'),
  end('يسار');

  const PromoZoneLogoAlign(this.label);
  final String label;
}

T? _enum<T extends Enum>(List<T> values, Object? name) {
  for (final v in values) {
    if (v.name == name) return v;
  }
  return null;
}

double _d(Object? v, double fallback, double min, double max) {
  final n = v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
  if (n == null || !n.isFinite) return fallback;
  return n.clamp(min, max).toDouble();
}

Color? _c(Object? v) => v is num ? Color(v.toInt()) : null;

Uint8List? _bytes(Object? v) {
  final s = v?.toString() ?? '';
  if (s.isEmpty || s.startsWith('asset:')) return null;
  try {
    final comma = s.startsWith('data:') ? s.indexOf(',') : -1;
    return base64Decode(comma >= 0 ? s.substring(comma + 1) : s);
  } catch (_) {
    return null;
  }
}

/// One company block of a split page (`BrandZoneModel`). Paddings are
/// fractions of the zone; the logo strip height is a fraction of the zone.
class PromoPageZone {
  const PromoPageZone({
    this.backgroundBytes,
    this.bgFit = PromoPageBgFit.cover,
    this.bgColor,
    this.bgColor2,
    this.logoBytes,
    this.title = '',
    this.logoAlign = PromoZoneLogoAlign.center,
    this.logoHeight = 0.16,
    this.padTop = 0.03,
    this.padBottom = 0.03,
    this.padSide = 0.03,
    this.radius = 10,
    this.borderColor,
    this.borderWidth = 0,
    this.columns = 0,
    this.heroFirst = false,
    this.surface,
    this.lastRowAlign,
  });

  final Uint8List? backgroundBytes;
  final PromoPageBgFit bgFit;

  /// Null = the page's «محاذاة الصف الأخير».
  final PromoRowAlign? lastRowAlign;

  /// Solid brand colour; with [bgColor2] a top → bottom gradient.
  final Color? bgColor;
  final Color? bgColor2;
  final Uint8List? logoBytes;
  final String title;
  final PromoZoneLogoAlign logoAlign;
  final double logoHeight;
  final double padTop;
  final double padBottom;
  final double padSide;
  final double radius;
  final Color? borderColor;
  final double borderWidth;

  /// 0 = auto-fit, else 1–5.
  final int columns;

  /// First card spans two columns.
  final bool heroFirst;

  /// Null = the page's card surface.
  final PromoCardSurface? surface;

  bool get hasLogoStrip => logoBytes != null || title.trim().isNotEmpty;

  PromoPageZone copyWith({
    Uint8List? backgroundBytes,
    PromoPageBgFit? bgFit,
    Color? bgColor,
    Color? bgColor2,
    Uint8List? logoBytes,
    String? title,
    PromoZoneLogoAlign? logoAlign,
    double? logoHeight,
    double? padTop,
    double? padBottom,
    double? padSide,
    double? radius,
    Color? borderColor,
    double? borderWidth,
    int? columns,
    bool? heroFirst,
    PromoCardSurface? surface,
    PromoRowAlign? lastRowAlign,
    bool clearBackground = false,
    bool clearColors = false,
    bool clearColor2 = false,
    bool clearLogo = false,
    bool clearBorderColor = false,
    bool clearSurface = false,
    bool clearLastRowAlign = false,
  }) {
    return PromoPageZone(
      lastRowAlign:
          clearLastRowAlign ? null : (lastRowAlign ?? this.lastRowAlign),
      backgroundBytes:
          clearBackground ? null : (backgroundBytes ?? this.backgroundBytes),
      bgFit: bgFit ?? this.bgFit,
      bgColor: clearColors ? null : (bgColor ?? this.bgColor),
      bgColor2: clearColors || clearColor2 ? null : (bgColor2 ?? this.bgColor2),
      logoBytes: clearLogo ? null : (logoBytes ?? this.logoBytes),
      title: title ?? this.title,
      logoAlign: logoAlign ?? this.logoAlign,
      logoHeight: logoHeight ?? this.logoHeight,
      padTop: padTop ?? this.padTop,
      padBottom: padBottom ?? this.padBottom,
      padSide: padSide ?? this.padSide,
      radius: radius ?? this.radius,
      borderColor:
          clearBorderColor ? null : (borderColor ?? this.borderColor),
      borderWidth: borderWidth ?? this.borderWidth,
      columns: columns ?? this.columns,
      heroFirst: heroFirst ?? this.heroFirst,
      surface: clearSurface ? null : (surface ?? this.surface),
    );
  }

  Map<String, dynamic> toJson() => {
        if (backgroundBytes != null) 'bgB64': base64Encode(backgroundBytes!),
        'bgFit': bgFit.name,
        if (bgColor != null) 'bgColor': bgColor!.toARGB32(),
        if (bgColor2 != null) 'bgColor2': bgColor2!.toARGB32(),
        if (logoBytes != null) 'logoB64': base64Encode(logoBytes!),
        if (title.isNotEmpty) 'title': title,
        'logoAlign': logoAlign.name,
        'logoHeight': logoHeight,
        'padTop': padTop,
        'padBottom': padBottom,
        'padSide': padSide,
        'radius': radius,
        if (borderColor != null) 'borderColor': borderColor!.toARGB32(),
        'borderWidth': borderWidth,
        'columns': columns,
        if (heroFirst) 'heroFirst': true,
        if (surface != null) 'surface': surface!.name,
        if (lastRowAlign != null) 'lastRowAlignment': lastRowAlign!.name,
      };

  factory PromoPageZone.fromJson(Map<String, dynamic> j) => PromoPageZone(
        lastRowAlign: _enum(PromoRowAlign.values, j['lastRowAlignment']),
        backgroundBytes: _bytes(j['bgB64']),
        bgFit: _enum(PromoPageBgFit.values, j['bgFit']) ?? PromoPageBgFit.cover,
        bgColor: _c(j['bgColor']),
        bgColor2: _c(j['bgColor2']),
        logoBytes: _bytes(j['logoB64']),
        title: '${j['title'] ?? ''}',
        logoAlign: _enum(PromoZoneLogoAlign.values, j['logoAlign']) ??
            PromoZoneLogoAlign.center,
        logoHeight: _d(j['logoHeight'], 0.16, 0.06, 0.4),
        padTop: _d(j['padTop'], 0.03, 0, 0.4),
        padBottom: _d(j['padBottom'], 0.03, 0, 0.4),
        padSide: _d(j['padSide'], 0.03, 0, 0.4),
        radius: _d(j['radius'], 10, 0, 40),
        borderColor: _c(j['borderColor']),
        borderWidth: _d(j['borderWidth'], 0, 0, 8),
        columns: _d(j['columns'], 0, 0, 5).round(),
        heroFirst: j['heroFirst'] == true,
        surface: _enum(PromoCardSurface.values, j['surface']),
      );
}

/// One company design image on a page («صور التصميم والخلفيات»). Position
/// and size are fractions of the whole page, so a layer can sit anywhere
/// (even partly off the page) and export matches the canvas.
class PromoDesignLayer {
  const PromoDesignLayer({
    required this.id,
    required this.bytes,
    this.x = 0,
    this.y = 0,
    this.width = 1,
    this.height = 1,
    this.aspect = 0,
    this.lockAspect = true,
    this.fit = PromoPageBgFit.contain,
    this.opacity = 1,
    this.locked = false,
    this.keepInside = true,
  });

  final String id;
  final Uint8List bytes;
  final double x;
  final double y;
  final double width;
  final double height;

  /// Natural image width / height; 0 = unknown (legacy backgrounds).
  final double aspect;
  final bool lockAspect;
  final PromoPageBgFit fit;
  final double opacity;

  /// «قفل الطبقة»: not movable on the canvas.
  final bool locked;

  /// «تقييد داخل حدود الصفحة»: move / resize never leave the page.
  final bool keepInside;

  static const minSize = 0.04;
  static const minWidth = 0.05;

  /// Page-height fraction that shows the image unstretched at [w] page widths.
  static double naturalHeight(double aspect, double w, double pageAspect) =>
      aspect > 0 ? w * pageAspect / aspect : 1;

  PromoDesignLayer copyWith({
    String? id,
    double? x,
    double? y,
    double? width,
    double? height,
    double? aspect,
    bool? lockAspect,
    PromoPageBgFit? fit,
    double? opacity,
    bool? locked,
    bool? keepInside,
  }) {
    return PromoDesignLayer(
      id: id ?? this.id,
      bytes: bytes,
      x: (x ?? this.x).clamp(-1.0, 1.0).toDouble(),
      y: (y ?? this.y).clamp(-1.0, 1.0).toDouble(),
      width: (width ?? this.width).clamp(minSize, 2.0).toDouble(),
      height: (height ?? this.height).clamp(minSize, 2.0).toDouble(),
      aspect: aspect ?? this.aspect,
      lockAspect: lockAspect ?? this.lockAspect,
      fit: fit ?? this.fit,
      opacity: (opacity ?? this.opacity).clamp(0.0, 1.0).toDouble(),
      locked: locked ?? this.locked,
      keepInside: keepInside ?? this.keepInside,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'imageB64': base64Encode(bytes),
        'x': x,
        'y': y,
        'width': width,
        'height': height,
        if (aspect > 0) 'naturalAspectRatio': aspect,
        'lockAspectRatio': lockAspect,
        'fit': fit.name,
        'opacity': opacity,
        if (locked) 'isLocked': true,
        'keepInsidePageBounds': keepInside,
      };

  static PromoDesignLayer? fromJson(Map<String, dynamic> j) {
    final bytes = _bytes(j['imageB64']);
    if (bytes == null) return null;
    return PromoDesignLayer(
      id: '${j['id'] ?? 'layer-${bytes.length}'}',
      bytes: bytes,
      x: _d(j['x'], 0, -1, 1),
      y: _d(j['y'], 0, -1, 1),
      width: _d(j['width'], 1, minSize, 2),
      height: _d(j['height'], 1, minSize, 2),
      aspect: _d(j['naturalAspectRatio'], 0, 0, 100),
      lockAspect: j['lockAspectRatio'] != false,
      fit: _enum(PromoPageBgFit.values, j['fit']) ?? PromoPageBgFit.contain,
      opacity: _d(j['opacity'], 1, 0, 1),
      locked: j['isLocked'] == true,
      keepInside: j['keepInsidePageBounds'] != false,
    );
  }
}

/// «صور التصميم والخلفيات» + «منطقة أمان الأصناف» + «مناطق الشركات»
/// of one normal promotion page. Safe insets are fractions (0–0.45) of the
/// page content area, so canvas and PNG / PDF export match exactly.
class PromoPageFrame {
  const PromoPageFrame({
    this.designLayers = const [],
    this.pageBaseColor,
    this.lastRowAlign = PromoRowAlign.center,
    this.hideDefaultHeaderFooter = false,
    this.safeTop = 0,
    this.safeBottom = 0,
    this.safeLeft = 0,
    this.safeRight = 0,
    this.adjustSafeArea = false,
    this.cardSurface,
    this.split = PromoZoneSplit.none,
    this.ratios = const [0.5, 0.5],
    this.zoneGap = 8,
    this.zones = const [],
    this.zoneOf = const {},
    this.contentBgColor,
    this.contentBgImage,
    this.contentBgFit = PromoContentBgFit.cover,
    this.contentBgOpacity = 1,
  });

  static const maxInset = 0.45;

  /// «خلفية منطقة الأصناف»: colour / image of the band between the header
  /// and the footer, behind the cards (never under the header / footer).
  final Color? contentBgColor;
  final Uint8List? contentBgImage;
  final PromoContentBgFit contentBgFit;
  final double contentBgOpacity;

  bool get hasContentBg => contentBgColor != null || contentBgImage != null;

  /// Company frame defaults: clear a typical header / footer band.
  static const brandedTop = 0.16;
  static const brandedBottom = 0.10;
  static const brandedSide = 0.03;

  /// Company design images, bottom → top («صور التصميم والخلفيات»).
  final List<PromoDesignLayer> designLayers;

  /// Solid colour behind the design layers; null = white.
  final Color? pageBaseColor;

  /// «محاذاة الصف الأخير» of the page grid.
  final PromoRowAlign lastRowAlign;
  final bool hideDefaultHeaderFooter;
  final double safeTop;
  final double safeBottom;
  final double safeLeft;
  final double safeRight;

  /// «ضبط منطقة الأمان»: show the guides without a background.
  final bool adjustSafeArea;

  /// Null = the studio's normal card look.
  final PromoCardSurface? cardSurface;
  final PromoZoneSplit split;
  final List<double> ratios;

  /// Logical px between zones (0–16).
  final double zoneGap;
  final List<PromoPageZone> zones;

  /// Product id → zone index (unassigned items go to the emptiest zone).
  final Map<String, int> zoneOf;

  bool get hasBackground => designLayers.isNotEmpty;

  bool get showsGuides => hasBackground || adjustSafeArea;

  bool get isEmpty =>
      designLayers.isEmpty &&
      pageBaseColor == null &&
      lastRowAlign == PromoRowAlign.center &&
      !hideDefaultHeaderFooter &&
      safeTop == 0 &&
      safeBottom == 0 &&
      safeLeft == 0 &&
      safeRight == 0 &&
      !adjustSafeArea &&
      cardSurface == null &&
      split == PromoZoneSplit.none &&
      !hasContentBg;

  double ratio(int i) => i < ratios.length ? ratios[i] : split.defaultRatios[i];

  PromoPageZone zoneAt(int i) =>
      i < zones.length ? zones[i] : const PromoPageZone();

  PromoDesignLayer? layer(String id) {
    for (final l in designLayers) {
      if (l.id == id) return l;
    }
    return null;
  }

  PromoPageFrame withLayer(PromoDesignLayer next) => copyWith(
        designLayers: [
          for (final l in designLayers) l.id == next.id ? next : l,
        ],
      );

  PromoPageFrame copyWith({
    List<PromoDesignLayer>? designLayers,
    Color? pageBaseColor,
    PromoRowAlign? lastRowAlign,
    bool clearBaseColor = false,
    bool? hideDefaultHeaderFooter,
    double? safeTop,
    double? safeBottom,
    double? safeLeft,
    double? safeRight,
    bool? adjustSafeArea,
    PromoCardSurface? cardSurface,
    PromoZoneSplit? split,
    List<double>? ratios,
    double? zoneGap,
    List<PromoPageZone>? zones,
    Map<String, int>? zoneOf,
    bool clearCardSurface = false,
    Color? contentBgColor,
    Uint8List? contentBgImage,
    PromoContentBgFit? contentBgFit,
    double? contentBgOpacity,
    bool clearContentBgColor = false,
    bool clearContentBgImage = false,
  }) {
    double inset(double? v, double old) =>
        (v ?? old).clamp(0.0, maxInset).toDouble();
    return PromoPageFrame(
      designLayers: designLayers ?? this.designLayers,
      pageBaseColor:
          clearBaseColor ? null : (pageBaseColor ?? this.pageBaseColor),
      lastRowAlign: lastRowAlign ?? this.lastRowAlign,
      hideDefaultHeaderFooter:
          hideDefaultHeaderFooter ?? this.hideDefaultHeaderFooter,
      safeTop: inset(safeTop, this.safeTop),
      safeBottom: inset(safeBottom, this.safeBottom),
      safeLeft: inset(safeLeft, this.safeLeft),
      safeRight: inset(safeRight, this.safeRight),
      adjustSafeArea: adjustSafeArea ?? this.adjustSafeArea,
      cardSurface:
          clearCardSurface ? null : (cardSurface ?? this.cardSurface),
      split: split ?? this.split,
      ratios: ratios ?? this.ratios,
      zoneGap: (zoneGap ?? this.zoneGap).clamp(0.0, 16.0).toDouble(),
      zones: zones ?? this.zones,
      zoneOf: zoneOf ?? this.zoneOf,
      contentBgColor: clearContentBgColor
          ? null
          : (contentBgColor ?? this.contentBgColor),
      contentBgImage: clearContentBgImage
          ? null
          : (contentBgImage ?? this.contentBgImage),
      contentBgFit: contentBgFit ?? this.contentBgFit,
      contentBgOpacity:
          (contentBgOpacity ?? this.contentBgOpacity).clamp(0.05, 1.0),
    );
  }

  PromoPageFrame withZone(int i, PromoPageZone zone) {
    final next = [
      for (var k = 0; k < math.max(zones.length, i + 1); k++) zoneAt(k),
    ];
    next[i] = zone;
    return copyWith(zones: next);
  }

  /// Splits [ids] (page order) into [split.zoneCount] buckets.
  List<List<String>> bucket(List<String> ids) {
    final n = split.zoneCount;
    final out = [for (var i = 0; i < n; i++) <String>[]];
    final loose = <String>[];
    for (final id in ids) {
      final z = zoneOf[id];
      if (z != null && z >= 0 && z < n) {
        out[z].add(id);
      } else {
        loose.add(id);
      }
    }
    for (final id in loose) {
      var best = 0;
      for (var i = 1; i < n; i++) {
        if (out[i].length < out[best].length) best = i;
      }
      out[best].add(id);
    }
    return out;
  }

  Map<String, dynamic> toJson() => {
        if (designLayers.isNotEmpty)
          'designBackgroundLayers': [
            for (final l in designLayers) l.toJson(),
          ],
        if (pageBaseColor != null) 'pageBaseColor': pageBaseColor!.toARGB32(),
        'lastRowAlignment': lastRowAlign.name,
        if (hideDefaultHeaderFooter) 'hideDefaultHeaderFooter': true,
        'safeTop': safeTop,
        'safeBottom': safeBottom,
        'safeLeft': safeLeft,
        'safeRight': safeRight,
        if (adjustSafeArea) 'adjustSafeArea': true,
        if (cardSurface != null) 'cardSurface': cardSurface!.name,
        'brandZonesLayout': split.name,
        'zoneSplitRatios': ratios,
        'zoneGap': zoneGap,
        'brandZones': [for (final z in zones) z.toJson()],
        if (zoneOf.isNotEmpty) 'zoneOf': zoneOf,
        if (contentBgColor != null)
          'contentAreaBgColor': contentBgColor!.toARGB32(),
        if (contentBgImage != null)
          'contentAreaBgImageB64': base64Encode(contentBgImage!),
        if (hasContentBg) 'contentAreaBgFit': contentBgFit.name,
        if (contentBgOpacity != 1) 'contentAreaBgOpacity': contentBgOpacity,
      };

  factory PromoPageFrame.fromJson(Map<String, dynamic> j) {
    final split = _enum(PromoZoneSplit.values, j['brandZonesLayout']) ??
        PromoZoneSplit.none;
    final rawRatios = j['zoneSplitRatios'];
    final ratios = [
      for (var i = 0; i < 2; i++)
        _d(
          rawRatios is List && i < rawRatios.length ? rawRatios[i] : null,
          split.defaultRatios[i],
          0.1,
          0.9,
        ),
    ];
    final rawZones = j['brandZones'];
    final rawOf = j['zoneOf'];
    final rawLayers = j['designBackgroundLayers'];
    final layers = <PromoDesignLayer>[
      if (rawLayers is List)
        for (final l in rawLayers)
          if (l is Map)
            if (PromoDesignLayer.fromJson(Map<String, dynamic>.from(l))
                case final layer?)
              layer,
    ];
    // Single full-page background of earlier projects → one design layer
    // with the same look.
    final legacy = _bytes(j['bgB64'] ?? j['customPageBackground']);
    if (layers.isEmpty && legacy != null) {
      layers.add(PromoDesignLayer(
        id: 'legacy-bg',
        bytes: legacy,
        lockAspect: false,
        fit: _enum(PromoPageBgFit.values, j['bgFit']) ?? PromoPageBgFit.fill,
      ));
    }
    return PromoPageFrame(
      designLayers: layers,
      pageBaseColor: _c(j['pageBaseColor']),
      lastRowAlign: _enum(PromoRowAlign.values, j['lastRowAlignment']) ??
          PromoRowAlign.center,
      hideDefaultHeaderFooter: j['hideDefaultHeaderFooter'] == true,
      safeTop: _d(j['safeTop'], 0, 0, maxInset),
      safeBottom: _d(j['safeBottom'], 0, 0, maxInset),
      safeLeft: _d(j['safeLeft'], 0, 0, maxInset),
      safeRight: _d(j['safeRight'], 0, 0, maxInset),
      adjustSafeArea: j['adjustSafeArea'] == true,
      cardSurface: _enum(PromoCardSurface.values, j['cardSurface']),
      split: split,
      ratios: ratios,
      zoneGap: _d(j['zoneGap'], 8, 0, 16),
      zones: [
        if (rawZones is List)
          for (final z in rawZones)
            if (z is Map)
              PromoPageZone.fromJson(Map<String, dynamic>.from(z))
            else
              const PromoPageZone(),
      ],
      zoneOf: {
        if (rawOf is Map)
          for (final e in rawOf.entries)
            if (e.value is num) '${e.key}': (e.value as num).toInt(),
      },
      contentBgColor: _c(j['contentAreaBgColor']),
      contentBgImage: _bytes(j['contentAreaBgImageB64'] ?? j['contentAreaBgImage']),
      contentBgFit: _enum(PromoContentBgFit.values, j['contentAreaBgFit']) ??
          PromoContentBgFit.cover,
      contentBgOpacity: _d(j['contentAreaBgOpacity'], 1, 0.05, 1),
    );
  }
}

/// Zone rectangles inside [size] (the safe area). RTL reading order: the
/// first zone of a row is on the right. `ratios[0]` is the top (or right)
/// share of the first split, `ratios[1]` the second split.
List<Rect> promoZoneRects(
  PromoZoneSplit split,
  List<double> ratios,
  Size size,
  double gap,
) {
  final w = size.width;
  final h = size.height;
  double r(int i) =>
      (i < ratios.length ? ratios[i] : split.defaultRatios[i]).clamp(0.1, 0.9);
  final g = gap / 2;
  Rect top(double y) => Rect.fromLTRB(0, 0, w, y - g);
  Rect bottom(double y) => Rect.fromLTRB(0, y + g, w, h);
  Rect right(double x, double t, double b) => Rect.fromLTRB(x + g, t, w, b);
  Rect left(double x, double t, double b) => Rect.fromLTRB(0, t, x - g, b);
  switch (split) {
    case PromoZoneSplit.none:
      return [Rect.fromLTWH(0, 0, w, h)];
    case PromoZoneSplit.halves:
      final y = h * r(0);
      return [top(y), bottom(y)];
    case PromoZoneSplit.sideBySide:
      final x = w * (1 - r(0));
      return [right(x, 0, h), left(x, 0, h)];
    case PromoZoneSplit.halfTwoQuarters:
      final y = h * r(0);
      final x = w * (1 - r(1));
      return [top(y), right(x, y + g, h), left(x, y + g, h)];
    case PromoZoneSplit.twoQuartersHalf:
      final y = h * r(0);
      final x = w * (1 - r(1));
      return [right(x, 0, y - g), left(x, 0, y - g), bottom(y)];
    case PromoZoneSplit.thirds:
      final (a, b) = _thirds(r(0), r(1));
      final y1 = h * a;
      final y2 = h * b;
      return [
        Rect.fromLTRB(0, 0, w, y1 - g),
        Rect.fromLTRB(0, y1 + g, w, y2 - g),
        Rect.fromLTRB(0, y2 + g, w, h),
      ];
    case PromoZoneSplit.quad:
      final y = h * r(0);
      final x = w * (1 - r(1));
      return [
        right(x, 0, y - g),
        left(x, 0, y - g),
        right(x, y + g, h),
        left(x, y + g, h),
      ];
  }
}

(double, double) _thirds(double a, double b) {
  final first = a.clamp(0.15, 0.7);
  final second = b.clamp(first + 0.15, 0.85);
  return (first, second);
}

/// A draggable split line: [ratio] index it edits; horizontal lines move
/// on Y. [invert] = dragging right shrinks the ratio (right-side share).
typedef PromoZoneDivider = ({
  int ratio,
  bool horizontal,
  double position,
  double start,
  double end,
  bool invert,
});

List<PromoZoneDivider> promoZoneDividers(
  PromoZoneSplit split,
  List<double> ratios,
  Size size,
) {
  final w = size.width;
  final h = size.height;
  double r(int i) =>
      (i < ratios.length ? ratios[i] : split.defaultRatios[i]).clamp(0.1, 0.9);
  PromoZoneDivider hz(int i, double y) =>
      (ratio: i, horizontal: true, position: y, start: 0, end: w, invert: false);
  PromoZoneDivider vt(int i, double x, double t, double b) =>
      (ratio: i, horizontal: false, position: x, start: t, end: b, invert: true);
  switch (split) {
    case PromoZoneSplit.none:
      return const [];
    case PromoZoneSplit.halves:
      return [hz(0, h * r(0))];
    case PromoZoneSplit.sideBySide:
      return [vt(0, w * (1 - r(0)), 0, h)];
    case PromoZoneSplit.halfTwoQuarters:
      final y = h * r(0);
      return [hz(0, y), vt(1, w * (1 - r(1)), y, h)];
    case PromoZoneSplit.twoQuartersHalf:
      final y = h * r(0);
      return [hz(0, y), vt(1, w * (1 - r(1)), 0, y)];
    case PromoZoneSplit.thirds:
      final (a, b) = _thirds(r(0), r(1));
      return [hz(0, h * a), hz(1, h * b)];
    case PromoZoneSplit.quad:
      return [hz(0, h * r(0)), vt(1, w * (1 - r(1)), 0, h)];
  }
}

/// Ratio after dragging a divider by [deltaPx] along an axis of [extent].
List<double> promoDragRatio(
  PromoZoneSplit split,
  List<double> ratios,
  PromoZoneDivider divider,
  double deltaPx,
  double extent,
) {
  final next = [split.defaultRatios[0], split.defaultRatios[1]];
  for (var i = 0; i < 2 && i < ratios.length; i++) {
    next[i] = ratios[i];
  }
  if (extent <= 0) return next;
  final change = (divider.invert ? -deltaPx : deltaPx) / extent;
  var v = next[divider.ratio] + change;
  if (split == PromoZoneSplit.thirds) {
    v = divider.ratio == 0
        ? v.clamp(0.15, next[1] - 0.15)
        : v.clamp(next[0] + 0.15, 0.85);
  } else {
    v = v.clamp(0.2, 0.8);
  }
  next[divider.ratio] = v;
  return next;
}

/// Best column count for [count] cards in a [width] × [height] box (cards
/// look best a little taller than wide).
int promoAutoColumns(
  int count,
  double width,
  double height, {
  double gap = 6,
  int maxColumns = 5,
}) {
  if (count <= 1 || width <= 0 || height <= 0) return 1;
  var best = 1;
  var bestScore = -1.0;
  for (var c = 1; c <= math.min(maxColumns, count); c++) {
    final rows = (count / c).ceil();
    final cw = (width - (c - 1) * gap) / c;
    final ch = (height - (rows - 1) * gap) / rows;
    if (cw <= 0 || ch <= 0) continue;
    final score = math.min(cw, ch / 1.15);
    if (score > bestScore + 0.5) {
      best = c;
      bestScore = score;
    }
  }
  return best;
}

/// Starting assignment for a new split: items of the same brand (first word
/// of the name) stay together when the brands fill the zones, else an even
/// split in page order.
Map<String, int> promoDistributeZones(
  List<({String id, String name})> items,
  int zones, {
  bool byBrand = true,
}) {
  if (zones <= 1 || items.isEmpty) return {for (final i in items) i.id: 0};
  if (byBrand) {
    final groups = <String, List<String>>{};
    for (final item in items) {
      final words = item.name.trim().split(RegExp(r'\s+'));
      final key = words.isEmpty ? '' : words.first.replaceFirst('ال', '');
      (groups[key] ??= []).add(item.id);
    }
    if (groups.length >= zones && groups.length <= zones * 2) {
      final sorted = groups.values.toList()
        ..sort((a, b) => b.length.compareTo(a.length));
      final load = List<int>.filled(zones, 0);
      final out = <String, int>{};
      for (final group in sorted) {
        var z = 0;
        for (var i = 1; i < zones; i++) {
          if (load[i] < load[z]) z = i;
        }
        load[z] += group.length;
        for (final id in group) {
          out[id] = z;
        }
      }
      if (!load.contains(0)) return out;
    }
  }
  final per = (items.length / zones).ceil();
  return {
    for (var i = 0; i < items.length; i++)
      items[i].id: math.min(i ~/ per, zones - 1),
  };
}

/// A new design image at full page width and its natural height (never
/// stretched). When a design already sits near the top, the new one goes to
/// the bottom so «top banner + bottom banner» takes one click.
PromoDesignLayer promoPlaceDesignLayer({
  required String id,
  required Uint8List bytes,
  required double aspect,
  required double pageAspect,
  List<PromoDesignLayer> existing = const [],
}) {
  var w = 1.0;
  var h = aspect > 0 ? pageAspect / aspect : 1.0;
  if (h > 1) {
    // Taller than the page: full height, natural width, centred.
    w = (aspect / pageAspect).clamp(PromoDesignLayer.minSize, 1.0);
    h = 1;
  }
  h = h.clamp(0.15, 1.0);
  final topTaken = existing.any((l) => l.y < 0.35);
  return PromoDesignLayer(
    id: id,
    bytes: bytes,
    x: (1 - w) / 2,
    y: topTaken ? 1 - h : 0,
    width: w,
    height: h,
    aspect: aspect,
  );
}

/// One-click positions for the selected design image.
enum PromoLayerPreset {
  top('أعلى الصفحة'),
  middle('منتصف الصفحة'),
  bottom('أسفل الصفحة'),
  topHalf('نصف علوي'),
  bottomHalf('نصف سفلي'),
  cover('تعبئة كاملة (بدون مط)');

  const PromoLayerPreset(this.label);
  final String label;
}

PromoDesignLayer promoApplyLayerPreset(
  PromoDesignLayer l,
  PromoLayerPreset preset,
  double pageAspect,
) {
  final natural = l.aspect > 0
      ? PromoDesignLayer.naturalHeight(l.aspect, 1, pageAspect).clamp(0.05, 1.0)
      : l.height;
  return switch (preset) {
    PromoLayerPreset.top => l.copyWith(
        x: 0, y: 0, width: 1, height: natural, fit: PromoPageBgFit.contain),
    PromoLayerPreset.bottom => l.copyWith(
        x: 0,
        y: 1 - natural,
        width: 1,
        height: natural,
        fit: PromoPageBgFit.contain),
    PromoLayerPreset.middle =>
      l.copyWith(x: (1 - l.width) / 2, y: (1 - l.height) / 2),
    PromoLayerPreset.topHalf => l.copyWith(
        x: 0, y: 0, width: 1, height: 0.5, fit: PromoPageBgFit.cover),
    PromoLayerPreset.bottomHalf => l.copyWith(
        x: 0, y: 0.5, width: 1, height: 0.5, fit: PromoPageBgFit.cover),
    PromoLayerPreset.cover => l.copyWith(
        x: 0, y: 0, width: 1, height: 1, fit: PromoPageBgFit.cover),
  };
}

/// Allowed page range of one axis for a layer that started at [start] ..
/// [end]: the page (0..1), widened only as far as the layer already sticks
/// out, so an oversized layer never jumps further out.
(double, double) _pageRange(double start, double end, bool keepInside) =>
    keepInside
        ? (math.min(0.0, start), math.max(1.0, end))
        : (-1.0, 2.0);

/// Resize from a handle of the layer as it was when the drag started.
/// [hx] / [hy] are −1 (left / top), 0, or 1 (right / bottom); [dx] / [dy]
/// are the total drag in page fractions.
///
/// * Edge handles move only that edge; the opposite edge and the other axis
///   stay fixed (aspect lock does not apply — the fit mode decides how the
///   image fills the new box).
/// * Corner handles pin the opposite corner; with
///   [PromoDesignLayer.lockAspect] the scale is capped so neither axis
///   leaves the page.
/// * [fromCenter] (Alt) resizes symmetrically around the centre instead.
PromoDesignLayer promoResizeLayer(
  PromoDesignLayer l,
  int hx,
  int hy,
  double dx,
  double dy, {
  bool fromCenter = false,
}) {
  final inside = l.keepInside;
  final minW = inside ? PromoDesignLayer.minWidth : PromoDesignLayer.minSize;
  const minH = PromoDesignLayer.minSize;
  final (loX, hiX) = _pageRange(l.x, l.x + l.width, inside);
  final (loY, hiY) = _pageRange(l.y, l.y + l.height, inside);
  final cx = l.x + l.width / 2;
  final cy = l.y + l.height / 2;

  // Largest size along one axis the handle may reach from its anchor.
  double maxSize(int h, double start, double end, double c, double lo,
      double hi) {
    if (fromCenter) return 2 * math.min(c - lo, hi - c);
    return h > 0 ? hi - start : end - lo;
  }

  // Wanted size along one axis (unclamped).
  double wanted(int h, double size, double d) =>
      size + h * d * (fromCenter ? 2 : 1);

  double place(int h, double start, double end, double c, double size) {
    if (fromCenter) return c - size / 2;
    return h > 0 ? start : end - size;
  }

  final right = l.x + l.width;
  final bottom = l.y + l.height;
  var w = l.width;
  var h = l.height;
  final maxW = hx == 0 ? w : maxSize(hx, l.x, right, cx, loX, hiX);
  final maxH = hy == 0 ? h : maxSize(hy, l.y, bottom, cy, loY, hiY);

  if (hx != 0 && hy != 0 && l.lockAspect && l.width > 0 && l.height > 0) {
    // Proportional: follow the axis the pointer moved most (relatively).
    final sx = wanted(hx, l.width, dx) / l.width;
    final sy = wanted(hy, l.height, dy) / l.height;
    var s = (sx - 1).abs() >= (sy - 1).abs() ? sx : sy;
    final sMin = math.max(minW / l.width, minH / l.height);
    final sMax = math.min(maxW / l.width, maxH / l.height);
    if (sMax < sMin) return l;
    s = s.clamp(sMin, sMax).toDouble();
    w = l.width * s;
    h = l.height * s;
  } else {
    if (hx != 0) {
      w = wanted(hx, l.width, dx)
          .clamp(math.min(minW, maxW), math.max(minW, maxW))
          .toDouble();
    }
    if (hy != 0) {
      h = wanted(hy, l.height, dy)
          .clamp(math.min(minH, maxH), math.max(minH, maxH))
          .toDouble();
    }
  }
  return l.copyWith(
    x: hx == 0 ? l.x : place(hx, l.x, right, cx, w),
    y: hy == 0 ? l.y : place(hy, l.y, bottom, cy, h),
    width: w,
    height: h,
  );
}

/// Move by a total drag of [dx] / [dy] page fractions from [l] (the layer
/// at drag start); with [PromoDesignLayer.keepInside] it stays on the page
/// (a layer bigger than the page keeps covering it).
PromoDesignLayer promoMoveLayer(PromoDesignLayer l, double dx, double dy) {
  double axis(double start, double size, double d) {
    final next = start + d;
    if (!l.keepInside) return next;
    final lo = size <= 1 ? math.min(0.0, start) : math.min(1 - size, start);
    final hi = size <= 1 ? math.max(1 - size, start) : math.max(0.0, start);
    return next.clamp(lo, hi).toDouble();
  }

  return l.copyWith(
    x: axis(l.x, l.width, dx),
    y: axis(l.y, l.height, dy),
  );
}

/// «ملاءمة داخل الصفحة»: uniformly shrinks a layer that is larger than the
/// page (never distorts) and slides it fully onto the page.
PromoDesignLayer promoFitLayerInPage(PromoDesignLayer l) {
  final s = math.min(1.0, math.min(1 / l.width, 1 / l.height));
  final w = l.width * s;
  final h = l.height * s;
  return l.copyWith(
    x: l.x.clamp(0.0, math.max(0.0, 1 - w)).toDouble(),
    y: l.y.clamp(0.0, math.max(0.0, 1 - h)).toDouble(),
    width: w,
    height: h,
  );
}

/// Nearest of [targets] within [threshold] of [value], else null.
double? promoSnapTo(double value, Iterable<double> targets, double threshold) {
  double? best;
  for (final t in targets) {
    final d = (t - value).abs();
    if (d <= threshold && (best == null || d < (best - value).abs())) best = t;
  }
  return best;
}
