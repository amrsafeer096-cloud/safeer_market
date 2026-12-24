/// Screen colour picker (browser `EyeDropper`, Chromium only).
abstract final class WebEyeDropper {
  static bool get supported => false;

  /// The picked colour as the browser reports it, or null (cancelled /
  /// unsupported).
  static Future<String?> pick() async => null;
}
