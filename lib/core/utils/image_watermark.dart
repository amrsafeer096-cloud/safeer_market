import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;

import '../../features/home/presentation/widgets/safeer_watermark.dart';

/// White margin on the sides and the bottom of a baked image, as a share of
/// its side.
const bakedFrameMargin = 0.13;

/// Smallest and largest side (px) of a baked image: sharp enough to paste
/// into WhatsApp, never huge.
const bakedMinSide = 1200.0;
const bakedMaxSide = 2400.0;

/// Where things sit on a baked square of side [side].
class BakedFrameLayout {
  BakedFrameLayout(this.side)
      : markWidth = side * SafeerWatermark.defaultWidthFactor,
        inset = side * 0.03 {
    markHeight = markWidth / SafeerWatermark.aspectRatio;
    final margin = side * bakedFrameMargin;
    // The top band holds the mark above the photo, never less than the
    // normal margin.
    final top = math.max(margin, inset + markHeight + side * 0.015);
    photoArea = ui.Rect.fromLTRB(margin, top, side - margin, side - margin);
    markRect = ui.Rect.fromLTWH(
      side - inset - markWidth,
      inset,
      markWidth,
      markHeight,
    );
  }

  final double side;
  final double markWidth;
  final double inset;
  late final double markHeight;

  /// The box the photo is fitted into (centred, contain).
  late final ui.Rect photoArea;

  /// The watermark: top-right corner, above [photoArea].
  late final ui.Rect markRect;

  /// Smallest square side that holds a [photoWidth]×[photoHeight] photo at
  /// its own resolution.
  static double sideFor(double photoWidth, double photoHeight) {
    final probe = BakedFrameLayout(1000);
    final fitW = photoWidth / (probe.photoArea.width / 1000);
    final fitH = photoHeight / (probe.photoArea.height / 1000);
    return math.max(fitW, fitH).clamp(bakedMinSide, bakedMaxSide).toDouble();
  }
}

/// Bakes a product photo into a square PNG on a pure-white frame
/// (~13 % margin all round, extra room at the top) with the faded Safeer
/// Market logo in the top-right corner, above the product.
///
/// Used by the copy / share / download actions so the frame and mark travel
/// with the file. Returns null when [source] can't be decoded or is narrower
/// than [SafeerWatermark.minWidth]; callers then keep the original bytes.
Future<Uint8List?> bakeSafeerWatermark(
  Uint8List source, {
  double opacity = SafeerWatermark.defaultOpacity,
}) async {
  try {
    final photoCodec = await ui.instantiateImageCodec(source);
    final photo = (await photoCodec.getNextFrame()).image;
    if (photo.width < SafeerWatermark.minWidth) return null;

    final logoData = await rootBundle.load(SafeerWatermark.asset);
    final logoCodec =
        await ui.instantiateImageCodec(logoData.buffer.asUint8List());
    final logo = (await logoCodec.getNextFrame()).image;

    final photoWidth = photo.width.toDouble();
    final photoHeight = photo.height.toDouble();
    final layout = BakedFrameLayout(
      BakedFrameLayout.sideFor(photoWidth, photoHeight),
    );
    final side = layout.side;

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, side, side),
      ui.Paint()..color = const ui.Color(0xFFFFFFFF),
    );

    // Contain-fit the photo, centred in its area.
    final area = layout.photoArea;
    final scale = math.min(area.width / photoWidth, area.height / photoHeight);
    final drawW = photoWidth * scale;
    final drawH = photoHeight * scale;
    canvas.drawImageRect(
      photo,
      ui.Rect.fromLTWH(0, 0, photoWidth, photoHeight),
      ui.Rect.fromLTWH(
        area.left + (area.width - drawW) / 2,
        area.top + (area.height - drawH) / 2,
        drawW,
        drawH,
      ),
      ui.Paint()..filterQuality = ui.FilterQuality.high,
    );

    canvas.drawImageRect(
      logo,
      ui.Rect.fromLTWH(0, 0, logo.width.toDouble(), logo.height.toDouble()),
      layout.markRect,
      ui.Paint()
        ..color = ui.Color.fromRGBO(255, 255, 255, opacity)
        ..filterQuality = ui.FilterQuality.high,
    );

    final out = await recorder
        .endRecording()
        .toImage(side.round(), side.round());
    final bytes = await out.toByteData(format: ui.ImageByteFormat.png);
    return bytes?.buffer.asUint8List();
  } catch (_) {
    return null;
  }
}
