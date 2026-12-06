import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;

import '../../features/home/presentation/widgets/safeer_watermark.dart';

/// Longest side (px) of a baked image: sharp enough to paste into WhatsApp,
/// never huge.
const bakedMaxSide = 2000.0;

/// Where the mark sits on a baked image [width] × [height] px: top-right
/// corner, over the photo.
class BakedWatermarkLayout {
  BakedWatermarkLayout(this.width, this.height)
      : markWidth = width * SafeerWatermark.defaultWidthFactor,
        inset = width * 0.03 {
    markHeight = markWidth / SafeerWatermark.aspectRatio;
    markRect = ui.Rect.fromLTWH(
      width - inset - markWidth,
      inset,
      markWidth,
      markHeight,
    );
  }

  final double width;
  final double height;
  final double markWidth;
  final double inset;
  late final double markHeight;

  /// The watermark: top-right corner.
  late final ui.Rect markRect;
}

/// Bakes a product photo into a PNG at full size (its own aspect, no extra
/// margin) on a pure-white `#FFFFFF` background, with the faded Safeer
/// Market logo in the top-right corner.
///
/// Used by the copy / save actions and the drag-and-drop image on the web, so
/// the mark travels with the file. The long side is limited to [maxSide].
/// Returns null when [source] can't be decoded or is narrower than
/// [SafeerWatermark.minWidth]; callers then keep the original bytes.
Future<Uint8List?> bakeSafeerWatermark(
  Uint8List source, {
  double opacity = SafeerWatermark.defaultOpacity,
  double maxSide = bakedMaxSide,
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
    final scale = math.min(1.0, maxSide / math.max(photoWidth, photoHeight));
    final outW = math.max(1, (photoWidth * scale).round());
    final outH = math.max(1, (photoHeight * scale).round());
    final layout = BakedWatermarkLayout(outW.toDouble(), outH.toDouble());

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    final full = ui.Rect.fromLTWH(0, 0, layout.width, layout.height);
    canvas.drawRect(full, ui.Paint()..color = const ui.Color(0xFFFFFFFF));

    // The whole photo, filling the canvas.
    canvas.drawImageRect(
      photo,
      ui.Rect.fromLTWH(0, 0, photoWidth, photoHeight),
      full,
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

    final out = await recorder.endRecording().toImage(outW, outH);
    final bytes = await out.toByteData(format: ui.ImageByteFormat.png);
    return bytes?.buffer.asUint8List();
  } catch (_) {
    return null;
  }
}