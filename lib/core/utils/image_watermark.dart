import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;

import '../../features/home/presentation/widgets/safeer_watermark.dart';

/// Bakes the faint Safeer Market logo into the top-right corner of a product
/// photo and returns a PNG on a white background.
///
/// Used for the copy / share / download actions so the mark travels with the
/// file. Returns null when [source] can't be decoded or is narrower than
/// [SafeerWatermark.minWidth]; callers then keep the original bytes.
Future<Uint8List?> bakeSafeerWatermark(
  Uint8List source, {
  double opacity = SafeerWatermark.defaultOpacity,
  double widthFactor = SafeerWatermark.defaultWidthFactor,
}) async {
  try {
    final photoCodec = await ui.instantiateImageCodec(source);
    final photo = (await photoCodec.getNextFrame()).image;
    if (photo.width < SafeerWatermark.minWidth) return null;

    final logoData = await rootBundle.load(SafeerWatermark.asset);
    final logoCodec =
        await ui.instantiateImageCodec(logoData.buffer.asUint8List());
    final logo = (await logoCodec.getNextFrame()).image;

    final width = photo.width.toDouble();
    final height = photo.height.toDouble();
    final markWidth = SafeerWatermark.markWidthFor(width, widthFactor);
    final markHeight = markWidth / SafeerWatermark.aspectRatio;
    final inset = (width * 0.02).clamp(6.0, 40.0).toDouble();

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, width, height),
      ui.Paint()..color = const ui.Color(0xFFFFFFFF),
    );
    canvas.drawImage(photo, ui.Offset.zero, ui.Paint());
    canvas.drawImageRect(
      logo,
      ui.Rect.fromLTWH(0, 0, logo.width.toDouble(), logo.height.toDouble()),
      ui.Rect.fromLTWH(width - inset - markWidth, inset, markWidth, markHeight),
      ui.Paint()
        ..color = ui.Color.fromRGBO(255, 255, 255, opacity)
        ..filterQuality = ui.FilterQuality.high,
    );

    final out = await recorder
        .endRecording()
        .toImage(photo.width, photo.height);
    final bytes = await out.toByteData(format: ui.ImageByteFormat.png);
    return bytes?.buffer.asUint8List();
  } catch (_) {
    return null;
  }
}
