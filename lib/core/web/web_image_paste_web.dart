import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

enum ClipboardImageStatus { image, noImage, blocked }

class ClipboardImageResult {
  const ClipboardImageResult(this.status, [this.bytes]);

  final ClipboardImageStatus status;
  final Uint8List? bytes;
}

/// Browser image paste / drop via `package:web`.
///
/// The window `paste` event works on plain-HTTP LAN addresses and needs no
/// permission prompt; `navigator.clipboard.read()` (the paste button) only
/// works on secure origins (https / localhost) after the user allows it.
class WebImagePaste {
  static bool get supported => true;

  /// Captures images pasted (Ctrl+V) or dropped anywhere in the window.
  /// Text pastes are left alone so text fields keep working, unless
  /// [onText] returns true (it took the text). Returns the function that
  /// removes the listeners.
  static VoidCallback listen(
    void Function(Uint8List bytes) onImage, {
    bool Function(String text)? onText,
  }) {
    final onPaste = ((web.ClipboardEvent event) {
      final file = _imageFile(event.clipboardData);
      if (file == null) {
        final text = event.clipboardData?.getData('text/plain') ?? '';
        if (text.isNotEmpty && onText != null && onText(text)) {
          event.preventDefault();
        }
        return;
      }
      event.preventDefault();
      unawaited(_deliver(file, onImage));
    }).toJS;
    final onDragOver = ((web.DragEvent event) {
      if (_hasFile(event.dataTransfer)) event.preventDefault();
    }).toJS;
    final onDrop = ((web.DragEvent event) {
      final file = _imageFile(event.dataTransfer);
      if (file == null) {
        if (_hasFile(event.dataTransfer)) event.preventDefault();
        return;
      }
      event.preventDefault();
      unawaited(_deliver(file, onImage));
    }).toJS;
    web.window
      ..addEventListener('paste', onPaste)
      ..addEventListener('dragover', onDragOver)
      ..addEventListener('drop', onDrop);
    return () {
      web.window
        ..removeEventListener('paste', onPaste)
        ..removeEventListener('dragover', onDragOver)
        ..removeEventListener('drop', onDrop);
    };
  }

  /// The «لصق صورة» button. Browsers block this on insecure origins or
  /// when permission is denied; callers then suggest Ctrl+V.
  static Future<ClipboardImageResult> readClipboard() async {
    try {
      if (!web.window.isSecureContext) {
        return const ClipboardImageResult(ClipboardImageStatus.blocked);
      }
      final items = await web.window.navigator.clipboard.read().toDart;
      for (final item in items.toDart) {
        for (final jsType in item.types.toDart) {
          final type = jsType.toDart;
          if (!type.startsWith('image/')) continue;
          final blob = await item.getType(type).toDart;
          final buffer = await blob.arrayBuffer().toDart;
          final bytes = buffer.toDart.asUint8List();
          if (bytes.isEmpty) continue;
          return ClipboardImageResult(ClipboardImageStatus.image, bytes);
        }
      }
      return const ClipboardImageResult(ClipboardImageStatus.noImage);
    } catch (error) {
      debugPrint('clipboard read blocked: $error');
      return const ClipboardImageResult(ClipboardImageStatus.blocked);
    }
  }

  static web.File? _imageFile(web.DataTransfer? data) {
    if (data == null) return null;
    final items = data.items;
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (item.kind != 'file' || !item.type.startsWith('image/')) continue;
      final file = item.getAsFile();
      if (file != null) return file;
    }
    return null;
  }

  static bool _hasFile(web.DataTransfer? data) {
    if (data == null) return false;
    final items = data.items;
    for (var i = 0; i < items.length; i++) {
      if (items[i].kind == 'file') return true;
    }
    return false;
  }

  static Future<void> _deliver(
    web.File file,
    void Function(Uint8List bytes) onImage,
  ) async {
    try {
      final buffer = await file.arrayBuffer().toDart;
      final bytes = buffer.toDart.asUint8List();
      if (bytes.isNotEmpty) onImage(bytes);
    } catch (error) {
      debugPrint('pasted image read failed: $error');
    }
  }
}
