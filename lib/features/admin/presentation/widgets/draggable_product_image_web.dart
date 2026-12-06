// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use

import 'dart:async';
import 'dart:html' as html;
import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../../../core/utils/image_watermark.dart';
import '../../../home/presentation/widgets/product_image.dart';
import '../../../home/presentation/widgets/safeer_watermark.dart';

/// Product photos re-drawn with the Safeer mark baked in (white background,
/// mark top-right), as Blob URLs, so what the browser drags out of an
/// <img> carries the watermark instead of the raw storage image.
class _BakedImages {
  /// Long side of the dragged picture: sharp for WhatsApp, light to keep.
  static const maxSide = 1400.0;

  static final _started = <String>{};
  static final _blobs = <String, String>{};
  static final _ready = <String, Completer<String?>>{};

  /// The ready Blob URL for [url], if it has been baked.
  static String? blobFor(String url) => _blobs[url];

  /// Completes with the Blob URL once [url] is baked (null if it can't be).
  /// Does not start baking; see [ensure].
  static Future<String?> whenReady(String url) =>
      (_ready[url] ??= Completer<String?>()).future;

  /// Starts fetching + baking [url] once.
  static void ensure(String url) {
    if (!_started.add(url)) return;
    final done = _ready[url] ??= Completer<String?>();
    unawaited(() async {
      try {
        final response = await http.get(Uri.parse(url));
        if (response.statusCode < 200 ||
            response.statusCode >= 300 ||
            response.bodyBytes.isEmpty) {
          done.complete(null);
          return;
        }
        final png = await bakeSafeerWatermark(
          response.bodyBytes,
          maxSide: maxSide,
        );
        if (png == null) {
          done.complete(null);
          return;
        }
        final blobUrl =
            html.Url.createObjectUrlFromBlob(html.Blob([png], 'image/png'));
        // Decode before announcing, so swapping the picture never flashes.
        try {
          await (html.ImageElement()..src = blobUrl).decode();
        } catch (_) {}
        _blobs[url] = blobUrl;
        done.complete(blobUrl);
      } catch (_) {
        done.complete(null);
      }
    }());
  }
}

/// Native HTML `<img draggable>` so Chrome can drag the picture into
/// WhatsApp Web / Desktop / the taskbar, and right-click → Copy image.
///
/// The `<img>` is swapped for a copy with the white background and the
/// Safeer Market mark baked in (see [_BakedImages]), so dragging it out and
/// copying it both carry the watermark. [bakeEagerly] bakes it as soon as
/// the widget appears (details, lightbox); otherwise on first hover/touch,
/// which keeps long result lists light. Until then the raw picture is shown
/// under the Flutter-drawn mark.
class DraggableProductImage extends StatefulWidget {
  const DraggableProductImage({
    super.key,
    required this.imageUrl,
    this.fit = BoxFit.contain,
    this.iconSize = 56,
    this.padding = const EdgeInsets.all(8),
    this.onTap,
    this.bakeEagerly = false,
  });

  final bool bakeEagerly;
  final String? imageUrl;
  final BoxFit fit;
  final double iconSize;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  @override
  State<DraggableProductImage> createState() => _DraggableProductImageState();
}

class _DraggableProductImageState extends State<DraggableProductImage> {
  static final _registered = <String>{};
  static final _onTap = <String, VoidCallback?>{};

  String? _viewType;

  @override
  void initState() {
    super.initState();
    _register();
  }

  @override
  void didUpdateWidget(covariant DraggableProductImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl) {
      _register();
    } else if (_viewType != null) {
      _onTap[_viewType!] = widget.onTap;
    }
  }

  @override
  void dispose() {
    final viewType = _viewType;
    if (viewType != null && identical(_onTap[viewType], widget.onTap)) {
      _onTap[viewType] = null;
    }
    super.dispose();
  }

  void _register() {
    final url = widget.imageUrl?.trim();
    if (url == null || url.isEmpty) {
      _viewType = null;
      return;
    }
    final eager = widget.bakeEagerly;
    final viewType = 'safeer-product-img-${url.hashCode}-${eager ? 'e' : 'l'}';
    if (!_registered.contains(viewType)) {
      _registered.add(viewType);
      ui_web.platformViewRegistry.registerViewFactory(viewType, (int viewId) {
        final img = html.ImageElement()
          // Already baked → start from the watermarked copy.
          ..src = _BakedImages.blobFor(url) ?? url
          ..draggable = true
          ..crossOrigin = 'anonymous'
          ..alt = 'product'
          ..style.objectFit = 'contain'
          ..style.width = '100%'
          ..style.height = '100%'
          ..style.display = 'block'
          ..style.margin = '0'
          ..style.padding = '0'
          ..style.backgroundColor = 'white'
          ..style.cursor = 'grab';
        img.onClick.listen((_) => _onTap[viewType]?.call());
        // Swap in the watermarked copy as soon as it exists; that copy is
        // what a drag into WhatsApp Web / a right-click copy picks up.
        unawaited(_BakedImages.whenReady(url).then((blob) {
          if (blob != null) img.src = blob;
        }));
        if (eager) {
          _BakedImages.ensure(url);
        } else {
          void bake(Object _) => _BakedImages.ensure(url);
          img.onMouseEnter.listen(bake);
          img.onMouseDown.listen(bake);
          img.onTouchStart.listen(bake);
        }
        return img;
      });
    }
    _viewType = viewType;
    _onTap[viewType] = widget.onTap;
    _watchBaked(url);
  }

  var _baked = false;

  /// Hides the Flutter-drawn mark once the <img> itself carries one.
  void _watchBaked(String url) {
    _baked = _BakedImages.blobFor(url) != null;
    if (_baked) return;
    unawaited(_BakedImages.whenReady(url).then((blob) {
      if (!mounted || blob == null) return;
      if (widget.imageUrl?.trim() != url) return;
      setState(() => _baked = true);
    }));
  }

  @override
  Widget build(BuildContext context) {
    final viewType = _viewType;
    if (viewType == null) {
      final placeholder = ProductImage(
        imageUrl: null,
        fit: widget.fit,
        iconSize: widget.iconSize,
        padding: widget.padding,
      );
      if (widget.onTap == null) return placeholder;
      return GestureDetector(onTap: widget.onTap, child: placeholder);
    }
    // Full-size photo on white with the brand mark over its corner; the mark
    // ignores pointers so dragging and right-click → Copy image keep
    // working. Once the <img> itself is the baked copy the overlay goes
    // away (it would double the mark).
    return SafeerWatermarkFrame(
      showMark: !_baked,
      child: Padding(
        padding: widget.padding,
        child: HtmlElementView(
          key: ValueKey(viewType),
          viewType: viewType,
        ),
      ),
    );
  }
}
