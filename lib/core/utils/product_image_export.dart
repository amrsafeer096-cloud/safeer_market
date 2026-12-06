import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:pasteboard/pasteboard.dart';
import 'package:share_plus/share_plus.dart';

import '../web/web_file_download.dart';
import '../web/web_image_clipboard.dart';
import 'image_watermark.dart';

/// A product photo ready to leave the app: on the white frame, with the
/// Safeer Market mark baked in (the original bytes when it can't be baked).
typedef ExportedProductImage = ({Uint8List bytes, String mime, String name});

/// What a «نسخ الصورة» press ended up doing.
enum ProductImageCopyResult {
  /// The framed, watermarked image is on the clipboard (Ctrl+V pastes it).
  copied,

  /// The browser refused clipboard access, so the PNG was downloaded.
  downloaded,

  /// Nothing worked; the image link was copied instead.
  linkOnly,
}

/// Downloads [url] and bakes the white frame + watermark into a PNG.
/// Throws when the file can't be fetched.
Future<ExportedProductImage> fetchWatermarkedProductImage(
  String url, {
  String? productName,
}) async {
  final uri = Uri.parse(url);
  final response = await http.get(uri);
  if (response.statusCode < 200 ||
      response.statusCode >= 300 ||
      response.bodyBytes.isEmpty) {
    throw Exception('HTTP ${response.statusCode}');
  }
  final base = _fileBase(productName);
  final baked = await bakeSafeerWatermark(response.bodyBytes);
  if (baked != null) {
    return (bytes: baked, mime: 'image/png', name: '$base.png');
  }
  final header = response.headers['content-type']?.split(';').first.trim();
  final path = uri.path.toLowerCase();
  final mime = switch (null) {
    _ when header != null && header.startsWith('image/') => header,
    _ when path.endsWith('.png') => 'image/png',
    _ when path.endsWith('.webp') => 'image/webp',
    _ when path.endsWith('.gif') => 'image/gif',
    _ => 'image/jpeg',
  };
  final ext = switch (mime) {
    'image/png' => 'png',
    'image/webp' => 'webp',
    'image/gif' => 'gif',
    _ => 'jpg',
  };
  return (bytes: response.bodyBytes, mime: mime, name: '$base.$ext');
}

/// Copies the framed, watermarked product image to the clipboard.
///
/// Web: `ClipboardItem({'image/png': …})`, so Ctrl+V in WhatsApp Web pastes
/// it; if the browser blocks that, the PNG is downloaded instead. Other
/// platforms use the system pasteboard. The plain link is the last resort.
Future<ProductImageCopyResult> copyWatermarkedProductImage(
  String url, {
  String? productName,
}) async {
  final image = fetchWatermarkedProductImage(url, productName: productName);
  // Fetching can fail; keep the future quiet until it is awaited below.
  image.ignore();
  try {
    if (kIsWeb) {
      if (await copyImageFutureToWebClipboard(
        image.then((i) => (bytes: i.bytes, mime: i.mime)),
      )) {
        return ProductImageCopyResult.copied;
      }
      final ready = await image;
      if (await downloadBytesToDevice(
        ready.bytes,
        filename: ready.name,
        mimeType: ready.mime,
      )) {
        return ProductImageCopyResult.downloaded;
      }
    } else {
      final ready = await image;
      await Pasteboard.writeImage(ready.bytes);
      return ProductImageCopyResult.copied;
    }
  } catch (_) {
    // Fall through to the link.
  }
  await Clipboard.setData(ClipboardData(text: url));
  return ProductImageCopyResult.linkOnly;
}

/// Saves the framed, watermarked product image as a PNG: a browser download
/// on the web, the share sheet / save picker elsewhere. False on failure.
Future<bool> saveWatermarkedProductImage(
  String url, {
  String? productName,
}) async {
  try {
    final image =
        await fetchWatermarkedProductImage(url, productName: productName);
    if (await downloadBytesToDevice(
      image.bytes,
      filename: image.name,
      mimeType: image.mime,
    )) {
      return true;
    }
    await SharePlus.instance.share(ShareParams(
      files: [XFile.fromData(image.bytes, mimeType: image.mime, name: image.name)],
      fileNameOverrides: [image.name],
    ));
    return true;
  } catch (_) {
    return false;
  }
}

/// «نسخ الصورة» / «حفظ الصورة» wording for [result].
String productImageCopyMessage(ProductImageCopyResult result) =>
    switch (result) {
      ProductImageCopyResult.copied => 'تم نسخ الصورة',
      ProductImageCopyResult.downloaded =>
        'تعذّر النسخ، تم تحميل الصورة بدلاً من ذلك',
      ProductImageCopyResult.linkOnly => 'تم نسخ رابط الصورة',
    };

/// A safe file name stem from the product name.
String _fileBase(String? productName) {
  final cleaned = (productName ?? '')
      .replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]+'), ' ')
      .trim()
      .replaceAll(RegExp(r'\s+'), '-');
  if (cleaned.isEmpty) return 'safeer-product';
  return cleaned.length > 60 ? cleaned.substring(0, 60) : cleaned;
}
