import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// Converts near-white background pixels (edge-flooded) to transparent alpha
/// so supermarket catalog photos can sit on brand artwork / merged cards as
/// crisp cutouts. Only border-connected white is removed so logos and white
/// print on packs stay sharp and vibrant.
Uint8List? removeWhiteBackground(
  Uint8List bytes, {
  int whiteThreshold = 244,
  int softEdge = 3,
}) {
  try {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;
    final image = img.bakeOrientation(decoded);
    final w = image.width;
    final h = image.height;
    if (w <= 0 || h <= 0) return null;

    bool isNearWhite(img.Pixel p) =>
        p.r >= whiteThreshold &&
        p.g >= whiteThreshold &&
        p.b >= whiteThreshold;

    final visited = List<bool>.filled(w * h, false);
    final queue = <int>[];

    void enqueue(int x, int y) {
      if (x < 0 || y < 0 || x >= w || y >= h) return;
      final i = y * w + x;
      if (visited[i]) return;
      final p = image.getPixel(x, y);
      if (!isNearWhite(p)) return;
      visited[i] = true;
      queue.add(i);
    }

    for (var x = 0; x < w; x++) {
      enqueue(x, 0);
      enqueue(x, h - 1);
    }
    for (var y = 0; y < h; y++) {
      enqueue(0, y);
      enqueue(w - 1, y);
    }

    while (queue.isNotEmpty) {
      final i = queue.removeLast();
      final x = i % w;
      final y = i ~/ w;
      enqueue(x + 1, y);
      enqueue(x - 1, y);
      enqueue(x, y + 1);
      enqueue(x, y - 1);
    }

    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final i = y * w + x;
        if (!visited[i]) continue;
        final p = image.getPixel(x, y);
        final minC = [p.r, p.g, p.b].reduce((a, b) => a < b ? a : b);
        // Hard cut for pure white; tiny soft edge only at the threshold rim.
        final int alpha;
        if (softEdge <= 0 || minC >= whiteThreshold) {
          alpha = 0;
        } else {
          alpha = ((whiteThreshold - minC) * 255 / softEdge)
              .round()
              .clamp(0, 255);
        }
        image.setPixelRgba(x, y, p.r.toInt(), p.g.toInt(), p.b.toInt(), alpha);
      }
    }

    return Uint8List.fromList(img.encodePng(image));
  } catch (e, st) {
    debugPrint('removeWhiteBackground failed: $e\n$st');
    return null;
  }
}

/// Runs [removeWhiteBackground] on a background isolate when possible.
Future<Uint8List?> removeWhiteBackgroundAsync(Uint8List bytes) {
  return compute(_cutoutIsolate, bytes);
}

Uint8List? _cutoutIsolate(Uint8List bytes) =>
    removeWhiteBackground(bytes, whiteThreshold: 244, softEdge: 3);
