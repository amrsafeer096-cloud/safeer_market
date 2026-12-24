part of 'promotional_magazine_generator.dart';

/// Brand colours for zone backgrounds (Watania orange, La Ville green, Three
/// Chefs blue, Atyab yellow, …).
const _zoneBrandColors = <(String, Color)>[
  ('برتقالي', Color(0xFFF26B1D)),
  ('أخضر', Color(0xFF2E8B3A)),
  ('أزرق', Color(0xFF1D4ED8)),
  ('أصفر', Color(0xFFF5C518)),
  ('أحمر', Color(0xFFD32F2F)),
  ('كحلي', Color(0xFF0B3D6E)),
  ('رمادي فاتح', Color(0xFFF1F5F9)),
  ('أبيض', Color(0xFFFFFFFF)),
];

/// «خلفية الشركة / إطار الصفحة» and «تقسيم الصفحة لشركات» (الصفحة tab).
extension _PageFrameTools on _PromoMagazineDialogState {
  List<Widget> _pageFrameSections(int page) {
    if (!_canFramePage(page)) return const [];
    final f = _frameOf(page);
    return [
      ..._rowAlignTools(page, f),
      _accordion(
        'صور التصميم والخلفيات',
        icon: Icons.wallpaper_rounded,
        initiallyExpanded: f.hasBackground,
        [..._designLayerTools(page, f), ..._backgroundTools(page, f)],
      ),
      KeyedSubtree(
        key: ValueKey('content-bg-section-$_contentBgSelected'),
        child: _accordion(
          'خلفية منطقة الأصناف — خلف الكروت',
          icon: Icons.format_color_fill_rounded,
          initiallyExpanded: f.hasContentBg || _contentBgSelected,
          [..._contentBgTools(page, f)],
        ),
      ),
      _accordion(
        'تقسيم الصفحة لشركات',
        icon: Icons.dashboard_customize_outlined,
        initiallyExpanded: f.split != PromoZoneSplit.none,
        [..._zoneTools(page, f)],
      ),
    ];
  }

  Widget _imageButtons({
    required String prefix,
    required VoidCallback onUpload,
    required VoidCallback onPaste,
    VoidCallback? onClear,
    String uploadLabel = 'رفع خلفية (صورة / PDF)',
  }) {
    final armed = _bgPasteTarget != null;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        FilledButton.tonalIcon(
          key: Key('$prefix-upload'),
          onPressed: _busy ? null : onUpload,
          icon: const Icon(Icons.upload_file_rounded, size: 16),
          label: Text(uploadLabel),
        ),
        OutlinedButton.icon(
          key: Key('$prefix-paste'),
          onPressed: onPaste,
          icon: Icon(
            armed ? Icons.keyboard_rounded : Icons.content_paste_rounded,
            size: 16,
          ),
          label: const Text('لصق خلفية (Ctrl+V)'),
        ),
        if (onClear != null)
          TextButton.icon(
            key: Key('$prefix-clear'),
            onPressed: onClear,
            style: TextButton.styleFrom(
              foregroundColor: const Color(0xFFDC2626),
            ),
            icon: const Icon(Icons.delete_outline_rounded, size: 16),
            label: const Text('حذف الخلفية'),
          ),
      ],
    );
  }

  Widget _fitChips(
    PromoPageBgFit value,
    ValueChanged<PromoPageBgFit> onPick, {
    String prefix = 'frame-fit',
  }) {
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final fit in PromoPageBgFit.values)
          ChoiceChip(
            key: Key('$prefix-${fit.name}'),
            visualDensity: VisualDensity.compact,
            label: Text(fit.label, style: const TextStyle(fontSize: 11.5)),
            selected: value == fit,
            onSelected: (_) => onPick(fit),
          ),
      ],
    );
  }

  /// Moves locally while dragged; [onCommit] once on release (one undo
  /// step, one page reflow). [onPreview] may drive a canvas notifier.
  Widget _frameSlider({
    required Key key,
    required String label,
    required double value,
    required double max,
    required ValueChanged<double> onCommit,
    ValueChanged<double>? onPreview,
    double min = 0,
    String Function(double v)? format,
  }) {
    return _LiveSlider(
      sliderKey: key,
      label: label,
      value: value,
      min: min,
      max: max,
      format: format ?? (v) => '${(v * 100).round()}%',
      onPreview: onPreview,
      onCommit: onCommit,
    );
  }

  /// «خلفية منطقة الأصناف»: colour / image of the band behind the cards.
  List<Widget> _contentBgTools(int page, PromoPageFrame f) {
    final color = f.contentBgColor;
    final image = f.contentBgImage;
    return [
      Text(
        'تلوّن المنطقة بين الهيدر والفوتر فقط (خلف الكروت). '
        'اضغط مكاناً فارغاً بين الكروت ثم Ctrl+V للصق صورة أو كود لون.',
        style: TextStyle(fontSize: 11, color: context.palette.muted),
      ),
      const SizedBox(height: 6),
      _colorRow(
        key: const Key('content-bg-colors'),
        value: color,
        swatchKey: (c) => Key('content-bg-${c.toARGB32()}'),
        customKey: 'content-bg-custom',
        onPick: (c) => _setContentBgColor(page, c),
        onClear: color == null
            ? null
            : () => _editFrame(
                  page,
                  (f) => f.copyWith(clearContentBgColor: true),
                ),
      ),
      const SizedBox(height: 4),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          OutlinedButton.icon(
            key: const Key('content-bg-copy-color'),
            onPressed:
                color == null ? null : () => unawaited(_copyContentBgColor(color)),
            icon: const Icon(Icons.copy_rounded, size: 16),
            label: const Text('نسخ اللون'),
          ),
          OutlinedButton.icon(
            key: const Key('content-bg-paste-color'),
            onPressed: () => unawaited(_pasteContentBgColor(page)),
            icon: const Icon(Icons.content_paste_rounded, size: 16),
            label: const Text('لصق لون'),
          ),
          OutlinedButton.icon(
            key: const Key('content-bg-apply-all'),
            onPressed: f.hasContentBg ? () => _contentBgToAllPages(f) : null,
            icon: const Icon(Icons.library_add_check_outlined, size: 16),
            label: const Text('تطبيق على كل الصفحات'),
          ),
        ],
      ),
      const Divider(height: 18),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          FilledButton.tonalIcon(
            key: const Key('content-bg-paste-image'),
            onPressed: () => unawaited(_pasteContentBgImage(page)),
            icon: const Icon(Icons.content_paste_go_rounded, size: 16),
            label: const Text('لصق صورة (Ctrl+V)'),
          ),
          OutlinedButton.icon(
            key: const Key('content-bg-upload'),
            onPressed:
                _busy ? null : () => unawaited(_uploadContentBgImage(page)),
            icon: const Icon(Icons.upload_file_rounded, size: 16),
            label: const Text('رفع صورة'),
          ),
        ],
      ),
      if (image != null) ...[
        const SizedBox(height: 6),
        Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Image.memory(image, width: 44, height: 44, fit: BoxFit.cover),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (final fit in const [
                    PromoContentBgFit.cover,
                    PromoContentBgFit.tile,
                    PromoContentBgFit.fill,
                    PromoContentBgFit.contain,
                  ])
                    ChoiceChip(
                      key: Key('content-bg-fit-${fit.name}'),
                      label: Text(fit.label, style: const TextStyle(fontSize: 11)),
                      selected: f.contentBgFit == fit,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => _editFrame(
                        page,
                        (f) => f.copyWith(contentBgFit: fit),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        _frameSlider(
          key: const Key('content-bg-opacity'),
          label: 'شفافية الصورة',
          value: f.contentBgOpacity,
          min: 0.05,
          max: 1,
          onCommit: (v) =>
              _editFrame(page, (f) => f.copyWith(contentBgOpacity: v)),
        ),
        TextButton.icon(
          key: const Key('content-bg-remove-image'),
          onPressed: () =>
              _editFrame(page, (f) => f.copyWith(clearContentBgImage: true)),
          icon: const Icon(Icons.delete_outline_rounded, size: 16),
          label: const Text('حذف الصورة'),
        ),
      ],
      TextButton.icon(
        key: const Key('content-bg-reset'),
        onPressed: f.hasContentBg
            ? () => _editFrame(
                  page,
                  (f) => f.copyWith(
                    clearContentBgColor: true,
                    clearContentBgImage: true,
                    contentBgFit: PromoContentBgFit.cover,
                    contentBgOpacity: 1,
                  ),
                )
            : null,
        icon: const Icon(Icons.restart_alt_rounded, size: 16),
        label: const Text('إعادة لون الثيم الافتراضي'),
      ),
    ];
  }

  List<Widget> _backgroundTools(int page, PromoPageFrame f) {
    return [
      const Divider(height: 18),
      SwitchListTile(
        key: const Key('frame-hide-chrome'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: const Text('إخفاء هيدر وفوتر سفير الافتراضي'),
        subtitle: const Text(
          'يُفعَّل تلقائياً مع خلفية صفحة كاملة لها هيدر وفوتر خاصين بها',
          style: TextStyle(fontSize: 11),
        ),
        value: f.hideDefaultHeaderFooter,
        onChanged: (v) =>
            _editFrame(page, (f) => f.copyWith(hideDefaultHeaderFooter: v)),
      ),
      _sectionTitle('منطقة أمان الأصناف'),
      SwitchListTile(
        key: const Key('frame-adjust-safe'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: const Text('ضبط منطقة الأمان (أدلة قابلة للسحب على الصفحة)'),
        value: f.adjustSafeArea || f.hasBackground,
        onChanged: f.hasBackground
            ? null
            : (v) => _editFrame(page, (f) => f.copyWith(adjustSafeArea: v)),
      ),
      _frameSlider(
        key: const Key('frame-safe-top'),
        label: 'حد علوي',
        value: f.safeTop,
        max: PromoPageFrame.maxInset,
        onPreview: (v) => _framePreview.value = f.copyWith(safeTop: v),
        onCommit: (v) => _commitFrame(page, f.copyWith(safeTop: v)),
      ),
      _frameSlider(
        key: const Key('frame-safe-bottom'),
        label: 'حد سفلي',
        value: f.safeBottom,
        max: PromoPageFrame.maxInset,
        onPreview: (v) => _framePreview.value = f.copyWith(safeBottom: v),
        onCommit: (v) => _commitFrame(page, f.copyWith(safeBottom: v)),
      ),
      _frameSlider(
        key: const Key('frame-safe-sides'),
        label: 'هوامش جانبية',
        value: f.safeLeft,
        max: 0.25,
        onPreview: (v) =>
            _framePreview.value = f.copyWith(safeLeft: v, safeRight: v),
        onCommit: (v) =>
            _commitFrame(page, f.copyWith(safeLeft: v, safeRight: v)),
      ),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          key: const Key('frame-safe-reset'),
          onPressed: () => _editFrame(
            page,
            (f) => f.hasBackground
                ? f.copyWith(
                    safeTop: PromoPageFrame.brandedTop,
                    safeBottom: PromoPageFrame.brandedBottom,
                    safeLeft: PromoPageFrame.brandedSide,
                    safeRight: PromoPageFrame.brandedSide,
                  )
                : f.copyWith(safeTop: 0, safeBottom: 0, safeLeft: 0, safeRight: 0),
          ),
          icon: const Icon(Icons.restart_alt_rounded, size: 16),
          label: const Text('إعادة ضبط الهوامش'),
        ),
      ),
      _sectionTitle('شكل الكروت على الخلفية'),
      Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          for (final s in PromoCardSurface.values)
            ChoiceChip(
              key: Key('frame-surface-${s.name}'),
              visualDensity: VisualDensity.compact,
              label: Text(s.label, style: const TextStyle(fontSize: 11.5)),
              selected: (f.cardSurface ?? PromoCardSurface.white) == s,
              onSelected: (_) =>
                  _editFrame(page, (f) => f.copyWith(cardSurface: s)),
            ),
        ],
      ),
    ];
  }

  List<Widget> _zoneTools(int page, PromoPageFrame f) {
    final split = f.split;
    final zone = split == PromoZoneSplit.none
        ? null
        : (_frameZone ?? 0).clamp(0, split.zoneCount - 1);
    return [
      for (final s in PromoZoneSplit.values)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: ChoiceChip(
            key: Key('zone-split-${s.name}'),
            visualDensity: VisualDensity.compact,
            label: Text(s.label, style: const TextStyle(fontSize: 12)),
            selected: split == s,
            onSelected: (_) {
              if (split != s) _setZoneSplit(page, s);
            },
          ),
        ),
      if (zone != null) ...[
        _frameSlider(
          key: const Key('zone-gap'),
          label: 'المسافة بين المناطق',
          value: f.zoneGap,
          max: 16,
          format: (v) => '${v.round()}px',
          onCommit: (v) => _commitFrame(page, f.copyWith(zoneGap: v)),
        ),
        Text(
          'اسحب الفواصل الزرقاء على الصفحة لتغيير نسبة كل شركة (مثلاً 60% / 40%).',
          style: TextStyle(fontSize: 11, color: context.palette.muted),
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            key: const Key('zone-ratios-reset'),
            onPressed: () => _editFrame(
              page,
              (f) => f.copyWith(ratios: f.split.defaultRatios),
            ),
            icon: const Icon(Icons.restart_alt_rounded, size: 16),
            label: const Text('تقسيم متساوٍ'),
          ),
        ),
        ..._zoneDistribution(page, f),
        ..._zoneSettings(page, f, zone),
      ],
    ];
  }

  List<Widget> _zoneDistribution(int page, PromoPageFrame f) {
    final slots = _slotsForPage(page, _pages[page]);
    final byId = {for (final p in slots) p.id: p};
    final buckets = f.bucket([for (final p in slots) p.id]);
    return [
      _sectionTitle('توزيع أصناف الصفحة على المناطق'),
      Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          OutlinedButton.icon(
            key: const Key('zone-distribute-brand'),
            onPressed: () => _redistributeZones(page, byBrand: true),
            icon: const Icon(Icons.auto_awesome_rounded, size: 16),
            label: const Text('توزيع تلقائي حسب الشركة'),
          ),
          OutlinedButton.icon(
            key: const Key('zone-distribute-even'),
            onPressed: () => _redistributeZones(page, byBrand: false),
            icon: const Icon(Icons.view_week_outlined, size: 16),
            label: const Text('توزيع بالتساوي'),
          ),
        ],
      ),
      const SizedBox(height: 4),
      Text(
        'اسحب أي صنف إلى منطقة أخرى، أو حدد أصنافاً في تبويب «الأصناف» وانقلها.',
        style: TextStyle(fontSize: 11, color: context.palette.muted),
      ),
      const SizedBox(height: 6),
      for (var z = 0; z < buckets.length; z++)
        DragTarget<String>(
          key: Key('zone-drop-$z'),
          onWillAcceptWithDetails: (d) => f.zoneOf[d.data] != z,
          onAcceptWithDetails: (d) => _moveToZone(page, [d.data], z),
          builder: (context, candidate, _) {
            final active = candidate.isNotEmpty;
            final selected = (_frameZone ?? 0) == z;
            return GestureDetector(
              onTap: () => _selectFrameZone(z),
              child: Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: active
                      ? const Color(0xFFDBEAFE)
                      : (f.zoneAt(z).bgColor ?? Colors.white)
                          .withValues(alpha: 0.12),
                  border: Border.all(
                    color: selected
                        ? const Color(0xFF2563EB)
                        : context.palette.border,
                    width: selected ? 2 : 1,
                  ),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'المنطقة ${z + 1}'
                            '${f.zoneAt(z).title.trim().isEmpty ? '' : ' — ${f.zoneAt(z).title.trim()}'}'
                            ' (${buckets[z].length})',
                            style: const TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 12,
                            ),
                          ),
                        ),
                        IconButton(
                          key: Key('zone-pull-$z'),
                          tooltip: 'سحب أصناف من صفحة أخرى',
                          visualDensity: VisualDensity.compact,
                          onPressed: () =>
                              unawaited(_pullItemsIntoZone(page, z)),
                          icon: const Icon(Icons.playlist_add_rounded, size: 18),
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      children: [
                        for (final id in buckets[z])
                          if (byId[id] case final p?)
                            Draggable<String>(
                              key: Key('zone-item-$id'),
                              data: id,
                              feedback: Material(
                                color: Colors.transparent,
                                child: _zoneChip(p.name, dragging: true),
                              ),
                              childWhenDragging: Opacity(
                                opacity: 0.35,
                                child: _zoneChip(p.name),
                              ),
                              child: PopupMenuButton<int>(
                                tooltip: 'نقل إلى منطقة',
                                onSelected: (target) =>
                                    _moveToZone(page, [id], target),
                                itemBuilder: (_) => [
                                  for (var t = 0; t < buckets.length; t++)
                                    if (t != z)
                                      PopupMenuItem(
                                        value: t,
                                        child: Text('نقل إلى المنطقة ${t + 1}'),
                                      ),
                                ],
                                child: _zoneChip(p.name),
                              ),
                            ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        ),
    ];
  }

  Widget _zoneChip(String name, {bool dragging = false}) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 150),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: dragging ? const Color(0xFF2563EB) : const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: const Color(0xFFCBD5E1)),
      ),
      child: Text(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: dragging ? Colors.white : const Color(0xFF0F172A),
        ),
      ),
    );
  }

  List<Widget> _zoneSettings(int page, PromoPageFrame f, int z) {
    final zone = f.zoneAt(z);
    void set(PromoPageZone next) => _editFrame(page, (f) => f.withZone(z, next));
    Widget swatches({
      required Key key,
      required Color? value,
      required ValueChanged<Color> onPick,
      VoidCallback? onClear,
    }) =>
        _colorRow(
          key: key,
          value: value,
          onPick: onPick,
          onClear: onClear,
          customKey: '${(key as ValueKey<String>).value}-custom',
        );
    return [
      const Divider(height: 20),
      Row(
        children: [
          const Expanded(
            child: Text(
              'إعدادات المنطقة المحددة',
              style: TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
            ),
          ),
          for (var i = 0; i < f.split.zoneCount; i++)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 4),
              child: ChoiceChip(
                key: Key('zone-select-$i'),
                visualDensity: VisualDensity.compact,
                label: Text('م${i + 1}'),
                selected: i == z,
                onSelected: (_) => _selectFrameZone(i),
              ),
            ),
        ],
      ),
      _sectionTitle('خلفية المنطقة'),
      _imageButtons(
        prefix: 'zone-bg',
        uploadLabel: 'رفع خلفية للمنطقة',
        onUpload: () => unawaited(_pickFrameBackground(page, zone: z)),
        onPaste: () => unawaited(_pasteFrameBackground(page, zone: z)),
        onClear: zone.backgroundBytes == null
            ? null
            : () => set(zone.copyWith(clearBackground: true)),
      ),
      if (zone.backgroundBytes != null) ...[
        const SizedBox(height: 4),
        _fitChips(
          zone.bgFit,
          (fit) => set(zone.copyWith(bgFit: fit)),
          prefix: 'zone-fit',
        ),
      ],
      const SizedBox(height: 6),
      const Text('لون الشركة', style: TextStyle(fontSize: 12)),
      const SizedBox(height: 4),
      swatches(
        key: const Key('zone-color'),
        value: zone.bgColor,
        onPick: (c) => set(zone.copyWith(bgColor: c)),
        onClear: zone.bgColor == null
            ? null
            : () => set(zone.copyWith(clearColors: true)),
      ),
      if (zone.bgColor != null) ...[
        const SizedBox(height: 6),
        const Text('لون ثاني (تدرج)', style: TextStyle(fontSize: 12)),
        const SizedBox(height: 4),
        swatches(
          key: const Key('zone-color2'),
          value: zone.bgColor2,
          onPick: (c) => set(zone.copyWith(bgColor2: c)),
          onClear: zone.bgColor2 == null
              ? null
              : () => set(zone.copyWith(clearColor2: true)),
        ),
      ],
      _sectionTitle('شريط لوجو / اسم الشركة'),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          OutlinedButton.icon(
            key: const Key('zone-logo-upload'),
            onPressed: () => unawaited(_pickZoneLogo(page, z)),
            icon: const Icon(Icons.image_outlined, size: 16),
            label: Text(zone.logoBytes == null ? 'رفع لوجو' : 'تغيير اللوجو'),
          ),
          if (zone.logoBytes != null)
            TextButton(
              onPressed: () => set(zone.copyWith(clearLogo: true)),
              child: const Text('حذف اللوجو'),
            ),
        ],
      ),
      const SizedBox(height: 6),
      _StudioTextField(
        key: ValueKey('zone-title-$page-$z'),
        fieldKey: const Key('zone-title-field'),
        text: zone.title,
        labelText: 'اسم الشركة على المنطقة (اختياري)',
        maxLines: 1,
        onChanged: (v) => set(zone.copyWith(title: v)),
      ),
      if (zone.hasLogoStrip) ...[
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          children: [
            for (final a in PromoZoneLogoAlign.values)
              ChoiceChip(
                visualDensity: VisualDensity.compact,
                label: Text(a.label),
                selected: zone.logoAlign == a,
                onSelected: (_) => set(zone.copyWith(logoAlign: a)),
              ),
          ],
        ),
        _frameSlider(
          key: const Key('zone-logo-height'),
          label: 'ارتفاع الشريط',
          value: zone.logoHeight,
          min: 0.06,
          max: 0.4,
          onCommit: (v) => set(zone.copyWith(logoHeight: v)),
        ),
      ],
      _sectionTitle('هوامش داخلية للمنطقة'),
      _frameSlider(
        key: const Key('zone-pad-top'),
        label: 'أعلى',
        value: zone.padTop,
        max: 0.4,
        onCommit: (v) => set(zone.copyWith(padTop: v)),
      ),
      _frameSlider(
        key: const Key('zone-pad-bottom'),
        label: 'أسفل',
        value: zone.padBottom,
        max: 0.4,
        onCommit: (v) => set(zone.copyWith(padBottom: v)),
      ),
      _frameSlider(
        key: const Key('zone-pad-side'),
        label: 'الجوانب',
        value: zone.padSide,
        max: 0.3,
        onCommit: (v) => set(zone.copyWith(padSide: v)),
      ),
      _sectionTitle('إطار المنطقة'),
      _frameSlider(
        key: const Key('zone-radius'),
        label: 'استدارة الأركان',
        value: zone.radius,
        max: 40,
        format: (v) => '${v.round()}',
        onCommit: (v) => set(zone.copyWith(radius: v)),
      ),
      _frameSlider(
        key: const Key('zone-border'),
        label: 'سُمك الإطار',
        value: zone.borderWidth,
        max: 8,
        format: (v) => v.toStringAsFixed(1),
        onCommit: (v) => set(zone.copyWith(borderWidth: v)),
      ),
      if (zone.borderWidth > 0)
        swatches(
          key: const Key('zone-border-color'),
          value: zone.borderColor,
          onPick: (c) => set(zone.copyWith(borderColor: c)),
        ),
      _sectionTitle('شبكة أصناف المنطقة'),
      Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          for (final c in const [0, 1, 2, 3, 4, 5])
            ChoiceChip(
              key: Key('zone-cols-$c'),
              visualDensity: VisualDensity.compact,
              label: Text(c == 0 ? 'تلقائي' : '$c أعمدة'),
              selected: zone.columns == c,
              onSelected: (_) => set(zone.copyWith(columns: c)),
            ),
        ],
      ),
      const SizedBox(height: 6),
      const Text('محاذاة الصف الأخير', style: TextStyle(fontSize: 12)),
      const SizedBox(height: 4),
      Wrap(
        spacing: 4,
        runSpacing: 4,
        children: [
          ChoiceChip(
            visualDensity: VisualDensity.compact,
            label: const Text('مثل الصفحة', style: TextStyle(fontSize: 11.5)),
            selected: zone.lastRowAlign == null,
            onSelected: (_) => set(zone.copyWith(clearLastRowAlign: true)),
          ),
          for (final a in PromoRowAlign.values)
            ChoiceChip(
              key: Key('zone-last-row-${a.name}'),
              visualDensity: VisualDensity.compact,
              label: Text(a.label, style: const TextStyle(fontSize: 11.5)),
              selected: zone.lastRowAlign == a,
              onSelected: (_) => set(zone.copyWith(lastRowAlign: a)),
            ),
        ],
      ),
      SwitchListTile(
        key: const Key('zone-hero'),
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: const Text('أول صنف كبير (Bento)'),
        value: zone.heroFirst,
        onChanged: (v) => set(zone.copyWith(heroFirst: v)),
      ),
      const Text('شكل الكروت في المنطقة', style: TextStyle(fontSize: 12)),
      const SizedBox(height: 4),
      Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          ChoiceChip(
            visualDensity: VisualDensity.compact,
            label: const Text('مثل الصفحة', style: TextStyle(fontSize: 11.5)),
            selected: zone.surface == null,
            onSelected: (_) => set(zone.copyWith(clearSurface: true)),
          ),
          for (final s in PromoCardSurface.values)
            ChoiceChip(
              key: Key('zone-surface-${s.name}'),
              visualDensity: VisualDensity.compact,
              label: Text(s.label, style: const TextStyle(fontSize: 11.5)),
              selected: zone.surface == s,
              onSelected: (_) => set(zone.copyWith(surface: s)),
            ),
        ],
      ),
    ];
  }

  /// «نقل المحدد إلى المنطقة» in the الأصناف tab of a split page.
  List<Widget> _zoneMoveChips(int page, Set<String> sel) {
    if (sel.isEmpty || !_canFramePage(page)) return const [];
    final f = _frameOf(page);
    if (f.split == PromoZoneSplit.none) return const [];
    return [
      Wrap(
        spacing: 4,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Text('نقل المحدد إلى:', style: TextStyle(fontSize: 12)),
          for (var z = 0; z < f.split.zoneCount; z++)
            ActionChip(
              key: Key('items-to-zone-$z'),
              visualDensity: VisualDensity.compact,
              label: Text('المنطقة ${z + 1}'),
              onPressed: () => _moveToZone(page, sel, z),
            ),
        ],
      ),
    ];
  }
}

class _PullItemsDialog extends StatefulWidget {
  const _PullItemsDialog({
    required this.options,
    required this.pageName,
    required this.zone,
  });

  final List<({int page, Product product})> options;
  final String Function(int page) pageName;
  final int zone;

  @override
  State<_PullItemsDialog> createState() => _PullItemsDialogState();
}

class _PullItemsDialogState extends State<_PullItemsDialog> {
  final _picked = <String>{};
  var _query = '';

  @override
  Widget build(BuildContext context) {
    final q = _query.trim();
    final rows = [
      for (final o in widget.options)
        if (q.isEmpty || arabicSearchContains(o.product.name, q)) o,
    ];
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: Text('سحب أصناف إلى المنطقة ${widget.zone + 1}'),
        content: SizedBox(
          width: 460,
          height: 460,
          child: Column(
            children: [
              TextField(
                decoration: const InputDecoration(
                  prefixIcon: Icon(Icons.search_rounded, size: 18),
                  hintText: 'بحث',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
              const SizedBox(height: 6),
              Expanded(
                child: ListView.builder(
                  itemCount: rows.length,
                  itemBuilder: (_, i) {
                    final o = rows[i];
                    return CheckboxListTile(
                      dense: true,
                      value: _picked.contains(o.product.id),
                      title: Text(o.product.name,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(widget.pageName(o.page)),
                      onChanged: (v) => setState(() {
                        if (v == true) {
                          _picked.add(o.product.id);
                        } else {
                          _picked.remove(o.product.id);
                        }
                      }),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: _picked.isEmpty
                ? null
                : () => Navigator.pop(context, Set<String>.from(_picked)),
            child: Text('نقل ${_picked.length} صنف'),
          ),
        ],
      ),
    );
  }
}

/// Sidebar slider that keeps its own value while dragged, so only this row
/// rebuilds per tick; the studio sees one [onCommit] on release.
class _LiveSlider extends StatefulWidget {
  const _LiveSlider({
    required this.sliderKey,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.format,
    required this.onCommit,
    this.onPreview,
  });

  final Key sliderKey;
  final String label;
  final double value;
  final double min;
  final double max;
  final String Function(double v) format;
  final ValueChanged<double> onCommit;
  final ValueChanged<double>? onPreview;

  @override
  State<_LiveSlider> createState() => _LiveSliderState();
}

class _LiveSliderState extends State<_LiveSlider> {
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final value =
        (_drag ?? widget.value).clamp(widget.min, widget.max).toDouble();
    return Row(
      children: [
        SizedBox(
          width: 92,
          child: Text(widget.label, style: const TextStyle(fontSize: 12)),
        ),
        Expanded(
          child: Slider(
            key: widget.sliderKey,
            value: value,
            min: widget.min,
            max: widget.max,
            onChanged: (v) {
              setState(() => _drag = v);
              widget.onPreview?.call(v);
            },
            onChangeEnd: (v) {
              setState(() => _drag = null);
              widget.onCommit(v);
            },
          ),
        ),
        SizedBox(
          width: 40,
          child: Text(
            widget.format(value),
            textAlign: TextAlign.end,
            style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
  }
}
