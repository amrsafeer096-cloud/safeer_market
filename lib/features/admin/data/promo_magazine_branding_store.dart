import 'dart:convert';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

/// Persisted custom header / footer / cover art for the offers magazine
/// (SharedPreferences → localStorage on web).
abstract final class PromoMagazineBrandingStore {
  static const headerKey = 'promo_magazine.custom_header_b64';
  static const footerKey = 'promo_magazine.custom_footer_b64';
  static const coverKey = 'promo_magazine.custom_cover_b64';

  static Future<Uint8List?> loadBytes(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(key);
    if (raw == null || raw.isEmpty) return null;
    try {
      return base64Decode(raw);
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveBytes(String key, Uint8List bytes) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, base64Encode(bytes));
  }

  static Future<void> clear(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(key);
  }

  static Future<PromoMagazineBranding> loadAll() async {
    final results = await Future.wait([
      loadBytes(headerKey),
      loadBytes(footerKey),
      loadBytes(coverKey),
    ]);
    return PromoMagazineBranding(
      headerBytes: results[0],
      footerBytes: results[1],
      coverBytes: results[2],
    );
  }
}

class PromoMagazineBranding {
  const PromoMagazineBranding({
    this.headerBytes,
    this.footerBytes,
    this.coverBytes,
  });

  final Uint8List? headerBytes;
  final Uint8List? footerBytes;
  final Uint8List? coverBytes;

  PromoMagazineBranding copyWith({
    Uint8List? headerBytes,
    Uint8List? footerBytes,
    Uint8List? coverBytes,
    bool clearHeader = false,
    bool clearFooter = false,
    bool clearCover = false,
  }) {
    return PromoMagazineBranding(
      headerBytes: clearHeader ? null : (headerBytes ?? this.headerBytes),
      footerBytes: clearFooter ? null : (footerBytes ?? this.footerBytes),
      coverBytes: clearCover ? null : (coverBytes ?? this.coverBytes),
    );
  }
}

/// Page-1 layout modes for the promotional magazine.
enum PromoMagazinePage1Layout {
  /// Standard ~16% header + full product grid.
  standard,

  /// ~48% hero/cover + 6 products (3×2) on page 1.
  halfCover,

  /// Full-page cover on page 1; products start on page 2.
  fullCover,
}
