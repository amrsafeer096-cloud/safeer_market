part of 'promotional_magazine_generator.dart';

/// Name of the staff member on shift (project created_by / updated_by).
String? _activeStaffName(BuildContext context) {
  try {
    final name = ProviderScope.containerOf(context, listen: false)
        .read(staffSessionProvider)
        ?.name
        .trim();
    return name == null || name.isEmpty ? null : name;
  } catch (_) {
    return null;
  }
}

/// What «مشاريع مجلة العروض» decided: resume a saved project or start new.
class MagazineLaunchChoice {
  const MagazineLaunchChoice.newMagazine() : resumeProjectId = null;
  const MagazineLaunchChoice.resume(String this.resumeProjectId);

  final String? resumeProjectId;
}

final _launcherDate = DateFormat('yyyy/MM/dd – HH:mm');

/// Shown before «إنشاء مجلة عروض». No saved projects → new magazine right
/// away. With [programIds] (from «فتح في مجلة العروض») only a draft that has
/// one of those programs is offered. Null = cancelled.
Future<MagazineLaunchChoice?> pickMagazineProject(
  BuildContext context, {
  List<String> programIds = const [],
}) async {
  final repository = MagazineProjectRepository.active;
  final projects = await showDialog<List<MagazineProjectSummary>>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _MagazineProjectsLoader(repository: repository),
      ) ??
      const <MagazineProjectSummary>[];
  if (!context.mounted) return null;
  if (projects.isEmpty) return const MagazineLaunchChoice.newMagazine();

  if (programIds.isNotEmpty) {
    final wanted = programIds.toSet();
    final match = projects
        .where((p) => p.programIds.any(wanted.contains))
        .firstOrNull;
    if (match == null) return const MagazineLaunchChoice.newMagazine();
    return showDialog<MagazineLaunchChoice>(
      context: context,
      builder: (_) => _MagazineProgramDraftDialog(project: match),
    );
  }

  return showDialog<MagazineLaunchChoice>(
    context: context,
    builder: (_) => _MagazineLauncherDialog(
      repository: repository,
      projects: projects,
      actor: _activeStaffName(context),
    ),
  );
}

/// Reopens a saved project exactly as it was left.
Future<void> openMagazineProject(BuildContext context, String projectId) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _studioScaffold(_MagazineProgramsHost(
        products: const [],
        resumeProjectId: projectId,
      )),
    ),
  );
}

class _MagazineProjectsLoader extends StatefulWidget {
  const _MagazineProjectsLoader({required this.repository});

  final MagazineProjectRepository repository;

  @override
  State<_MagazineProjectsLoader> createState() =>
      _MagazineProjectsLoaderState();
}

class _MagazineProjectsLoaderState extends State<_MagazineProjectsLoader> {
  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    var projects = const <MagazineProjectSummary>[];
    try {
      projects = await widget.repository
          .list()
          .timeout(const Duration(seconds: 12));
    } catch (e) {
      // Saved projects unavailable: still let the user build a magazine.
      debugPrint('magazine projects list: $e');
    }
    if (mounted) Navigator.of(context).pop(projects);
  }

  @override
  Widget build(BuildContext context) {
    return const Directionality(
      textDirection: TextDirection.rtl,
      child: Center(
        child: Card(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 28, vertical: 22),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.4),
                ),
                SizedBox(width: 14),
                Text(
                  'جاري تحميل مشاريع المجلة…',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _projectProgress(MagazineProjectSummary p) =>
    'محفوظ ${p.savedPagesCount} من ${p.totalPages} صفحة';

String _projectSavedAt(MagazineProjectSummary p) {
  final at = p.updatedAt ?? p.createdAt;
  return at == null ? 'لم يُحفظ بعد' : _launcherDate.format(at);
}

/// «فتح في مجلة العروض» on a program that already has a saved draft.
class _MagazineProgramDraftDialog extends StatelessWidget {
  const _MagazineProgramDraftDialog({required this.project});

  final MagazineProjectSummary project;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        key: const Key('magazine-program-draft-dialog'),
        title: const Text('توجد مجلة محفوظة لهذا البرنامج'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                project.title,
                style: const TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 16,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'آخر حفظ: ${_projectSavedAt(project)} • ${_projectProgress(project)}',
                style: const TextStyle(color: Color(0xFF64748B)),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إلغاء'),
          ),
          OutlinedButton(
            key: const Key('magazine-program-draft-new'),
            onPressed: () => Navigator.pop(
              context,
              const MagazineLaunchChoice.newMagazine(),
            ),
            child: const Text('بدء مجلة جديدة'),
          ),
          FilledButton(
            key: const Key('magazine-program-draft-resume'),
            onPressed: () => Navigator.pop(
              context,
              MagazineLaunchChoice.resume(project.id),
            ),
            child: const Text('استكمال المجلة المحفوظة لهذا البرنامج'),
          ),
        ],
      ),
    );
  }
}

class _RenameMagazineDialog extends StatefulWidget {
  const _RenameMagazineDialog({required this.title});

  final String title;

  @override
  State<_RenameMagazineDialog> createState() => _RenameMagazineDialogState();
}

class _RenameMagazineDialogState extends State<_RenameMagazineDialog> {
  late final _controller = TextEditingController(text: widget.title);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        title: const Text('تعديل اسم المجلة'),
        content: TextField(
          key: const Key('magazine-rename-field'),
          controller: _controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'اسم المجلة',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('magazine-rename-save'),
            onPressed: () => Navigator.pop(context, _controller.text),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
  }
}

/// «مشاريع مجلة العروض»: resume the latest, start new, or manage the rest.
class _MagazineLauncherDialog extends StatefulWidget {
  const _MagazineLauncherDialog({
    required this.repository,
    required this.projects,
    this.actor,
  });

  final MagazineProjectRepository repository;
  final List<MagazineProjectSummary> projects;
  final String? actor;

  @override
  State<_MagazineLauncherDialog> createState() =>
      _MagazineLauncherDialogState();
}

class _MagazineLauncherDialogState extends State<_MagazineLauncherDialog> {
  late List<MagazineProjectSummary> _projects = [...widget.projects];
  String? _busyId;

  void _resume(String id) =>
      Navigator.pop(context, MagazineLaunchChoice.resume(id));

  void _message(String text) {
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(text, textDirection: TextDirection.rtl)));
  }

  Future<void> _run(String id, Future<void> Function() action) async {
    if (_busyId != null) return;
    setState(() => _busyId = id);
    try {
      await action();
    } catch (e) {
      _message('تعذّر تنفيذ العملية: $e');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _rename(MagazineProjectSummary p) async {
    final title = await showDialog<String>(
      context: context,
      builder: (_) => _RenameMagazineDialog(title: p.title),
    );
    final next = title?.trim() ?? '';
    if (next.isEmpty || next == p.title || !mounted) return;
    await _run(p.id, () async {
      await widget.repository.rename(p.id, next, actor: widget.actor);
      if (!mounted) return;
      setState(() {
        _projects = [
          for (final row in _projects)
            row.id == p.id
                ? MagazineProjectSummary(
                    id: row.id,
                    title: next,
                    programIds: row.programIds,
                    programLabels: row.programLabels,
                    totalPages: row.totalPages,
                    savedPagesCount: row.savedPagesCount,
                    lastActivePageIndex: row.lastActivePageIndex,
                    createdBy: row.createdBy,
                    updatedBy: widget.actor ?? row.updatedBy,
                    createdAt: row.createdAt,
                    updatedAt: row.updatedAt,
                  )
                : row,
        ];
      });
    });
  }

  Future<void> _duplicate(MagazineProjectSummary p) => _run(p.id, () async {
        final copy =
            await widget.repository.duplicate(p.id, actor: widget.actor);
        if (!mounted) return;
        // The highlighted «استكمال آخر مجلة» card stays put; the copy is
        // listed first among the others.
        setState(() => _projects = [..._projects.take(1), copy, ..._projects.skip(1)]);
        _message('تم إنشاء «${copy.title}»');
      });

  Future<void> _delete(MagazineProjectSummary p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('حذف المجلة'),
          content: Text('هل تريد حذف «${p.title}» من قائمة المشاريع؟'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('magazine-delete-confirm'),
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFDC2626),
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حذف'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    await _run(p.id, () async {
      await widget.repository.softDelete(p.id, actor: widget.actor);
      if (!mounted) return;
      setState(() => _projects = [
            for (final row in _projects)
              if (row.id != p.id) row,
          ]);
    });
  }

  @override
  Widget build(BuildContext context) {
    final latest = _projects.firstOrNull;
    final others = _projects.skip(1).toList();
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Dialog(
        key: const Key('magazine-launcher'),
        insetPadding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620, maxHeight: 680),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.auto_stories_outlined,
                        color: Color(0xFF0F766E)),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'مشاريع مجلة العروض',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'إغلاق',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (latest != null) _latestCard(latest),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  key: const Key('magazine-new-project'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    textStyle: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                    ),
                  ),
                  onPressed: () => Navigator.pop(
                    context,
                    const MagazineLaunchChoice.newMagazine(),
                  ),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('إنشاء مجلة جديدة'),
                ),
                if (others.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  const Text(
                    'مشاريع أخرى',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF475569),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: others.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, i) => _projectRow(others[i]),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _programsLine(MagazineProjectSummary p) {
    final labels = p.programLabels.isNotEmpty ? p.programLabels : p.programIds;
    return Text(
      labels.isEmpty ? 'بدون برامج عروض' : labels.join(' • '),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 12.5, color: Color(0xFF475569)),
    );
  }

  Widget _latestCard(MagazineProjectSummary p) {
    const accent = Color(0xFF0F766E);
    return Container(
      key: const Key('magazine-latest-card'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFF0FDFA),
        border: Border.all(color: accent, width: 1.6),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.history_rounded, size: 18, color: accent),
              const SizedBox(width: 6),
              const Text(
                'استكمال آخر مجلة',
                style: TextStyle(
                  color: accent,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const Spacer(),
              _rowMenu(p),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            p.title,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 4),
          Text(
            'آخر حفظ: ${_projectSavedAt(p)}',
            style: const TextStyle(fontSize: 12.5),
          ),
          Text(
            _projectProgress(p),
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          _programsLine(p),
          const SizedBox(height: 10),
          FilledButton.icon(
            key: const Key('magazine-resume-latest'),
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              padding: const EdgeInsets.symmetric(vertical: 14),
              textStyle: const TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 14.5,
              ),
            ),
            onPressed: _busyId == null ? () => _resume(p.id) : null,
            icon: const Icon(Icons.play_arrow_rounded),
            label: const Text('إكمال وتعديل هذه المجلة'),
          ),
        ],
      ),
    );
  }

  Widget _rowMenu(MagazineProjectSummary p) {
    if (_busyId == p.id) {
      return const SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    return PopupMenuButton<String>(
      key: Key('magazine-menu-${p.id}'),
      tooltip: 'خيارات',
      enabled: _busyId == null,
      onSelected: (v) => switch (v) {
        'rename' => _rename(p),
        'duplicate' => _duplicate(p),
        _ => _delete(p),
      },
      itemBuilder: (_) => const [
        PopupMenuItem(value: 'rename', child: Text('تعديل الاسم')),
        PopupMenuItem(value: 'duplicate', child: Text('نسخ كمشروع جديد')),
        PopupMenuItem(value: 'delete', child: Text('حذف')),
      ],
    );
  }

  Widget _projectRow(MagazineProjectSummary p) {
    final busy = _busyId == p.id;
    final enabled = _busyId == null;
    ButtonStyle compact([Color? color]) => TextButton.styleFrom(
          foregroundColor: color,
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
        );
    return Padding(
      key: Key('magazine-project-${p.id}'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  p.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              if (busy)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
          Text(
            '${_projectSavedAt(p)} • ${_projectProgress(p)}',
            style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
          ),
          _programsLine(p),
          Wrap(
            spacing: 2,
            children: [
              TextButton(
                key: Key('magazine-open-${p.id}'),
                style: compact(),
                onPressed: enabled ? () => _resume(p.id) : null,
                child: const Text('فتح واستكمال'),
              ),
              TextButton(
                key: Key('magazine-rename-${p.id}'),
                style: compact(),
                onPressed: enabled ? () => _rename(p) : null,
                child: const Text('تعديل الاسم'),
              ),
              TextButton(
                key: Key('magazine-duplicate-${p.id}'),
                style: compact(),
                onPressed: enabled ? () => _duplicate(p) : null,
                child: const Text('نسخ كمشروع جديد'),
              ),
              TextButton(
                key: Key('magazine-delete-${p.id}'),
                style: compact(const Color(0xFFDC2626)),
                onPressed: enabled ? () => _delete(p) : null,
                child: const Text('حذف'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
