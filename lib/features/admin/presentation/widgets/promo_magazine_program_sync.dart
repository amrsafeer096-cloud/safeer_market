part of 'promotional_magazine_generator.dart';

/// «معاينة تحديث برامج العروض»: what changed in the programs, ticked by
/// default except removals. Pops the selected change keys.
class _ProgramSyncDialog extends StatefulWidget {
  const _ProgramSyncDialog({
    required this.plan,
    this.lockedRemovals = const {},
  });

  final MagazineProgramSyncPlan plan;

  /// Merged-card primaries: removing them would take the whole card.
  final Set<String> lockedRemovals;

  @override
  State<_ProgramSyncDialog> createState() => _ProgramSyncDialogState();
}

class _ProgramSyncDialogState extends State<_ProgramSyncDialog> {
  late final Set<String> _selected = widget.plan.defaultSelection;

  static String _money(double? v) {
    if (v == null || v <= 0) return '—';
    return v == v.roundToDouble() ? '${v.toInt()}' : v.toStringAsFixed(2);
  }

  bool _locked(MagazineSyncChange c) =>
      c.kind == MagazineSyncKind.removed &&
      widget.lockedRemovals.contains(c.productId);

  String get _summary {
    final p = widget.plan;
    return [
      if (p.pages.isNotEmpty) '+${p.pages.length} صفحة جديدة',
      if (p.items.isNotEmpty) '+${p.items.length} أصناف جديدة',
      if (p.prices.isNotEmpty) '${p.prices.length} تحديثات أسعار',
      if (p.notes.isNotEmpty) '${p.notes.length} تحديث ملاحظات',
      if (p.removed.isNotEmpty) '${p.removed.length} أصناف محذوفة',
    ].join(' • ');
  }

  ({String title, String? subtitle}) _describe(MagazineSyncChange c) {
    final where = 'برنامج ${c.programLabel} • صفحة ${c.page}';
    switch (c.kind) {
      case MagazineSyncKind.page:
        final name = c.newName?.trim() ?? '';
        return (
          title: name.isEmpty ? 'صفحة ${c.page}' : 'صفحة ${c.page} • $name',
          subtitle: 'برنامج ${c.programLabel} • ${c.lines.length} صنف'
              '${(c.newNote?.trim() ?? '').isEmpty ? '' : ' • ملاحظة: ${c.newNote!.trim()}'}',
        );
      case MagazineSyncKind.item:
      case MagazineSyncKind.removed:
        return (title: c.title ?? c.productId ?? '', subtitle: where);
      case MagazineSyncKind.price:
        final line = c.line!;
        return (
          title: c.title ?? c.productId ?? '',
          subtitle: '$where • ${_money(c.oldPrice)} / ${_money(c.oldOffer)}'
              ' ← ${_money(line.retailPrice)} / ${_money(line.offerPrice)}',
        );
      case MagazineSyncKind.note:
        final parts = <String>[
          if (c.oldName != c.newName)
            'الاسم: «${c.oldName ?? ''}» ← «${c.newName ?? ''}»',
          if (c.oldNote != c.newNote)
            'الملاحظة: «${c.oldNote ?? ''}» ← «${c.newNote ?? ''}»',
        ];
        return (title: where, subtitle: parts.join('\n'));
    }
  }

  Widget _section(
    MagazineSyncKind kind,
    String label,
    List<MagazineSyncChange> changes, {
    Widget? warning,
  }) {
    if (changes.isEmpty) return const SizedBox.shrink();
    final selectable = [
      for (final c in changes)
        if (!_locked(c)) c.key,
    ];
    final on = selectable.where(_selected.contains).length;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CheckboxListTile(
            key: Key('sync-section-${kind.name}'),
            tristate: true,
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            value: on == 0
                ? false
                : on == selectable.length
                    ? true
                    : null,
            onChanged: selectable.isEmpty
                ? null
                : (_) => setState(() {
                      if (on == selectable.length) {
                        _selected.removeAll(selectable);
                      } else {
                        _selected.addAll(selectable);
                      }
                    }),
            title: Text(
              '$label (${changes.length})',
              style: const TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
          if (warning != null) warning,
          for (final c in changes)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 24),
              child: Builder(builder: (context) {
                final text = _describe(c);
                final locked = _locked(c);
                return CheckboxListTile(
                  key: Key('sync-row-${c.key}'),
                  dense: true,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _selected.contains(c.key),
                  onChanged: locked
                      ? null
                      : (v) => setState(() {
                            if (v == true) {
                              _selected.add(c.key);
                            } else {
                              _selected.remove(c.key);
                            }
                          }),
                  title: Text(
                    text.title,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    locked
                        ? '${text.subtitle} • ضمن كارت مدمج — فك الدمج أولاً'
                        : text.subtitle ?? '',
                  ),
                );
              }),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final plan = widget.plan;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        key: const Key('program-sync-dialog'),
        title: const Text('معاينة تحديث برامج العروض'),
        content: SizedBox(
          width: 640,
          height: 520,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                key: const Key('sync-summary'),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFEFF6FF),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFFBFDBFE)),
                ),
                child: Text(
                  'تم العثور على: $_summary',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF1E3A8A),
                  ),
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'الصفحات الحالية وتصميمها لا تتغير — الجديد يضاف في آخر الصفحة '
                'أو بعد آخر صفحة للبرنامج.',
                style: TextStyle(fontSize: 12, color: Color(0xFF475569)),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: ListView(
                  children: [
                    _section(
                        MagazineSyncKind.page, 'صفحات جديدة', plan.pages),
                    _section(
                        MagazineSyncKind.item, 'أصناف جديدة', plan.items),
                    _section(MagazineSyncKind.price, 'تحديث الأسعار',
                        plan.prices),
                    _section(MagazineSyncKind.note,
                        'تحديث أسماء وملاحظات الصفحات', plan.notes),
                    _section(
                      MagazineSyncKind.removed,
                      'أصناف محذوفة من البرنامج',
                      plan.removed,
                      warning: Container(
                        margin: const EdgeInsetsDirectional.only(
                            start: 24, bottom: 4),
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFFBEB),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: const Color(0xFFF59E0B)),
                        ),
                        child: const Text(
                          'تحذير: هذه الأصناف لم تعد في البرنامج. تحديدها يخفي '
                          'كروتها من المجلة (يمكن التراجع بـ Ctrl+Z).',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF92400E),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const Key('sync-cancel'),
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('إلغاء'),
          ),
          FilledButton.icon(
            key: const Key('sync-apply'),
            onPressed: _selected.isEmpty
                ? null
                : () => Navigator.of(context).pop({..._selected}),
            icon: const Icon(Icons.check_rounded, size: 18),
            label: Text('تطبيق التحديثات المحددة (${_selected.length})'),
          ),
        ],
      ),
    );
  }
}
