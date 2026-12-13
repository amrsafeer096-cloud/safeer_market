import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../../../core/theme/app_palette.dart';
import '../../data/promo_magazine_branding_store.dart';

Future<void> showPromoMagazineBrandingDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (_) => const _PromoMagazineBrandingDialog(),
  );
}

class _PromoMagazineBrandingDialog extends StatefulWidget {
  const _PromoMagazineBrandingDialog();

  @override
  State<_PromoMagazineBrandingDialog> createState() =>
      _PromoMagazineBrandingDialogState();
}

class _PromoMagazineBrandingDialogState
    extends State<_PromoMagazineBrandingDialog> {
  var _loading = true;
  PromoMagazineBranding _branding = const PromoMagazineBranding();

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    final branding = await PromoMagazineBrandingStore.loadAll();
    if (!mounted) return;
    setState(() {
      _branding = branding;
      _loading = false;
    });
  }

  Future<Uint8List?> _pickImage() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp'],
    );
    if (file == null) return null;
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) return null;
    return bytes;
  }

  Future<void> _upload(String key) async {
    final bytes = await _pickImage();
    if (bytes == null) return;
    await PromoMagazineBrandingStore.saveBytes(key, bytes);
    await _reload();
  }

  Future<void> _clear(String key) async {
    await PromoMagazineBrandingStore.clear(key);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return AlertDialog(
      title: const Text('تخصيص هيدر وغلاف المجلة'),
      content: SizedBox(
        width: 480,
        child: _loading
            ? const SizedBox(
                height: 160,
                child: Center(child: CircularProgressIndicator()),
              )
            : SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _SlotCard(
                      title: 'هيدر علوي مخصص',
                      bytes: _branding.headerBytes,
                      onUpload: () =>
                          _upload(PromoMagazineBrandingStore.headerKey),
                      onClear: () =>
                          _clear(PromoMagazineBrandingStore.headerKey),
                    ),
                    const SizedBox(height: 12),
                    _SlotCard(
                      title: 'فوتر سفلي مخصص',
                      bytes: _branding.footerBytes,
                      onUpload: () =>
                          _upload(PromoMagazineBrandingStore.footerKey),
                      onClear: () =>
                          _clear(PromoMagazineBrandingStore.footerKey),
                    ),
                    const SizedBox(height: 12),
                    _SlotCard(
                      title: 'غلاف كامل للمجلة',
                      bytes: _branding.coverBytes,
                      tall: true,
                      onUpload: () =>
                          _upload(PromoMagazineBrandingStore.coverKey),
                      onClear: () =>
                          _clear(PromoMagazineBrandingStore.coverKey),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'تُحفظ الصور محلياً في المتصفح (localStorage) ولا تُرفع إلى السيرفر.',
                      style: TextStyle(fontSize: 12, color: palette.muted),
                    ),
                  ],
                ),
              ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('تم'),
        ),
      ],
    );
  }
}

class _SlotCard extends StatelessWidget {
  const _SlotCard({
    required this.title,
    required this.bytes,
    required this.onUpload,
    required this.onClear,
    this.tall = false,
  });

  final String title;
  final Uint8List? bytes;
  final VoidCallback onUpload;
  final VoidCallback onClear;
  final bool tall;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(12),
        color: palette.card,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w900)),
          const SizedBox(height: 8),
          Container(
            height: tall ? 180 : 88,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: palette.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: bytes == null
                ? Center(
                    child: Text(
                      'الافتراضي',
                      style: TextStyle(color: palette.muted),
                    ),
                  )
                : ColoredBox(
                    color: Colors.white,
                    child: Image.memory(
                      bytes!,
                      fit: BoxFit.contain,
                      width: double.infinity,
                      height: double.infinity,
                    ),
                  ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              FilledButton.tonalIcon(
                onPressed: onUpload,
                icon: const Icon(Icons.upload_rounded, size: 18),
                label: const Text('رفع'),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: bytes == null ? null : onClear,
                child: const Text('إزالة / استعادة الافتراضي'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
