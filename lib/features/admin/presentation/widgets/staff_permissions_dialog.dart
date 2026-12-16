import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_palette.dart';
import '../../data/system_admin_service.dart';
import '../../domain/admin_permissions.dart';
import '../providers/staff_session_providers.dart';
import '../providers/system_admin_providers.dart';
import 'admin_section_widgets.dart';

/// Parallel three-column permissions table for one staff record.
Future<void> showStaffPermissionsDialog(
  BuildContext context,
  WidgetRef ref, {
  required StaffMember member,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => StaffPermissionsDialog(member: member),
  );
}

class StaffPermissionsDialog extends ConsumerStatefulWidget {
  const StaffPermissionsDialog({super.key, required this.member});

  final StaffMember member;

  @override
  ConsumerState<StaffPermissionsDialog> createState() =>
      _StaffPermissionsDialogState();
}

class _StaffPermissionsDialogState
    extends ConsumerState<StaffPermissionsDialog> {
  Set<String> _granted = {};
  bool _loading = true;
  bool _saving = false;
  String? _error;

  bool get _isAdmin => widget.member.role == 'admin';

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(_load);
  }

  Future<void> _load() async {
    if (_isAdmin) {
      setState(() {
        _granted = StaffPermissionCatalog.defaultsForRole('admin');
        _loading = false;
      });
      return;
    }
    try {
      final keys = await ref
          .read(systemAdminServiceProvider)
          .staffMemberPermissions(widget.member.id);
      if (!mounted) return;
      setState(() {
        _granted = {
          for (final item in StaffPermissionCatalog.items)
            if (keys.contains(item.key) ||
                (item.legacy != null && keys.contains(item.legacy!.key)))
              item.key,
        };
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = describeAdminError(error);
        _loading = false;
      });
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await ref.read(systemAdminServiceProvider).setStaffPermissions(
            widget.member.id,
            _granted,
          );
      final active = ref.read(staffSessionProvider);
      if (active?.id == widget.member.id) {
        await ref.read(staffSessionProvider.notifier).refreshPermissions();
      }
      ref.invalidate(staffPermissionsProvider);
      if (!mounted) return;
      Navigator.pop(context);
      showAdminSnack(context, 'تم حفظ الصلاحيات');
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      showAdminSnack(context, describeAdminError(error), error: true);
    }
  }

  void _toggle(StaffPermissionItem item, bool on) {
    setState(() {
      if (on) {
        _granted.add(item.key);
      } else {
        _granted.remove(item.key);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final size = MediaQuery.sizeOf(context);
    final member = widget.member;
    final roleLabel = switch (member.role) {
      'admin' => 'مدير',
      'taker' => 'متلقي طلبات',
      'driver' => 'طيار',
      _ => 'محضر',
    };

    return Dialog(
      insetPadding: const EdgeInsets.all(16),
      child: SizedBox(
        key: const Key('staff-permissions-dialog'),
        width: size.width.clamp(0, 1100).toDouble(),
        height: size.height.clamp(0, 760).toDouble(),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.admin_panel_settings_outlined),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          member.name,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Container(
                              key: const Key('staff-permissions-role'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: palette.accent.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(99),
                              ),
                              child: Text(
                                roleLabel,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: palette.accent,
                                ),
                              ),
                            ),
                            if ((member.username ?? '').isNotEmpty)
                              Text(
                                '@${member.username}',
                                style: TextStyle(color: palette.muted),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_isAdmin)
                Text(
                  'المدير يملك كل الصلاحيات دائماً',
                  key: const Key('permissions-admin-note'),
                  style: TextStyle(color: palette.muted),
                )
              else
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton(
                      key: const Key('permissions-role-defaults'),
                      onPressed: _loading || _saving
                          ? null
                          : () => setState(() {
                                _granted = StaffPermissionCatalog.defaultsForRole(
                                  member.role,
                                );
                              }),
                      child: const Text('تحديد صلاحيات الدور الافتراضية'),
                    ),
                    OutlinedButton(
                      key: const Key('permissions-clear'),
                      onPressed: _loading || _saving
                          ? null
                          : () => setState(() => _granted = {}),
                      child: const Text('إلغاء الكل'),
                    ),
                  ],
                ),
              const SizedBox(height: 10),
              Expanded(child: _body()),
              const SizedBox(height: 8),
              if (!_isAdmin)
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: FilledButton.icon(
                    key: const Key('permissions-save'),
                    onPressed: _loading || _saving || _error != null
                        ? null
                        : _save,
                    icon: _saving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_rounded),
                    label: const Text('حفظ الصلاحيات'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return AdminMessage(_error!, icon: Icons.error_outline);
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = [
          _column(
            'الطلبات والتجهيز والتوصيل',
            StaffPermissionCatalog.ofColumn(StaffPermissionCatalog.orders),
          ),
          _column(
            'المنتجات والمجلات والعملاء',
            StaffPermissionCatalog.ofColumn(StaffPermissionCatalog.catalog),
          ),
          _column(
            'التقارير وإدارة النظام',
            StaffPermissionCatalog.ofColumn(StaffPermissionCatalog.system),
          ),
        ];
        if (constraints.maxWidth < 860) {
          return ListView(
            children: [
              for (final column in columns) ...[
                column,
                const SizedBox(height: 12),
              ],
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < columns.length; i++) ...[
              if (i > 0) const SizedBox(width: 12),
              Expanded(child: columns[i]),
            ],
          ],
        );
      },
    );
  }

  Widget _column(String title, List<StaffPermissionItem> items) {
    final palette = context.palette;
    return Material(
      color: palette.card,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: palette.border),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            child: Text(
              title,
              style: TextStyle(
                fontWeight: FontWeight.w900,
                color: palette.accent,
              ),
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(bottom: 8),
              children: [
                for (final item in items)
                  SwitchListTile(
                    key: Key('permission-${item.key}'),
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    title: Text(
                      item.label,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                    value: _granted.contains(item.key),
                    onChanged: _isAdmin || _saving
                        ? null
                        : (on) => _toggle(item, on),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
