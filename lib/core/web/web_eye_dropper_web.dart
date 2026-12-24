import 'dart:js_interop';
import 'dart:js_interop_unsafe';

@JS('EyeDropper')
extension type _EyeDropper._(JSObject _) implements JSObject {
  external factory _EyeDropper();
  external JSPromise<_EyeDropperResult> open();
}

extension type _EyeDropperResult._(JSObject _) implements JSObject {
  external String get sRGBHex;
}

/// Screen colour picker (browser `EyeDropper`, Chromium only).
abstract final class WebEyeDropper {
  static bool get supported => globalContext.has('EyeDropper');

  /// The picked colour as the browser reports it (`#rrggbb` or `rgb(...)`),
  /// or null when cancelled (Esc) or unsupported. Must run from a click.
  static Future<String?> pick() async {
    if (!supported) return null;
    try {
      final result = await _EyeDropper().open().toDart;
      return result.sRGBHex;
    } catch (_) {
      return null;
    }
  }
}
