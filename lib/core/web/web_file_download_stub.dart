import 'dart:typed_data';

/// Non-web fallback: no browser download.
Future<bool> downloadBytesToDevice(
  Uint8List bytes, {
  required String filename,
  required String mimeType,
}) async =>
    false;
