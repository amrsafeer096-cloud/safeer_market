part of 'promotional_magazine_generator.dart';

/// `#0F6A43`, `0F6A43`, `#FF0F6A43`, `#0F6` or `rgb(15, 106, 67)` → opaque
/// colour (alpha is ignored: page colours are always solid).
Color? promoParseColor(String input) {
  var s = input.trim().toLowerCase();
  final rgb = RegExp(r'^rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)').firstMatch(s);
  if (rgb != null) {
    int c(int i) => int.parse(rgb.group(i)!).clamp(0, 255);
    return Color.fromARGB(255, c(1), c(2), c(3));
  }
  if (s.startsWith('#')) s = s.substring(1);
  if (!RegExp(r'^[0-9a-f]+$').hasMatch(s)) return null;
  if (s.length == 3) s = [for (final ch in s.split('')) '$ch$ch'].join();
  if (s.length == 8) s = s.substring(2);
  if (s.length != 6) return null;
  return Color(0xFF000000 | int.parse(s, radix: 16));
}

String promoColorHex(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

/// «تخصيص درجة اللون»: HSV square + hue bar + hex + screen eyedropper.
/// Returns the applied colour, or null on «إلغاء».
Future<Color?> showPromoColorPicker(
  BuildContext context, {
  required Color initial,
  String title = 'تخصيص درجة اللون',
}) {
  return showDialog<Color>(
    context: context,
    builder: (_) => Directionality(
      textDirection: TextDirection.rtl,
      child: _HsvColorPickerDialog(initial: initial, title: title),
    ),
  );
}

class _HsvColorPickerDialog extends StatefulWidget {
  const _HsvColorPickerDialog({required this.initial, required this.title});

  final Color initial;
  final String title;

  /// Colours applied this session (newest first).
  static final recent = <Color>[];

  @override
  State<_HsvColorPickerDialog> createState() => _HsvColorPickerDialogState();
}

class _HsvColorPickerDialogState extends State<_HsvColorPickerDialog> {
  static const _squareH = 190.0;

  late HSVColor _hsv = HSVColor.fromColor(widget.initial.withAlpha(255));
  late final _hex = TextEditingController(text: promoColorHex(widget.initial));
  final _hexFocus = FocusNode();
  String? _hint;

  Color get _color => _hsv.toColor();

  @override
  void dispose() {
    _hex.dispose();
    _hexFocus.dispose();
    super.dispose();
  }

  /// Square / hue / eyedropper / swatch changes; the hex field follows
  /// unless the user is typing in it.
  void _setHsv(HSVColor next) {
    setState(() => _hsv = next);
    if (!_hexFocus.hasFocus) _hex.text = promoColorHex(next.toColor());
  }

  void _setColor(Color c) {
    final next = HSVColor.fromColor(c);
    // Greys carry no hue: keep the current one so the bar does not jump.
    _setHsv(next.saturation == 0 ? next.withHue(_hsv.hue) : next);
  }

  void _onHex(String text) {
    final c = promoParseColor(text);
    if (c == null) return;
    final next = HSVColor.fromColor(c);
    setState(() => _hsv = next.saturation == 0 ? next.withHue(_hsv.hue) : next);
  }

  void _onSquare(Offset p, Size size) {
    _setHsv(_hsv
        .withSaturation((p.dx / size.width).clamp(0.0, 1.0))
        .withValue((1 - p.dy / size.height).clamp(0.0, 1.0)));
  }

  void _onHue(Offset p, Size size) {
    _setHsv(_hsv.withHue((p.dx / size.width).clamp(0.0, 1.0) * 360));
  }

  Future<void> _eyeDropper() async {
    if (!WebEyeDropper.supported) {
      setState(() => _hint =
          'القطارة غير مدعومة في هذا المتصفح — استخدم المربع أو اكتب كود اللون (مثل #0F6A43).');
      return;
    }
    final picked = await WebEyeDropper.pick();
    if (!mounted || picked == null) return;
    final c = promoParseColor(picked);
    if (c == null) return;
    _hexFocus.unfocus();
    setState(() => _hint = null);
    _setColor(c);
  }

  void _apply() {
    final c = _color;
    final recent = _HsvColorPickerDialog.recent
      ..removeWhere((r) => r.toARGB32() == c.toARGB32())
      ..insert(0, c);
    if (recent.length > 12) recent.removeRange(12, recent.length);
    Navigator.pop(context, c);
  }

  @override
  Widget build(BuildContext context) {
    final recent = _HsvColorPickerDialog.recent;
    return AlertDialog(
      key: const Key('color-picker'),
      title: Text(widget.title, style: const TextStyle(fontSize: 16)),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      content: SizedBox(
        width: 320,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Saturation → right, brightness ↑ (physical, like any picker).
              Directionality(
                textDirection: TextDirection.ltr,
                child: SizedBox(
                  height: _squareH,
                  child: LayoutBuilder(
                    builder: (context, c) {
                      final size = Size(c.maxWidth, _squareH);
                      return GestureDetector(
                        key: const Key('color-square'),
                        behavior: HitTestBehavior.opaque,
                        onPanDown: (d) => _onSquare(d.localPosition, size),
                        onPanUpdate: (d) => _onSquare(d.localPosition, size),
                        child: CustomPaint(
                          size: size,
                          painter: _SvSquarePainter(_hsv),
                        ),
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Directionality(
                textDirection: TextDirection.ltr,
                child: SizedBox(
                  height: 20,
                  child: LayoutBuilder(
                    builder: (context, c) {
                      final size = Size(c.maxWidth, 20);
                      return GestureDetector(
                        key: const Key('color-hue'),
                        behavior: HitTestBehavior.opaque,
                        onPanDown: (d) => _onHue(d.localPosition, size),
                        onPanUpdate: (d) => _onHue(d.localPosition, size),
                        child: CustomPaint(
                          size: size,
                          painter: _HueBarPainter(_hsv.hue),
                        ),
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  _previewBox('قبل', widget.initial, const Key('color-before')),
                  const SizedBox(width: 6),
                  _previewBox('بعد', _color, const Key('color-after')),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Directionality(
                      textDirection: TextDirection.ltr,
                      child: TextField(
                        key: const Key('color-hex'),
                        controller: _hex,
                        focusNode: _hexFocus,
                        onChanged: _onHex,
                        onSubmitted: (_) => _apply(),
                        maxLength: 9,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.w700,
                        ),
                        decoration: const InputDecoration(
                          isDense: true,
                          counterText: '',
                          labelText: 'كود اللون',
                          hintText: '#0F6A43',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  key: const Key('color-eyedropper'),
                  onPressed: () => unawaited(_eyeDropper()),
                  icon: const Icon(Icons.colorize_rounded, size: 18),
                  label: const Text('قطارة من الشاشة'),
                ),
              ),
              if (_hint != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    _hint!,
                    key: const Key('color-eyedropper-hint'),
                    style: const TextStyle(
                      fontSize: 11.5,
                      color: Color(0xFFB45309),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              if (recent.isNotEmpty) ...[
                const SizedBox(height: 10),
                const Text('ألوان استخدمتها مؤخراً',
                    style: TextStyle(fontSize: 12)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (var i = 0; i < recent.length; i++)
                      _swatch(
                        recent[i],
                        key: Key('color-recent-$i'),
                        selected: recent[i].toARGB32() == _color.toARGB32(),
                        onTap: () {
                          _hexFocus.unfocus();
                          _setColor(recent[i]);
                        },
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const Key('color-cancel'),
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton.icon(
          key: const Key('color-apply'),
          onPressed: _apply,
          icon: const Icon(Icons.check_rounded, size: 18),
          label: const Text('تطبيق اللون'),
        ),
      ],
    );
  }

  Widget _previewBox(String label, Color color, Key key) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          key: key,
          width: 44,
          height: 32,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: const Color(0xFFCBD5E1)),
          ),
        ),
        const SizedBox(height: 2),
        Text(label, style: const TextStyle(fontSize: 10.5)),
      ],
    );
  }
}

/// Round colour swatch shared by the sidebar rows and the picker.
Widget _swatch(
  Color c, {
  Key? key,
  required bool selected,
  required VoidCallback onTap,
  double size = 24,
}) {
  return InkWell(
    key: key,
    customBorder: const CircleBorder(),
    onTap: onTap,
    child: Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: c,
        shape: BoxShape.circle,
        border: Border.all(
          color: selected ? _guideColor : const Color(0xFFCBD5E1),
          width: selected ? 3 : 1,
        ),
      ),
    ),
  );
}

class _SvSquarePainter extends CustomPainter {
  _SvSquarePainter(this.hsv);

  final HSVColor hsv;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(8));
    canvas.save();
    canvas.clipRRect(rrect);
    canvas.drawRect(
      rect,
      Paint()..color = HSVColor.fromAHSV(1, hsv.hue, 1, 1).toColor(),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          colors: [Colors.white, Color(0x00FFFFFF)],
        ).createShader(rect),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x00000000), Colors.black],
        ).createShader(rect),
    );
    canvas.restore();
    final p = Offset(
      hsv.saturation * size.width,
      (1 - hsv.value) * size.height,
    );
    canvas.drawCircle(
      p,
      8,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = Colors.white,
    );
    canvas.drawCircle(
      p,
      9.5,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color(0x99000000),
    );
  }

  @override
  bool shouldRepaint(_SvSquarePainter old) => old.hsv != hsv;
}

class _HueBarPainter extends CustomPainter {
  _HueBarPainter(this.hue);

  final double hue;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(size.height / 2)),
      Paint()
        ..shader = LinearGradient(
          colors: [
            for (var h = 0; h <= 360; h += 60)
              HSVColor.fromAHSV(1, h.toDouble() % 360, 1, 1).toColor(),
          ],
        ).createShader(rect),
    );
    final x = hue / 360 * size.width;
    final knob = Rect.fromCenter(
      center: Offset(x.clamp(4, size.width - 4), size.height / 2),
      width: 8,
      height: size.height + 6,
    );
    final r = RRect.fromRectAndRadius(knob, const Radius.circular(4));
    canvas.drawRRect(r, Paint()..color = Colors.white);
    canvas.drawRRect(
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = const Color(0x99000000),
    );
  }

  @override
  bool shouldRepaint(_HueBarPainter old) => old.hue != hue;
}

/// Sidebar colour row: brand palette, the current custom colour, «تخصيص
/// درجة اللون» (picker) and an optional reset.
extension _ColorRowTools on _PromoMagazineDialogState {
  Widget _colorRow({
    required Key key,
    required Color? value,
    required ValueChanged<Color> onPick,
    Key Function(Color c)? swatchKey,
    String customKey = 'color-custom',
    VoidCallback? onClear,
    String clearTooltip = 'بدون لون',
    List<(String, Color)>? palette,
  }) {
    final colors = palette ?? _zoneBrandColors;
    final inPalette = value != null &&
        colors.any((e) => e.$2.toARGB32() == value.toARGB32());
    return Wrap(
      key: key,
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final (name, c) in colors)
          Tooltip(
            message: name,
            child: _swatch(
              c,
              key: swatchKey?.call(c),
              selected: value?.toARGB32() == c.toARGB32(),
              onTap: () => onPick(c),
            ),
          ),
        if (value != null && !inPalette)
          Tooltip(
            message: 'لون مخصص ${promoColorHex(value)}',
            child: _swatch(value, selected: true, onTap: () {}),
          ),
        TextButton.icon(
          key: Key(customKey),
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            minimumSize: const Size(0, 30),
          ),
          onPressed: () async {
            final c = await showPromoColorPicker(
              context,
              initial: value ?? Colors.white,
            );
            if (c != null) onPick(c);
          },
          icon: const Icon(Icons.palette_outlined, size: 18),
          label: const Text('تخصيص درجة اللون'),
        ),
        if (onClear != null)
          SizedBox(
            width: 32,
            height: 32,
            child: IconButton(
              tooltip: clearTooltip,
              padding: EdgeInsets.zero,
              iconSize: 18,
              onPressed: onClear,
              icon: const Icon(Icons.format_color_reset_outlined),
            ),
          ),
      ],
    );
  }
}
