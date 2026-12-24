part of 'promotional_magazine_generator.dart';

/// One «تنسيق السعر» edit; applied to every selected card or price stamp in
/// a single history step.
class _TagChange {
  const _TagChange({
    this.preset,
    this.tag,
    this.scale,
    this.rotation,
    this.showOld,
    this.currency,
  });

  final PromoPriceBadgeStyle? preset;
  final PromoPriceTagStyle Function(PromoPriceTagStyle)? tag;
  final double? scale;
  final double? rotation;
  final bool? showOld;
  final String? currency;

  PromoItemOverride applyToCard(PromoItemOverride p) {
    var next = p.copyWith(
      priceBadgeStyle: preset,
      priceScale: scale,
      hideOldPrice: showOld == null ? null : !showOld!,
      currency: currency,
    );
    if (tag != null || rotation != null) {
      final base = next.priceTag ?? PromoPriceTagStyle.none;
      var t = tag?.call(base) ?? base;
      if (rotation != null) t = t.copyWith(rotation: rotation);
      next = t.isDefault
          ? next.copyWith(clearPriceTag: true)
          : next.copyWith(priceTag: t);
    }
    return next;
  }

  PromoFreeLayer applyToLayer(PromoFreeLayer l) {
    if (l.kind != PromoLayerKind.price) return l;
    var t = tag?.call(l.tagStyle) ?? l.tagStyle;
    if (showOld != null) t = t.copyWith(hideOld: !showOld!);
    return l.copyWith(
      badgeStyle: preset,
      scale: scale?.clamp(0.3, 4.0),
      rotation: rotation,
      currency: currency,
      tagStyle: t,
    );
  }
}

final List<(String, Color)> _priceTagPalette = [
  for (final s in promoPriceTagSwatches) (s.$1, Color(s.$2)),
];

/// «تنسيق السعر»: preset, colours, digits, gap, layout, rotation. Sliders
/// preview live on the canvas through [_priceTagPreview] (only the badges of
/// [ids] rebuild) and commit once on release.
extension _PriceTagStudio on _PromoMagazineDialogState {
  List<Widget> _priceTagControls({
    required String k,
    required Set<String> ids,
    required PromoPriceBadgeStyle preset,
    required PromoPriceTagStyle tag,
    required double scale,
    required double minScale,
    required double maxScale,
    required double rotation,
    required bool showOld,
    required String? currency,
    required ValueChanged<_TagChange> onChange,
  }) {
    void preview(PromoTagEdit e) =>
        _priceTagPreview.value = (ids: ids, edit: e);
    void commit(_TagChange c) {
      _priceTagPreview.value = null;
      onChange(c);
    }

    void tagEdit(PromoPriceTagStyle Function(PromoPriceTagStyle) f) =>
        commit(_TagChange(tag: f));

    Widget slider(
      String key,
      String label,
      double value,
      double min,
      double max,
      String Function(double) format,
      PromoPriceTagStyle Function(PromoPriceTagStyle, double) set,
    ) =>
        _LiveSlider(
          sliderKey: Key('$k-$key'),
          label: label,
          value: value,
          min: min,
          max: max,
          format: format,
          onPreview: (v) =>
              preview((tag: (t) => set(t, v), scale: null, rotation: null)),
          onCommit: (v) => tagEdit((t) => set(t, v)),
        );

    Widget colors(
      String key,
      String title,
      Color? value,
      PromoPriceTagStyle Function(PromoPriceTagStyle, Color?) set,
    ) =>
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                    fontSize: 11.5, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 4),
              _colorRow(
                key: Key('$k-$key'),
                value: value,
                palette: _priceTagPalette,
                swatchKey: (c) => Key('$k-$key-${c.toARGB32()}'),
                customKey: '$k-$key-custom',
                onPick: (c) => tagEdit((t) => set(t, c)),
                onClear:
                    value == null ? null : () => tagEdit((t) => set(t, null)),
                clearTooltip: 'لون النمط الافتراضي',
              ),
            ],
          ),
        );

    String pct(double v) => '${(v * 100).round()}%';
    final weight = tag.fontWeight ?? 900;
    return [
      const Text(
        'نمط الشارة',
        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
      ),
      const SizedBox(height: 4),
      Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final s in PromoPriceBadgeStyle.values)
            ChoiceChip(
              key: Key('$k-preset-${s.name}'),
              label: Text(s.label, style: const TextStyle(fontSize: 11)),
              selected: preset == s,
              visualDensity: VisualDensity.compact,
              onSelected: (_) => commit(_TagChange(preset: s)),
            ),
        ],
      ),
      const SizedBox(height: 6),
      _LiveSlider(
        sliderKey: Key('$k-scale'),
        label: 'حجم السعر',
        value: scale,
        min: minScale,
        max: maxScale,
        format: pct,
        onPreview: (v) => preview((tag: null, scale: v, rotation: null)),
        onCommit: (v) => commit(_TagChange(scale: v)),
      ),
      Row(
        children: [
          Expanded(
            child: _LiveSlider(
              sliderKey: Key('$k-rotation'),
              label: 'تدوير',
              value: rotation,
              min: -180,
              max: 180,
              format: (v) => '${v.round()}°',
              onPreview: (v) => preview((tag: null, scale: null, rotation: v)),
              onCommit: (v) => commit(_TagChange(rotation: v)),
            ),
          ),
          TextButton(
            key: Key('$k-rotation-reset'),
            onPressed: rotation == 0
                ? null
                : () => commit(const _TagChange(rotation: 0)),
            child: const Text('0°'),
          ),
        ],
      ),
      Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          FilterChip(
            key: Key('$k-show-old'),
            label: const Text('إظهار سعر البدل المشطوب'),
            selected: showOld,
            onSelected: (v) => commit(_TagChange(showOld: v)),
          ),
          for (final c in const [
            ('EGP', 'EGP'),
            ('ج.م', 'ج.م'),
            ('none', 'بدون عملة'),
          ])
            ChoiceChip(
              key: Key('$k-currency-${c.$1}'),
              label: Text(c.$2),
              selected: (currency ?? 'EGP') == c.$1,
              onSelected: (_) => commit(_TagChange(currency: c.$1)),
            ),
        ],
      ),
      colors(
        'offer-color',
        'لون رقم العرض',
        tag.offerColor,
        (t, c) => t.copyWith(offerColor: c, clearOfferColor: c == null),
      ),
      colors(
        'old-color',
        'لون السعر القديم',
        tag.oldColor,
        (t, c) => t.copyWith(oldColor: c, clearOldColor: c == null),
      ),
      colors(
        'strike-color',
        'لون خط الشطب',
        tag.strikeColor,
        (t, c) => t.copyWith(strikeColor: c, clearStrikeColor: c == null),
      ),
      if (preset != PromoPriceBadgeStyle.minimal) ...[
        colors(
          'bg-color',
          'لون خلفية الشارة',
          tag.bgColor,
          (t, c) => t.copyWith(bgColor: c, clearBg: c == null),
        ),
        colors(
          'bg2-color',
          'لون خلفية السعر القديم',
          tag.bg2Color,
          (t, c) => t.copyWith(bg2Color: c, clearBg2: c == null),
        ),
      ],
      colors(
        'outline-color',
        'حدود الرقم (Outline)',
        tag.outlineColor,
        (t, c) => c == null
            ? t.copyWith(clearOutline: true)
            : t.copyWith(
                outlineColor: c,
                outlineWidth: t.outlineWidth == 0 ? 1.5 : t.outlineWidth,
              ),
      ),
      if (tag.outlineColor != null)
        slider(
          'outline-width',
          'سمك الحدود',
          tag.outlineWidth,
          0,
          4,
          (v) => v.toStringAsFixed(1),
          (t, v) => t.copyWith(outlineWidth: v),
        ),
      const SizedBox(height: 6),
      slider(
        'offer-size',
        'حجم رقم العرض',
        tag.offerSize,
        0.5,
        2,
        pct,
        (t, v) => t.copyWith(offerSize: v),
      ),
      slider(
        'old-size',
        'حجم السعر القديم',
        tag.oldSize,
        0.5,
        2,
        pct,
        (t, v) => t.copyWith(oldSize: v),
      ),
      const Text(
        'سمك الخط',
        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
      ),
      const SizedBox(height: 4),
      Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final (label, w) in promoPriceTagWeights)
            ChoiceChip(
              key: Key('$k-weight-$w'),
              label: Text('$label w$w', style: const TextStyle(fontSize: 11)),
              selected: weight == w,
              visualDensity: VisualDensity.compact,
              onSelected: (_) => tagEdit(
                (t) => w == 900
                    ? t.copyWith(clearFontWeight: true)
                    : t.copyWith(fontWeight: w),
              ),
            ),
        ],
      ),
      const SizedBox(height: 6),
      slider(
        'gap',
        'المسافة بين السعرين',
        tag.gap ?? 0,
        PromoPriceTagStyle.minGap,
        PromoPriceTagStyle.maxGap,
        (v) => '${v.round()}px',
        (t, v) => t.copyWith(gap: v),
      ),
      const Text(
        'اتجاه السعرين',
        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
      ),
      const SizedBox(height: 4),
      Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final l in PromoPriceTagLayout.values)
            ChoiceChip(
              key: Key('$k-layout-${l.name}'),
              label: Text(l.label, style: const TextStyle(fontSize: 11)),
              selected: tag.layout == l,
              visualDensity: VisualDensity.compact,
              onSelected: (on) => tagEdit(
                (t) =>
                    on ? t.copyWith(layout: l) : t.copyWith(clearLayout: true),
              ),
            ),
        ],
      ),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          key: Key('$k-reset'),
          onPressed: tag.isDefault && rotation == 0
              ? null
              : () => commit(_TagChange(
                    rotation: 0,
                    tag: (t) => PromoPriceTagStyle(hideOld: t.hideOld),
                  )),
          icon: const Icon(Icons.restart_alt_rounded, size: 16),
          label: const Text('إعادة تنسيق النمط الافتراضي'),
        ),
      ),
    ];
  }

  /// «محدد X …» banner at the top of the edit tab.
  Widget _batchBanner(String key, String text) => Container(
        key: Key(key),
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFFFFF7ED),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFFFDBA74)),
        ),
        child: Row(
          children: [
            const Icon(Icons.layers_rounded,
                size: 18, color: Color(0xFFC2410C)),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                text,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF9A3412),
                ),
              ),
            ),
          ],
        ),
      );
}
