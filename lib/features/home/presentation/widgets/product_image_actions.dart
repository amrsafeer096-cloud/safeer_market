import 'package:flutter/material.dart';

import '../../../../core/utils/product_image_export.dart';

/// «نسخ الصورة» and «حفظ الصورة»: copies / downloads the product photo on a
/// white frame with the Safeer Market mark baked in, so what lands in
/// WhatsApp is the branded image rather than the raw upload.
///
/// Reports back inline (no snackbar), so it also works on top of dialogs.
/// [onDark] restyles the buttons for a dark backdrop.
class ProductImageActions extends StatefulWidget {
  const ProductImageActions({
    super.key,
    required this.imageUrl,
    this.productName,
    this.onDark = false,
  });

  final String imageUrl;
  final String? productName;
  final bool onDark;

  @override
  State<ProductImageActions> createState() => _ProductImageActionsState();
}

class _ProductImageActionsState extends State<ProductImageActions> {
  var _busy = false;
  String? _status;

  void _setStatus(String message) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = message;
    });
    Future<void>.delayed(const Duration(seconds: 3), () {
      if (mounted && _status == message) setState(() => _status = null);
    });
  }

  Future<void> _copy() async {
    if (_busy) return;
    setState(() => _busy = true);
    final result = await copyWatermarkedProductImage(
      widget.imageUrl,
      productName: widget.productName,
    );
    _setStatus(productImageCopyMessage(result));
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() => _busy = true);
    final ok = await saveWatermarkedProductImage(
      widget.imageUrl,
      productName: widget.productName,
    );
    _setStatus(ok ? 'تم حفظ الصورة' : 'تعذّر حفظ الصورة');
  }

  @override
  Widget build(BuildContext context) {
    final onDark = widget.onDark;
    final style = onDark
        ? OutlinedButton.styleFrom(
            foregroundColor: Colors.white,
            side: const BorderSide(color: Colors.white70),
          )
        : null;

    Widget button({
      required Key key,
      required IconData icon,
      required String label,
      required VoidCallback onPressed,
    }) =>
        Expanded(
          child: OutlinedButton.icon(
            key: key,
            style: style,
            onPressed: _busy ? null : onPressed,
            icon: Icon(icon, size: 18),
            label: FittedBox(fit: BoxFit.scaleDown, child: Text(label)),
          ),
        );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            button(
              key: const Key('product-image-copy'),
              icon: Icons.copy_rounded,
              label: 'نسخ الصورة',
              onPressed: _copy,
            ),
            const SizedBox(width: 8),
            button(
              key: const Key('product-image-save'),
              icon: Icons.download_rounded,
              label: 'حفظ الصورة',
              onPressed: _save,
            ),
          ],
        ),
        if (_busy || _status != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              _busy ? 'جارٍ تجهيز الصورة…' : _status!,
              key: const Key('product-image-actions-status'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: onDark ? Colors.white70 : null,
              ),
            ),
          ),
      ],
    );
  }
}
