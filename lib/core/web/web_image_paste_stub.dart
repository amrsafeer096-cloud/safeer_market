import 'package:flutter/foundation.dart';

enum ClipboardImageStatus { image, noImage, blocked }

class ClipboardImageResult {
  const ClipboardImageResult(this.status, [this.bytes]);

  final ClipboardImageStatus status;
  final Uint8List? bytes;
}

/// Browser image paste / drop. Off the web nothing is captured.
class WebImagePaste {
  static bool get supported => false;

  static VoidCallback listen(
    void Function(Uint8List bytes) onImage, {
    bool Function(String text)? onText,
  }) =>
      () {};

  static Future<ClipboardImageResult> readClipboard() async =>
      const ClipboardImageResult(ClipboardImageStatus.blocked);
}
