import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/app_currency.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../profile/presentation/providers/profile_providers.dart';
import '../../data/system_admin_service.dart';
import '../../domain/admin_permissions.dart';
import '../../domain/phone_order.dart';
import '../providers/phone_order_providers.dart';
import '../providers/staff_session_providers.dart';
import '../providers/system_admin_providers.dart';
import '../widgets/admin_section_widgets.dart';
import '../widgets/new_customer_dialogs.dart';

/// «العملاء»: search the customer list (phone, name or address), open a
/// customer to view / edit it, add one and — with permission — soft delete
/// (and restore) one. Deleted customers keep their orders and invoices.
class AdminCustomersSection extends ConsumerStatefulWidget {
  const AdminCustomersSection({super.key});

  @override
  ConsumerState<AdminCustomersSection> createState() =>
      _AdminCustomersSectionState();
}

class _AdminCustomersSectionState extends ConsumerState<AdminCustomersSection> {
  static const searchDebounce = Duration(milliseconds: 350);
  static const undoDeleteWindow = Duration(seconds: 10);

  final _search = TextEditingController();
  Timer? _debounce;
  String _query = '';
  bool _showDeleted = false;

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  SystemAdminService get _service => ref.read(systemAdminServiceProvider);

  String get _actorName {
    final staff = ref.read(staffSessionProvider)?.name.trim();
    if (staff != null && staff.isNotEmpty) return staff;
    final profile = ref.read(userProfileProvider).valueOrNull?.fullName?.trim();
    if (profile != null && profile.isNotEmpty) return profile;
    return 'غير معروف';
  }

  void _onChanged(String text) {
    _debounce?.cancel();
    _debounce = Timer(searchDebounce, () {
      if (mounted) setState(() => _query = text.trim());
    });
  }

  /// Customer lists here and the Reception caller search.
  void _refreshLists() {
    ref.invalidate(adminCustomersProvider);
    ref.invalidate(adminDeletedCustomersProvider);
    ref.invalidate(phoneOrderCustomersProvider);
  }

  Future<void> _add() async {
    final customer = await showDialog<PhoneOrderCustomer>(
      context: context,
      builder: (_) => NewCustomerDialog(
        initialName: '',
        initialPhone: '',
        restoreDeletedPhone: _offerRestoreDeleted,
      ),
    );
    if (customer == null || !mounted) return;
    showAdminSnack(context, 'تمت إضافة العميل');
    _search.text = customer.phone ?? customer.fullName ?? '';
    setState(() {
      _query = _search.text.trim();
      _showDeleted = false;
    });
    _refreshLists();
  }

  /// «إضافة عميل» with a number that belongs to a soft-deleted customer:
  /// offer to restore that customer (with the typed name / phones) instead
  /// of creating a duplicate.
  Future<PhoneOrderCustomer?> _offerRestoreDeleted(
    String name,
    List<String?> phones,
  ) async {
    final phone = phones.first?.trim() ?? '';
    if (phone.isEmpty) return null;
    final List<CustomerPhoneMatch> matches;
    try {
      matches = await _service.customersByPhone(phone);
    } catch (_) {
      return null;
    }
    if (matches.any((m) => !m.isDeleted)) return null;
    final deleted = matches.where((m) => m.isDeleted).firstOrNull;
    if (deleted == null || !mounted) return null;
    final restore = await confirmAdminAction(
      context,
      title: 'رقم محذوف سابقاً',
      message: 'هذا الرقم كان محذوفاً باسم "${deleted.name}" — '
          'هل تريد استرجاعه وتحديث بياناته؟',
      confirmLabel: 'استرجاع وتحديث',
    );
    if (!restore || !mounted) return null;
    try {
      await _service.restoreCustomer(deleted.id);
      final profile = await _service.customerProfile(deleted.id);
      final typed = [
        for (final p in phones)
          if ((p ?? '').trim().isNotEmpty) normalizeCustomerPhoneInput(p!),
      ];
      final merged = <String>[
        ...typed,
        for (final p in profile.phones)
          if (!typed.contains(normalizeCustomerPhoneInput(p))) p,
      ].take(5).toList();
      await _service.updateCustomer(
        deleted.id,
        _editFromProfile(
          profile,
          name: name.isEmpty ? profile.name : name,
          phones: merged,
        ),
      );
      _refreshLists();
      if (mounted) showAdminSnack(context, 'تم استرجاع العميل وتحديث بياناته');
      return PhoneOrderCustomer(
        source: profile.isAppAccount
            ? PhoneOrderCustomerSource.app
            : PhoneOrderCustomerSource.pos,
        posCustomerId: deleted.id,
        fullName: name.isEmpty ? profile.name : name,
        phone: merged.first,
      );
    } catch (error) {
      if (mounted) {
        showAdminSnack(context, describeAdminError(error), error: true);
      }
      return null;
    }
  }

  Future<void> _openDetails(AdminCustomer customer) async {
    final result = await showDialog<_DetailsResult>(
      context: context,
      builder: (_) => _CustomerEditDialog(
        customerId: customer.id,
        canEdit: ref.read(adminCanProvider(AdminPermission.manageCustomers)),
        canDelete: ref.read(adminCanProvider(AdminPermission.deleteCustomers)),
      ),
    );
    if (!mounted || result == null) return;
    switch (result) {
      case _DetailsResult.saved:
        _refreshLists();
        showAdminSnack(context, 'تم تحديث بيانات العميل بنجاح');
      case _DetailsResult.deleteRequested:
        await _delete(customer);
    }
  }

  Future<void> _delete(AdminCustomer customer) async {
    var orders = customer.ordersCount;
    try {
      orders = (await _service.customerProfile(customer.id)).ordersCount;
    } catch (_) {
      // Keep the count from the list.
    }
    if (!mounted) return;
    final confirmed = await confirmAdminAction(
      context,
      title: 'حذف العميل',
      message: [
        'هل أنت متأكد من حذف العميل "${customer.name}"؟',
        if (orders > 0)
          'هذا العميل لديه ($orders) طلب سابق — سيتم حذفه من قائمة العملاء '
              'والبحث نهائياً مع الاحتفاظ بفواتيره وطلباته القديمة سليمة '
              'في التقارير.',
      ].join('\n\n'),
      confirmLabel: 'حذف العميل',
    );
    if (!confirmed || !mounted) return;
    try {
      await _service.softDeleteCustomer(customer.id, actorName: _actorName);
      if (!mounted) return;
      _refreshLists();
      final messenger = ScaffoldMessenger.of(context);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          key: const Key('customer-deleted-snack'),
          duration: undoDeleteWindow,
          content: Text('تم حذف العميل "${customer.name}"'),
          action: SnackBarAction(
            label: 'تراجع عن الحذف',
            onPressed: () => unawaited(_restore(customer.id, customer.name)),
          ),
        ));
    } catch (error) {
      if (mounted) {
        showAdminSnack(context, describeAdminError(error), error: true);
      }
    }
  }

  Future<void> _restore(int id, String name) async {
    try {
      await _service.restoreCustomer(id);
      _refreshLists();
      if (mounted) showAdminSnack(context, 'تم استرجاع العميل "$name"');
    } catch (error) {
      if (mounted) {
        showAdminSnack(context, describeAdminError(error), error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final canAdd = ref.watch(adminCanProvider(AdminPermission.manageCustomers));
    final canEdit = canAdd;
    final canDelete =
        ref.watch(adminCanProvider(AdminPermission.deleteCustomers));

    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AdminSectionHeader(
            title: _showDeleted ? 'العملاء المحذوفون' : 'العملاء',
            actions: [
              FilterChip(
                key: const Key('customers-show-deleted'),
                selected: _showDeleted,
                avatar: const Icon(Icons.restore_from_trash_rounded, size: 18),
                label: const Text('عرض العملاء المحذوفين'),
                onSelected: (value) => setState(() => _showDeleted = value),
              ),
              if (canAdd && !_showDeleted)
                FilledButton.icon(
                  key: const Key('customers-add'),
                  onPressed: _add,
                  icon: const Icon(Icons.person_add_alt_1_rounded),
                  label: const Text('إضافة عميل'),
                ),
            ],
          ),
          TextField(
            key: const Key('customers-search'),
            controller: _search,
            onChanged: _onChanged,
            onSubmitted: (text) => setState(() => _query = text.trim()),
            decoration: const InputDecoration(
              hintText: 'ابحث برقم الهاتف أو الاسم أو العنوان',
              prefixIcon: Icon(Icons.search_rounded),
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: _showDeleted
                ? ref.watch(adminDeletedCustomersProvider(_query)).when(
                      loading: () =>
                          const Center(child: CircularProgressIndicator()),
                      error: (error, _) => AdminMessage(
                          describeAdminError(error),
                          icon: Icons.error_outline),
                      data: (list) => _DeletedList(
                        customers: list,
                        canRestore: canDelete || canEdit,
                        onRestore: (c) => _restore(c.id, c.name),
                      ),
                    )
                : ref.watch(adminCustomersProvider(_query)).when(
                      loading: () =>
                          const Center(child: CircularProgressIndicator()),
                      error: (error, _) => AdminMessage(
                          describeAdminError(error),
                          icon: Icons.error_outline),
                      data: (list) => list.isEmpty
                          ? const AdminMessage('لا يوجد عملاء مطابقون',
                              icon: Icons.person_search_rounded)
                          : _CustomerList(
                              customers: list,
                              canEdit: canEdit,
                              canDelete: canDelete,
                              onOpen: _openDetails,
                              onDelete: _delete,
                            ),
                    ),
          ),
        ],
      ),
    );
  }
}

AdminCustomerEdit _editFromProfile(
  AdminCustomerProfile p, {
  required String name,
  required List<String> phones,
}) =>
    AdminCustomerEdit(
      name: name,
      phone: phones.isEmpty ? '' : phones.first,
      extraPhones: phones.skip(1).toList(),
      area: p.area ?? '',
      street: p.street ?? '',
      address: p.address ?? '',
      building: p.building ?? '',
      floor: p.floor ?? '',
      apartment: p.apartment ?? '',
      landmark: p.landmark ?? '',
      notes: p.notes ?? '',
    );

String _date(DateTime? d) => d == null
    ? '—'
    : '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';

// ---------------------------------------------------------------- lists

class _CustomerList extends StatelessWidget {
  const _CustomerList({
    required this.customers,
    required this.canEdit,
    required this.canDelete,
    required this.onOpen,
    required this.onDelete,
  });

  final List<AdminCustomer> customers;
  final bool canEdit;
  final bool canDelete;
  final ValueChanged<AdminCustomer> onOpen;
  final ValueChanged<AdminCustomer> onDelete;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 4, bottom: 6),
          child: Text(
            'عدد العملاء: ${customers.length}',
            key: const Key('customers-count'),
            style: TextStyle(fontWeight: FontWeight.w700, color: palette.muted),
          ),
        ),
        Expanded(
          child: Container(
            key: const Key('customers-list'),
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: palette.surface,
              border: Border.all(color: palette.border),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Material(
              type: MaterialType.transparency,
              child: ListView.separated(
                itemCount: customers.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final customer = customers[index];
                  return ListTile(
                    key: Key('customer-${customer.id}'),
                    mouseCursor: SystemMouseCursors.click,
                    hoverColor: palette.accent.withValues(alpha: 0.06),
                    onTap: () => onOpen(customer),
                    leading: CircleAvatar(
                      backgroundColor: palette.accent.withValues(alpha: 0.12),
                      child: Icon(
                        customer.isVip ? Icons.workspace_premium : Icons.person,
                        color: customer.isVip
                            ? Colors.amber.shade800
                            : palette.accent,
                      ),
                    ),
                    title: Text(customer.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w800)),
                    subtitle: Text(
                      [
                        for (final p in customer.phoneSlots)
                          if ((p ?? '').trim().isNotEmpty) p!,
                        if (customer.address != null) customer.address!,
                      ].join(' • '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (customer.ordersCount > 0)
                          Padding(
                            padding: const EdgeInsetsDirectional.only(end: 4),
                            child: Text('${customer.ordersCount} طلب',
                                style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                    color: palette.muted)),
                          ),
                        if (canEdit)
                          IconButton(
                            key: Key('customer-edit-${customer.id}'),
                            tooltip: 'تعديل',
                            icon: Icon(Icons.edit_outlined,
                                color: palette.accent),
                            onPressed: () => onOpen(customer),
                          ),
                        if (canDelete)
                          IconButton(
                            key: Key('customer-trash-${customer.id}'),
                            tooltip: 'حذف',
                            icon: const Icon(Icons.delete_outline_rounded,
                                color: Colors.red),
                            onPressed: () => onDelete(customer),
                          ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _DeletedList extends StatelessWidget {
  const _DeletedList({
    required this.customers,
    required this.canRestore,
    required this.onRestore,
  });

  final List<AdminDeletedCustomer> customers;
  final bool canRestore;
  final ValueChanged<AdminDeletedCustomer> onRestore;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    if (customers.isEmpty) {
      return const AdminMessage('لا يوجد عملاء محذوفون',
          icon: Icons.delete_sweep_outlined);
    }
    return Container(
      key: const Key('customers-deleted-list'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: ListView.separated(
          itemCount: customers.length,
          separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (context, index) {
            final c = customers[index];
            return ListTile(
              key: Key('deleted-customer-${c.id}'),
              leading: CircleAvatar(
                backgroundColor: Colors.red.withValues(alpha: 0.1),
                child: const Icon(Icons.person_off_outlined, color: Colors.red),
              ),
              title: Text(c.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w800)),
              subtitle: Text(
                [
                  if (c.phone != null) c.phone!,
                  'حُذف ${_date(c.deletedAt)}'
                      '${c.deletedBy == null ? '' : ' بواسطة ${c.deletedBy}'}',
                  if (c.ordersCount > 0) '${c.ordersCount} طلب',
                ].join(' • '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: canRestore
                  ? OutlinedButton.icon(
                      key: Key('customer-restore-${c.id}'),
                      onPressed: () => onRestore(c),
                      icon: const Icon(Icons.restore_rounded, size: 18),
                      label: const Text('استرجاع العميل'),
                    )
                  : null,
            );
          },
        ),
      ),
    );
  }
}

// ------------------------------------------------- «بيانات وتعديل العميل»

enum _DetailsResult { saved, deleteRequested }

class _CustomerEditDialog extends ConsumerStatefulWidget {
  const _CustomerEditDialog({
    required this.customerId,
    required this.canEdit,
    required this.canDelete,
  });

  final int customerId;
  final bool canEdit;
  final bool canDelete;

  @override
  ConsumerState<_CustomerEditDialog> createState() =>
      _CustomerEditDialogState();
}

class _CustomerEditDialogState extends ConsumerState<_CustomerEditDialog> {
  static const maxExtraPhones = 4;

  AdminCustomerProfile? _profile;
  Object? _loadError;
  bool _saving = false;
  String? _error;

  final _name = TextEditingController();
  final _phone = TextEditingController();
  final List<TextEditingController> _extraPhones = [];
  final _area = TextEditingController();
  final _street = TextEditingController();
  final _address = TextEditingController();
  final _building = TextEditingController();
  final _floor = TextEditingController();
  final _apartment = TextEditingController();
  final _landmark = TextEditingController();
  final _notes = TextEditingController();

  List<TextEditingController> get _all => [
        _name,
        _phone,
        ..._extraPhones,
        _area,
        _street,
        _address,
        _building,
        _floor,
        _apartment,
        _landmark,
        _notes,
      ];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    for (final c in _all) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final p = await ref
          .read(systemAdminServiceProvider)
          .customerProfile(widget.customerId);
      if (!mounted) return;
      setState(() {
        _profile = p;
        _name.text = p.name;
        _phone.text = p.phones.isEmpty ? '' : p.phones.first;
        for (final extra in p.phones.skip(1)) {
          _extraPhones.add(TextEditingController(text: extra));
        }
        _area.text = p.area ?? '';
        _street.text = p.street ?? '';
        _address.text = p.address ?? '';
        _building.text = p.building ?? '';
        _floor.text = p.floor ?? '';
        _apartment.text = p.apartment ?? '';
        _landmark.text = p.landmark ?? '';
        _notes.text = p.notes ?? '';
      });
    } catch (error) {
      if (mounted) setState(() => _loadError = error);
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    final name = _name.text.trim();
    final phone = normalizeCustomerPhoneInput(_phone.text);
    if (name.isEmpty) {
      setState(() => _error = 'اسم العميل مطلوب');
      return;
    }
    if (phone.length < 8) {
      setState(() => _error = 'اكتب رقم هاتف صحيح');
      return;
    }
    final extras = <String>[
      for (final c in _extraPhones)
        if (normalizeCustomerPhoneInput(c.text).isNotEmpty)
          normalizeCustomerPhoneInput(c.text),
    ];
    setState(() {
      _saving = true;
      _error = null;
    });
    final service = ref.read(systemAdminServiceProvider);
    try {
      final duplicates = (await service.customersByPhone(
        phone,
        excludeId: widget.customerId,
      ))
          .where((m) => !m.isDeleted)
          .toList();
      if (duplicates.isNotEmpty && mounted) {
        final proceed = await confirmAdminAction(
          context,
          title: 'رقم مكرر',
          message: 'الرقم $phone مسجّل أيضاً للعميل '
              '"${duplicates.first.name}". هل تريد الحفظ على أي حال؟',
          confirmLabel: 'حفظ على أي حال',
        );
        if (!proceed) {
          if (mounted) setState(() => _saving = false);
          return;
        }
      }
      await service.updateCustomer(
        widget.customerId,
        AdminCustomerEdit(
          name: name,
          phone: phone,
          extraPhones: extras,
          area: _area.text.trim(),
          street: _street.text.trim(),
          address: _address.text.trim(),
          building: _building.text.trim(),
          floor: _floor.text.trim(),
          apartment: _apartment.text.trim(),
          landmark: _landmark.text.trim(),
          notes: _notes.text.trim(),
        ),
      );
      if (mounted) Navigator.of(context).pop(_DetailsResult.saved);
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = describeAdminError(error);
        });
      }
    }
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    Key? key,
    bool ltr = false,
    int maxLines = 1,
    Widget? suffix,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: TextField(
          key: key,
          controller: controller,
          enabled: widget.canEdit && !_saving,
          maxLines: maxLines,
          textDirection: ltr ? TextDirection.ltr : null,
          keyboardType: ltr ? TextInputType.phone : null,
          decoration: InputDecoration(
            labelText: label,
            isDense: true,
            border: const OutlineInputBorder(),
            suffixIcon: suffix,
          ),
        ),
      );

  Widget _stat(String label, String value, IconData icon) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: palette.accent.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18, color: palette.accent),
          const SizedBox(width: 6),
          Text('$label: ',
              style:
                  TextStyle(fontWeight: FontWeight.w700, color: palette.muted)),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w900)),
        ],
      ),
    );
  }

  Widget _header(AdminCustomerProfile p) {
    final app = p.isAppAccount;
    final pillColor = app ? Colors.teal : Colors.indigo;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Container(
              key: const Key('customer-account-type'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: pillColor.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(99),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                      app
                          ? Icons.phone_iphone_rounded
                          : Icons.support_agent_rounded,
                      size: 16,
                      color: pillColor),
                  const SizedBox(width: 4),
                  Text(
                    app ? 'عميل مسجّل بالتطبيق' : 'عميل تليفون/يدوي',
                    style: TextStyle(
                        fontWeight: FontWeight.w900, color: pillColor),
                  ),
                ],
              ),
            ),
            _stat(
                'عدد الطلبات', '${p.ordersCount}', Icons.receipt_long_rounded),
            _stat('إجمالي المشتريات', AppCurrency.of(p.totalSpent),
                Icons.payments_outlined),
            _stat('آخر طلب', _date(p.lastOrderAt), Icons.event_rounded),
          ],
        ),
        const Divider(height: 24),
      ],
    );
  }

  Widget _form(AdminCustomerProfile p) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(p),
        _field(_name, 'الاسم', key: const Key('customer-edit-name')),
        _field(_phone, 'رقم الهاتف الأساسي',
            key: const Key('customer-edit-phone'), ltr: true),
        for (var i = 0; i < _extraPhones.length; i++)
          _field(
            _extraPhones[i],
            'رقم بديل ${i + 1}',
            ltr: true,
            suffix: widget.canEdit
                ? IconButton(
                    tooltip: 'إزالة الرقم',
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: _saving
                        ? null
                        : () => setState(() {
                              _extraPhones.removeAt(i).dispose();
                            }),
                  )
                : null,
          ),
        if (widget.canEdit && _extraPhones.length < maxExtraPhones)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: _saving
                  ? null
                  : () =>
                      setState(() => _extraPhones.add(TextEditingController())),
              icon: const Icon(Icons.add_call, size: 18),
              label: const Text('إضافة رقم بديل'),
            ),
          ),
        const SizedBox(height: 6),
        Row(children: [
          Expanded(child: _field(_area, 'المنطقة')),
          const SizedBox(width: 8),
          Expanded(child: _field(_street, 'الشارع')),
        ]),
        _field(_address, 'العنوان', maxLines: 2),
        Row(children: [
          Expanded(child: _field(_building, 'العمارة')),
          const SizedBox(width: 8),
          Expanded(child: _field(_floor, 'الدور')),
          const SizedBox(width: 8),
          Expanded(child: _field(_apartment, 'الشقة')),
        ]),
        _field(_landmark, 'علامة مميزة'),
        _field(_notes, 'ملاحظات', maxLines: 2),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(_error!,
                style: const TextStyle(
                    color: Colors.red, fontWeight: FontWeight.w700)),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = _profile;
    final Widget body;
    if (p != null) {
      body = _form(p);
    } else if (_loadError != null) {
      body = AdminMessage(describeAdminError(_loadError!),
          icon: Icons.error_outline);
    } else {
      body = const Padding(
        padding: EdgeInsets.all(32),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return AlertDialog(
      key: const Key('customer-details'),
      title: Text(
        p == null ? 'بيانات وتعديل العميل' : 'بيانات وتعديل العميل — ${p.name}',
        style: const TextStyle(fontWeight: FontWeight.w900),
      ),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(child: body),
      ),
      actionsAlignment: MainAxisAlignment.spaceBetween,
      actions: [
        if (widget.canDelete && p != null)
          OutlinedButton.icon(
            key: const Key('customer-delete'),
            onPressed: _saving
                ? null
                : () =>
                    Navigator.of(context).pop(_DetailsResult.deleteRequested),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.red,
              side: const BorderSide(color: Colors.red),
            ),
            icon: const Icon(Icons.delete_outline_rounded),
            label: const Text('حذف العميل'),
          )
        else
          const SizedBox.shrink(),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextButton(
              key: const Key('customer-edit-cancel'),
              onPressed: _saving ? null : () => Navigator.of(context).pop(),
              child: const Text('إلغاء'),
            ),
            if (widget.canEdit && p != null) ...[
              const SizedBox(width: 8),
              FilledButton.icon(
                key: const Key('customer-save'),
                onPressed: _saving ? null : _save,
                icon: _saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_rounded),
                label: const Text('حفظ التعديلات'),
              ),
            ],
          ],
        ),
      ],
    );
  }
}
