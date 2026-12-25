part of 'promotional_magazine_generator.dart';

/// One card photo in the lightbox: user bytes or an app / pasted URL.
class _LightboxImage {
  const _LightboxImage({
    this.url,
    this.bytes,
    required this.label,
    this.memberId,
  });

  final String? url;
  final Uint8List? bytes;
  final String label;

  /// Merged member the app photo belongs to («استخدام هذه الصورة فقط»).
  final String? memberId;
}

String _sniffImageMime(Uint8List b) {
  if (b.length > 3 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E) {
    return 'image/png';
  }
  if (b.length > 2 && b[0] == 0xFF && b[1] == 0xD8) return 'image/jpeg';
  if (b.length > 11 && b[8] == 0x57 && b[9] == 0x45 && b[10] == 0x42) {
    return 'image/webp';
  }
  if (b.length > 3 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) {
    return 'image/gif';
  }
  return 'image/png';
}

/// Bytes of [image]: memory, `data:` URL, or a network / hub URL.
Future<({Uint8List bytes, String mime})> _loadLightboxImage(
  _LightboxImage image,
) async {
  final bytes = image.bytes;
  if (bytes != null) return (bytes: bytes, mime: _sniffImageMime(bytes));
  final url = image.url?.trim();
  if (url == null || url.isEmpty) throw StateError('لا توجد صورة');
  if (url.startsWith('data:')) {
    final data = UriData.parse(url);
    final raw = data.contentAsBytes();
    return (bytes: raw, mime: _sniffImageMime(raw));
  }
  final response =
      await http.get(Uri.parse(url)).timeout(const Duration(seconds: 15));
  if (response.statusCode < 200 ||
      response.statusCode >= 300 ||
      response.bodyBytes.isEmpty) {
    throw StateError('HTTP ${response.statusCode}');
  }
  return (bytes: response.bodyBytes, mime: _sniffImageMime(response.bodyBytes));
}

Uint8List _asPng(Uint8List bytes, String mime) {
  if (mime == 'image/png') return bytes;
  final decoded = img.decodeImage(bytes);
  return decoded == null ? bytes : Uint8List.fromList(img.encodePng(decoded));
}

/// Center preview of a card's photos: zoom, ‹ › (arrow keys), copy as PNG,
/// download, and «استخدام هذه الصورة فقط في الكارت». Esc / outside closes.
class _ImageLightbox extends StatefulWidget {
  const _ImageLightbox({
    required this.images,
    this.initialIndex = 0,
    this.onUseOnly,
  });

  final List<_LightboxImage> images;
  final int initialIndex;

  /// Merged card app photos only: keep just this member's photo.
  final ValueChanged<String>? onUseOnly;

  @override
  State<_ImageLightbox> createState() => _ImageLightboxState();
}

class _ImageLightboxState extends State<_ImageLightbox> {
  late var _index = widget.initialIndex;
  String? _status;
  var _statusOk = true;
  var _working = false;
  final _viewer = TransformationController();

  _LightboxImage get _current => widget.images[_index];

  @override
  void dispose() {
    _viewer.dispose();
    super.dispose();
  }

  void _go(int delta) {
    final n = widget.images.length;
    if (n < 2) return;
    setState(() {
      _index = (_index + delta) % n;
      if (_index < 0) _index += n;
      _status = null;
      _viewer.value = Matrix4.identity();
    });
  }

  void _note(String message, {bool ok = true}) {
    if (!mounted) return;
    setState(() {
      _status = message;
      _statusOk = ok;
      _working = false;
    });
  }

  Future<void> _copy() async {
    if (_working) return;
    setState(() => _working = true);
    final load = _loadLightboxImage(_current);
    load.ignore();
    var ok = false;
    try {
      if (kIsWeb) {
        // The clipboard item is created inside the click; the PNG follows.
        ok = await copyImageFutureToWebClipboard(load);
      } else {
        final loaded = await load;
        await Pasteboard.writeImage(_asPng(loaded.bytes, loaded.mime));
        ok = true;
      }
    } catch (_) {
      ok = false;
    }
    _note(
      ok
          ? 'تم نسخ الصورة بنجاح ✓'
          : 'تعذّر النسخ التلقائي على اتصال غير مشفر — اضغط زر تحميل الصورة أو استخدم لقطة شاشة',
      ok: ok,
    );
  }

  Future<void> _download() async {
    if (_working) return;
    setState(() => _working = true);
    try {
      final loaded = await _loadLightboxImage(_current);
      final png = _asPng(loaded.bytes, loaded.mime);
      final name = _current.label
          .replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '-')
          .replaceAll(RegExp(r'-+'), '-');
      final ok = await downloadBytesToDevice(
        png,
        filename: 'safeer-${name.isEmpty ? 'image' : name}.png',
        mimeType: 'image/png',
      );
      _note(ok ? 'تم تحميل الصورة ✓' : 'التحميل متاح من المتصفح فقط', ok: ok);
    } catch (e) {
      _note('تعذّر تحميل الصورة: $e', ok: false);
    }
  }

  Widget _picture() {
    final image = _current;
    final bytes = image.bytes;
    final child = bytes != null
        ? Image.memory(
            bytes,
            key: ValueKey('lightbox-image-$_index'),
            fit: BoxFit.contain,
            gaplessPlayback: true,
            filterQuality: FilterQuality.high,
          )
        : ProductImage(
            key: ValueKey('lightbox-image-$_index'),
            imageUrl: image.url,
            fit: BoxFit.contain,
            iconSize: 48,
            placeholderBackground: false,
          );
    return InteractiveViewer(
      transformationController: _viewer,
      minScale: 1,
      maxScale: 6,
      child: Center(child: SizedBox.expand(child: child)),
    );
  }

  Widget _arrow(IconData icon, String tip, VoidCallback onTap, Key key) =>
      Material(
        color: Colors.white.withValues(alpha: 0.92),
        shape: const CircleBorder(),
        elevation: 2,
        child: IconButton(
          key: key,
          tooltip: tip,
          onPressed: onTap,
          icon: Icon(icon, size: 28),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final many = widget.images.length > 1;
    final memberId = _current.memberId;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: CallbackShortcuts(
        bindings: {
          // RTL: the next photo is to the left.
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _go(1),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () => _go(-1),
        },
        child: Focus(
          autofocus: true,
          child: Dialog(
            key: const Key('image-lightbox'),
            backgroundColor: Colors.white,
            insetPadding: const EdgeInsets.all(20),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: math.max(320, size.width * 0.75),
              height: math.max(360, size.height * 0.85),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
                    child: Row(
                      children: [
                        const Icon(Icons.image_search_rounded, size: 20),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _current.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontWeight: FontWeight.w900, fontSize: 14),
                          ),
                        ),
                        if (many)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 3),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF1F5F9),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '${_index + 1} / ${widget.images.length}',
                              key: const Key('lightbox-counter'),
                              textDirection: TextDirection.ltr,
                              style:
                                  const TextStyle(fontWeight: FontWeight.w800),
                            ),
                          ),
                        IconButton(
                          tooltip: 'إغلاق (Esc)',
                          onPressed: () => Navigator.of(context).pop(),
                          icon: const Icon(Icons.close_rounded),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Stack(
                          children: [
                            const Positioned.fill(
                              child: CustomPaint(painter: _CheckerPainter()),
                            ),
                            Positioned.fill(
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: _picture(),
                              ),
                            ),
                            if (many) ...[
                              PositionedDirectional(
                                start: 10,
                                top: 0,
                                bottom: 0,
                                child: Center(
                                  child: _arrow(
                                    Icons.chevron_right_rounded,
                                    'السابقة',
                                    () => _go(-1),
                                    const Key('lightbox-prev'),
                                  ),
                                ),
                              ),
                              PositionedDirectional(
                                end: 10,
                                top: 0,
                                bottom: 0,
                                child: Center(
                                  child: _arrow(
                                    Icons.chevron_left_rounded,
                                    'التالية',
                                    () => _go(1),
                                    const Key('lightbox-next'),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (_status != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: Text(
                        _status!,
                        key: const Key('lightbox-status'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: _statusOk
                              ? const Color(0xFF15803D)
                              : const Color(0xFFB45309),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
                    child: Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          key: const Key('lightbox-copy'),
                          onPressed:
                              _working ? null : () => unawaited(_copy()),
                          icon: const Icon(Icons.copy_rounded, size: 18),
                          label: const Text('نسخ الصورة'),
                        ),
                        OutlinedButton.icon(
                          key: const Key('lightbox-download'),
                          onPressed:
                              _working ? null : () => unawaited(_download()),
                          icon: const Icon(Icons.download_rounded, size: 18),
                          label: const Text('تحميل الصورة (PNG)'),
                        ),
                        if (widget.onUseOnly != null && memberId != null)
                          OutlinedButton.icon(
                            key: const Key('lightbox-use-only'),
                            onPressed: () {
                              widget.onUseOnly!(memberId);
                              Navigator.of(context).pop();
                            },
                            icon: const Icon(Icons.check_circle_outline,
                                size: 18),
                            label:
                                const Text('استخدام هذه الصورة فقط في الكارت'),
                          ),
                        TextButton(
                          key: const Key('lightbox-close'),
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Text('إغلاق (Esc)'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Light checkerboard behind the photo, so transparent PNGs read clearly.
class _CheckerPainter extends CustomPainter {
  const _CheckerPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final dark = Paint()..color = const Color(0xFFF1F5F9);
    const cell = 14.0;
    for (var y = 0.0; y < size.height; y += cell) {
      for (var x = ((y / cell).floor().isOdd ? cell : 0.0);
          x < size.width;
          x += cell * 2) {
        canvas.drawRect(Rect.fromLTWH(x, y, cell, cell), dark);
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
