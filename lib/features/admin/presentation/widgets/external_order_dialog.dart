import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/app_currency.dart';
import '../../../../core/network/supabase_providers.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../checkout/domain/delivery_pricing.dart';
import '../../domain/phone_order.dart';
import '../../domain/repositories/phone_orders_repository.dart';
import '../providers/phone_order_providers.dart';

/// Payment choices for an external (cashier → delivery) order.
enum ExternalOrderPayment {
  cash('cash', 'نقدي عند الاستلام'),
  paidInStore('paid_in_store', 'مدفوع في المحل'),
  visa('visa_on_delivery', 'فيزا');

  const ExternalOrderPayment(this.value, this.label);
  final String value;
  final String label;
}

/// Quick dialog to register a cashier walk-in order for delivery.
Future<String?> showExternalOrderDialog(BuildContext context) {
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => const _ExternalOrderDialog(),
  );
}

class _ExternalOrderDialog extends ConsumerStatefulWidget {
  const _ExternalOrderDialog();

  @override
  ConsumerState<_ExternalOrderDialog> createState() =>
      _ExternalOrderDialogState();
}

class _ExternalOrderDialogState extends ConsumerState<_ExternalOrderDialog> {
  static final _fees = [
    0.0,
    for (final bracket in DeliveryPricing.brackets) bracket.fee,
  ];

  final _searchCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _invoiceNoCtrl = TextEditingController();
  final _invoiceTotalCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();

  Timer? _searchDebounce;
  List<PhoneOrderCustomer> _matches = const [];
  var _searching = false;
  PhoneOrderCustomer? _selectedCustomer;

  double _deliveryFee = 30;
  var _paidInStore = false;
  ExternalOrderPayment _payment = ExternalOrderPayment.cash;
  String? _driverName;
  List<String> _drivers = const [];
  var _loadingDrivers = true;
  var _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadDrivers();
    _searchCtrl.addListener(_onSearchChanged);
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _addressCtrl.dispose();
    _invoiceNoCtrl.dispose();
    _invoiceTotalCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadDrivers() async {
    try {
      final client = ref.read(supabaseClientProvider);
      final rows = await client
          .from('staff')
          .select('name, is_active, role')
          .eq('role', 'driver')
          .order('name');
      final names = <String>[
        for (final row in List<Map<String, dynamic>>.from(rows as List))
          if (row['is_active'] != false)
            '${row['name'] ?? ''}'.trim(),
      ]..removeWhere((n) => n.isEmpty);
      if (!mounted) return;
      setState(() {
        _drivers = names;
        _loadingDrivers = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingDrivers = false;
        _error = 'تعذر تحميل الطيارين: $e';
      });
    }
  }

  /// Bumped per keystroke; only the latest in-flight lookup may set results.
  int _searchRequestId = 0;

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    final requestId = ++_searchRequestId;
    final q = _searchCtrl.text.trim();
    if (q.length < 2) {
      setState(() {
        _matches = const [];
        _searching = false;
      });
      return;
    }
    setState(() => _searching = true);
    _searchDebounce = Timer(const Duration(milliseconds: 200), () async {
      try {
        final list =
            await ref.read(phoneOrdersRepositoryProvider).searchCustomers(q);
        if (!mounted || requestId != _searchRequestId) return;
        setState(() {
          _matches = list;
          _searching = false;
        });
      } catch (_) {
        if (!mounted || requestId != _searchRequestId) return;
        setState(() {
          _matches = const [];
          _searching = false;
        });
      }
    });
  }

  void _applyCustomer(PhoneOrderCustomer c) {
    setState(() {
      _selectedCustomer = c;
      _nameCtrl.text = c.fullName?.trim() ?? '';
      _phoneCtrl.text = c.phone?.trim() ?? '';
      _addressCtrl.text = c.address?.trim() ?? '';
      _matches = const [];
      _searchCtrl.clear();
    });
  }

  void _clearCustomerLink() {
    setState(() => _selectedCustomer = null);
  }

  double get _invoiceTotal =>
      double.tryParse(_invoiceTotalCtrl.text.trim().replaceAll(',', '')) ?? 0;

  double get _collectable =>
      _paidInStore ? 0 : (_invoiceTotal + _deliveryFee);

  Future<void> _submit() async {
    final name = _nameCtrl.text.trim();
    final phone = _phoneCtrl.text.trim();
    final address = _addressCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'أدخل اسم العميل');
      return;
    }
    if (phone.isEmpty) {
      setState(() => _error = 'أدخل رقم التليفون');
      return;
    }
    if (!_paidInStore && _invoiceTotal <= 0) {
      setState(() => _error = 'أدخل إجمالي الفاتورة أو فعّل «مدفوع بالكامل»');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final payment = _paidInStore
          ? ExternalOrderPayment.paidInStore
          : _payment;
      final orderId =
          await ref.read(phoneOrdersRepositoryProvider).placeExternalOrder(
                customerName: name,
                customerPhone: phone,
                address: address.isEmpty ? null : address,
                invoiceTotal: _invoiceTotal,
                deliveryFee: _deliveryFee,
                paidInStore: _paidInStore,
                paymentMethod: payment.value,
                driverName: _driverName,
                adminNote: _notesCtrl.text.trim().isEmpty
                    ? null
                    : _notesCtrl.text.trim(),
                posReceiptNumber: _invoiceNoCtrl.text.trim().isEmpty
                    ? null
                    : _invoiceNoCtrl.text.trim(),
                posCustomerId: _selectedCustomer?.posCustomerId,
                userId: _selectedCustomer?.userId,
              );
      if (!mounted) return;
      Navigator.of(context).pop(orderId);
    } on PhoneOrderFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'تعذر حفظ الأوردر: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final media = MediaQuery.sizeOf(context);

    return AlertDialog(
      key: const Key('external-order-dialog'),
      backgroundColor: palette.card,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      title: Row(
        children: [
          Icon(Icons.delivery_dining_rounded,
              color: const Color(0xFFE65100), size: 26),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              'أوردر خارجي',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: media.width < 720 ? media.width : 560,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'طلب كاشير للتوصيل — بدون أصناف وبدون فوجيتسو',
                style: TextStyle(color: palette.muted, fontSize: 13),
              ),
              const SizedBox(height: 14),
              TextField(
                key: const Key('external-order-customer-search'),
                controller: _searchCtrl,
                decoration: InputDecoration(
                  labelText: 'بحث سريع (اسم / تليفون)',
                  hintText: 'ابحث في عملاء نقطة البيع…',
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _searching
                      ? const Padding(
                          padding: EdgeInsets.all(12),
                          child: SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      : (_searchCtrl.text.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.clear_rounded),
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() => _matches = const []);
                              },
                            )),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              if (_matches.isNotEmpty) ...[
                const SizedBox(height: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 140),
                  child: Material(
                    color: palette.surface,
                    borderRadius: BorderRadius.circular(8),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: _matches.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, i) {
                        final c = _matches[i];
                        return ListTile(
                          dense: true,
                          title: Text(
                            c.fullName ?? 'عميل',
                            style:
                                const TextStyle(fontWeight: FontWeight.w800),
                          ),
                          subtitle: Text(
                            [
                              if ((c.phone ?? '').isNotEmpty) c.phone,
                              if ((c.address ?? '').isNotEmpty) c.address,
                            ].whereType<String>().join(' — '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => _applyCustomer(c),
                        );
                      },
                    ),
                  ),
                ),
              ],
              if (_selectedCustomer != null) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: InputChip(
                    key: const Key('external-order-linked-customer'),
                    avatar: const Icon(Icons.person_rounded, size: 16),
                    label: Text(
                      'مرتبط: ${_selectedCustomer!.fullName ?? _selectedCustomer!.phone ?? ''}',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    onDeleted: _clearCustomerLink,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                key: const Key('external-order-name'),
                controller: _nameCtrl,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'اسم العميل *',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('external-order-phone'),
                controller: _phoneCtrl,
                keyboardType: TextInputType.phone,
                textDirection: TextDirection.ltr,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'رقم التليفون *',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('external-order-address'),
                controller: _addressCtrl,
                minLines: 2,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'العنوان',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'بيانات الفاتورة',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  color: palette.accent,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('external-order-invoice-no'),
                controller: _invoiceNoCtrl,
                decoration: const InputDecoration(
                  labelText: 'رقم فاتورة الكاشير (اختياري)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('external-order-invoice-total'),
                controller: _invoiceTotalCtrl,
                enabled: !_paidInStore,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                ],
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'إجمالي الفاتورة (للتحصيل)',
                  border: const OutlineInputBorder(),
                  isDense: true,
                  suffixText: 'ج.م',
                  helperText: _paidInStore
                      ? 'التحصيل من العميل = 0 (مدفوع في المحل)'
                      : null,
                ),
              ),
              CheckboxListTile(
                key: const Key('external-order-paid-in-store'),
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _paidInStore,
                onChanged: (v) => setState(() {
                  _paidInStore = v ?? false;
                  if (_paidInStore) {
                    _payment = ExternalOrderPayment.paidInStore;
                  } else if (_payment == ExternalOrderPayment.paidInStore) {
                    _payment = ExternalOrderPayment.cash;
                  }
                }),
                title: const Text(
                  'مدفوع بالكامل في المحل',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
                controlAffinity: ListTileControlAffinity.leading,
              ),
              const SizedBox(height: 6),
              Text(
                'رسوم التوصيل',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: palette.muted,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final fee in _fees)
                    ChoiceChip(
                      key: Key('external-order-fee-${fee.toInt()}'),
                      visualDensity: VisualDensity.compact,
                      label: Text(
                        fee == 0 ? 'مجاني' : AppCurrency.of(fee),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      selected: _deliveryFee == fee,
                      onSelected: (_) => setState(() => _deliveryFee = fee),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                'طريقة الدفع',
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: palette.muted,
                ),
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                children: [
                  for (final method in ExternalOrderPayment.values)
                    ChoiceChip(
                      key: Key('external-order-pay-${method.value}'),
                      label: Text(method.label),
                      selected: _payment == method,
                      onSelected: _paidInStore &&
                              method != ExternalOrderPayment.paidInStore
                          ? null
                          : (_) => setState(() {
                                _payment = method;
                                if (method ==
                                    ExternalOrderPayment.paidInStore) {
                                  _paidInStore = true;
                                } else {
                                  _paidInStore = false;
                                }
                              }),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              if (_loadingDrivers)
                const LinearProgressIndicator()
              else
                DropdownButtonFormField<String?>(
                  key: const Key('external-order-driver'),
                  // ignore: deprecated_member_use
                  value: _driverName,
                  decoration: const InputDecoration(
                    labelText: 'تعيين الطيار (اختياري)',
                    border: OutlineInputBorder(),
                    isDense: true,
                    helperText:
                        'فارغ ← للطيار | مع طيار ← يخرج للتوصيل مباشرة',
                  ),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('— بدون طيار (للطيار) —'),
                    ),
                    for (final name in _drivers)
                      DropdownMenuItem<String?>(
                        value: name,
                        child: Text(name),
                      ),
                  ],
                  onChanged: (v) => setState(() => _driverName = v),
                ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('external-order-notes'),
                controller: _notesCtrl,
                minLines: 2,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'ملاحظات (عدد الشنط / تعليمات…)',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF3E0),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: const Color(0xFFE65100).withValues(alpha: 0.35),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.payments_rounded,
                        color: Color(0xFFE65100)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'مبلغ التحصيل من العميل: ${AppCurrency.of(_collectable)}'
                        '${_paidInStore ? ' (مدفوع في المحل)' : ''}'
                        ' · رسوم التوصيل: ${AppCurrency.of(_deliveryFee)}',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ],
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: const TextStyle(
                    color: Colors.red,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const Key('external-order-cancel'),
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton.icon(
          key: const Key('external-order-save'),
          onPressed: _saving ? null : _submit,
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFFE65100),
          ),
          icon: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Icon(Icons.save_rounded, size: 18),
          label: Text(
            _saving ? 'جاري الحفظ…' : 'حفظ الأوردر',
            style: const TextStyle(fontWeight: FontWeight.w900),
          ),
        ),
      ],
    );
  }
}
