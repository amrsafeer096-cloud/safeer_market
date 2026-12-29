import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/app_currency.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../admin/data/order_activity_log_service.dart';
import '../../../admin/domain/phone_order.dart';
import '../../../admin/domain/product_search_filter.dart';
import '../../../admin/presentation/providers/phone_order_providers.dart';
import '../../../admin/presentation/providers/staff_session_providers.dart';
import '../../../admin/presentation/widgets/product_details_dialog.dart';
import '../../../admin/presentation/widgets/staff_product_search_tile.dart';
import '../../../admin/presentation/widgets/voice_notification_controls.dart';
import '../../../cart/domain/weight_options.dart';
import '../../../home/domain/entities/product.dart';
import '../../data/order_edit_service.dart';
import '../../domain/order_editability.dart';
import '../../domain/order_payment.dart';

/// Opens live order editing. Sets `is_being_edited` while open.
Future<bool> showEditOrderSheet(
  BuildContext context, {
  required String orderId,
  required String startedBy,
  double deliveryFee = 0,
  bool allowPaymentChange = false,
}) async {
  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    isDismissible: false,
    enableDrag: false,
    builder: (_) => EditOrderSheet(
      orderId: orderId,
      startedBy: startedBy,
      deliveryFee: deliveryFee,
      allowPaymentChange: allowPaymentChange,
    ),
  );
  return result == true;
}

class EditOrderSheet extends ConsumerStatefulWidget {
  const EditOrderSheet({
    super.key,
    required this.orderId,
    required this.startedBy,
    this.deliveryFee = 0,
    this.allowPaymentChange = false,
  });

  final String orderId;
  final String startedBy;
  final double deliveryFee;

  /// Staff only: shows «طريقة الدفع» so the payment method can be changed
  /// together with (or without) the items.
  final bool allowPaymentChange;

  @override
  ConsumerState<EditOrderSheet> createState() => _EditOrderSheetState();
}

class _EditOrderSheetState extends ConsumerState<EditOrderSheet> {
  final _search = TextEditingController();
  final _lines = <OrderEditLine>[];
  List<OrderEditLine> _originalLines = const [];
  var _loading = true;
  var _saving = false;
  var _lockHeld = false;
  Object? _error;
  List<Product> _hits = const [];
  var _filter = ProductSearchFilterMode.inStock;
  Timer? _debounce;

  /// The order's payment method when the sheet opened, and the one picked
  /// now (both canonical, see [canonicalOrderPayment]).
  String? _originalPayment;
  String? _payment;
  var _itemsSignature = '';

  /// «عنوان العميل» — editable while the order is «جديد» / «تحضير».
  var _addressEditable = false;
  String? _originalAddress;
  PhoneOrderCustomer? _customer;
  List<PhoneOrderCustomerAddress> _savedAddresses = const [];
  PhoneOrderCustomerAddress? _pickedAddress;
  var _addressFieldsEdited = false;
  var _saveAddressToCustomer = false;
  var _addressSaved = false;
  final _addrFull = TextEditingController();
  final _addrStreet = TextEditingController();
  final _addrBuilding = TextEditingController();
  final _addrFloor = TextEditingController();
  final _addrApartment = TextEditingController();
  final _addrArea = TextEditingController();
  final _addrLandmark = TextEditingController();

  // Read once: `ref` can't be used in dispose(), where the lock is released.
  late final OrderEditService _service;

  @override
  void initState() {
    super.initState();
    _service = ref.read(orderEditServiceProvider);
    _bootstrap();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    for (final c in [
      _addrFull,
      _addrStreet,
      _addrBuilding,
      _addrFloor,
      _addrApartment,
      _addrArea,
      _addrLandmark,
    ]) {
      c.dispose();
    }
    if (_lockHeld && !_saving) {
      unawaited(_service.cancelEdit(widget.orderId));
    }
    super.dispose();
  }

  Future<void> _bootstrap() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _service.beginEdit(
        orderId: widget.orderId,
        startedBy: widget.startedBy,
      );
      _lockHeld = true;
      final items = await _service.fetchEditableItems(widget.orderId);
      String? payment;
      if (widget.allowPaymentChange) {
        payment = canonicalOrderPayment(
          await _service.fetchPaymentMethod(widget.orderId),
        );
      }
      Map<String, dynamic>? head;
      try {
        head = await _service.fetchAddressContext(widget.orderId);
      } catch (_) {
        head = null;
      }
      if (!mounted) return;
      setState(() {
        _lines
          ..clear()
          ..addAll(items);
        _originalLines = [for (final line in items) line.copyWith()];
        _itemsSignature = _signatureOf(_lines);
        _originalPayment = payment;
        _payment = payment;
        _applyAddressContext(head);
        _loading = false;
      });
      unawaited(_loadSavedAddresses());
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  void _applyAddressContext(Map<String, dynamic>? head) {
    if (head == null) return;
    final status = '${head['status'] ?? ''}'.trim().toLowerCase();
    _addressEditable =
        const {'pending', 'new', 'preparing', 'processing'}.contains(status);
    _originalAddress = _text(head['address_details']);
    _addrFull.text = _originalAddress ?? '';
    _addrArea.text = _text(head['delivery_area']) ?? '';
    final posId = switch (head['pos_customer_id']) {
      final num n => n.toInt(),
      final String t => int.tryParse(t),
      _ => null,
    };
    final userId = _text(head['user_id']);
    if (posId != null || userId != null) {
      _customer = PhoneOrderCustomer(
        source: posId != null
            ? PhoneOrderCustomerSource.pos
            : PhoneOrderCustomerSource.app,
        posCustomerId: posId,
        userId: userId,
        fullName: _text(head['customer_name']),
      );
    }
  }

  static String? _text(Object? value) {
    final t = value?.toString().trim();
    return (t == null || t.isEmpty) ? null : t;
  }

  Future<void> _loadSavedAddresses() async {
    final customer = _customer;
    if (customer == null || !_addressEditable) return;
    try {
      final details = await ref
          .read(phoneOrdersRepositoryProvider)
          .fetchCustomerDetails(customer);
      if (!mounted) return;
      setState(() => _savedAddresses = details.addresses);
    } catch (_) {}
  }

  void _pickSavedAddress(PhoneOrderCustomerAddress addr) {
    setState(() {
      _pickedAddress = addr;
      _addressFieldsEdited = false;
      _addrFull.text = addr.address;
      _addrStreet.text = addr.street ?? '';
      _addrBuilding.text = addr.building ?? '';
      _addrFloor.text = addr.floor ?? '';
      _addrApartment.text = addr.apartment ?? '';
      _addrArea.text = addr.zone ?? _addrArea.text;
      _addrLandmark.text = addr.landmark ?? '';
    });
  }

  /// Rebuilds the full line from the parts after a part was edited.
  void _onAddressPartChanged(String _) {
    final parts = [
      _addrStreet.text.trim(),
      if (_addrBuilding.text.trim().isNotEmpty)
        'عمارة ${_addrBuilding.text.trim()}',
      if (_addrFloor.text.trim().isNotEmpty) 'الدور ${_addrFloor.text.trim()}',
      if (_addrApartment.text.trim().isNotEmpty)
        'شقة ${_addrApartment.text.trim()}',
      _addrArea.text.trim(),
      if (_addrLandmark.text.trim().isNotEmpty)
        'بجوار ${_addrLandmark.text.trim()}',
    ].where((p) => p.isNotEmpty);
    setState(() {
      _addressFieldsEdited = true;
      _addrFull.text = parts.join('، ');
    });
  }

  String get _newAddress => _addrFull.text.trim();

  bool get _addressChanged =>
      _addressEditable &&
      _newAddress.isNotEmpty &&
      _newAddress != (_originalAddress ?? '').trim();

  static String _signatureOf(List<OrderEditLine> lines) => [
        for (final l in lines)
          '${l.productId}|${l.quantity}|${l.weightInGrams}|${l.unitPrice}|'
              '${l.trimmedNotes}',
      ].join(';');

  bool get _itemsChanged => _signatureOf(_lines) != _itemsSignature;

  bool get _paymentChanged =>
      widget.allowPaymentChange &&
      _payment != null &&
      _payment != _originalPayment;

  double get _itemsTotal =>
      _lines.fold<double>(0, (sum, line) => sum + line.lineTotal);

  double get _grandTotal => _itemsTotal + widget.deliveryFee;

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 280), () async {
      try {
        final hits = await _service.searchCatalog(
          value,
          filter: _filter,
        );
        if (!mounted) return;
        setState(() => _hits = hits);
      } catch (_) {
        if (!mounted) return;
        setState(() => _hits = const []);
      }
    });
  }

  OrderEditLine? _lineOf(String productId) {
    for (final line in _lines) {
      if (line.productId == productId) return line;
    }
    return null;
  }

  String _qtyLabel(Product product) {
    final line = _lineOf(product.id);
    if (line == null) return '0';
    if (line.soldByWeight) {
      final grams = line.weightInGrams ?? 0;
      return grams > 0 ? WeightOptions.compactLabel(grams) : '0';
    }
    return '${line.quantity}';
  }

  Future<void> _addProduct(Product product) async {
    if (product.isWeightBased) {
      // Same Reception ladder: 0 → 125 → 250 → 500 → 750 → 1000 → +250g.
      final existing = _lineOf(product.id);
      final next = WeightOptions.nextAdmin(
        existing?.weightInGrams ?? 0,
        maxGramsLimit: WeightOptions.adminMaxGrams,
      );
      _applyWeight(product, next, existing?.notes);
      return;
    }
    final existing = _lines.indexWhere((l) => l.productId == product.id);
    setState(() {
      if (existing >= 0) {
        _lines[existing].quantity += 1;
      } else {
        _lines.add(
          OrderEditLine(
            productId: product.id,
            productName: product.name,
            barcode: product.barcode,
            imageUrl: product.imageUrl,
            listPrice: product.hasActiveOffer ? product.price : null,
            stockQuantity: product.stockQuantity,
            unitPrice: product.effectivePrice,
            quantity: 1,
            isWeightBased: false,
            unit: product.unit,
          ),
        );
      }
    });
  }

  void _applyWeight(Product product, int grams, String? notes) {
    final existing = _lineOf(product.id);
    setState(() {
      if (grams <= 0) {
        _lines.removeWhere((l) => l.productId == product.id);
        return;
      }
      if (existing != null) {
        existing
          ..weightInGrams = grams
          ..quantity = 1
          ..notes = notes;
      } else {
        _lines.add(
          OrderEditLine(
            productId: product.id,
            productName: product.name,
            barcode: product.barcode,
            imageUrl: product.imageUrl,
            listPrice: product.hasActiveOffer ? product.price : null,
            stockQuantity: product.stockQuantity,
            unitPrice: product.effectivePrice,
            quantity: 1,
            weightInGrams: grams,
            notes: notes,
            isWeightBased: true,
            unit: Product.weightUnit,
          ),
        );
      }
    });
  }

  Future<void> _pickWeight(Product product) async {
    final existing = _lineOf(product.id);
    await showProductDetailsDialog(
      context,
      product: product,
      initialNotes: existing?.notes,
      initialGrams: existing?.weightInGrams,
      onAddQuantity: (_, __) {},
      onConfirmWeight: (grams, notes) => _applyWeight(product, grams, notes),
    );
  }

  void _removeOne(String productId) {
    final i = _lines.indexWhere((l) => l.productId == productId);
    if (i < 0) return;
    final line = _lines[i];
    setState(() {
      if (line.soldByWeight) {
        final grams = line.weightInGrams ?? 0;
        final prev = WeightOptions.previousAdmin(grams);
        if (prev <= 0) {
          _lines.removeAt(i);
        } else {
          line.weightInGrams = prev;
          line.quantity = 1;
        }
        return;
      }
      if (line.quantity <= 1) {
        _lines.removeAt(i);
      } else {
        line.quantity -= 1;
      }
    });
  }

  Future<void> _openLineEditor(Product product) async {
    final line = _lineOf(product.id);
    if (product.isWeightBased || (line?.soldByWeight ?? false)) {
      await _pickWeight(product);
      return;
    }
    if (line == null) {
      await _addProduct(product);
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => _EditOrderQtyDialog(
        productName: line.productName,
        initialQuantity: line.quantity,
        initialNotes: line.notes,
        onSave: (qty, notes) {
          setState(() {
            if (qty <= 0) {
              _lines.removeWhere((l) => l.productId == product.id);
            } else {
              line
                ..quantity = qty
                ..notes = notes;
            }
          });
        },
        onRemove: () {
          setState(() {
            _lines.removeWhere((l) => l.productId == product.id);
          });
        },
      ),
    );
  }

  Future<void> _saveAddress() async {
    final picked = _pickedAddress;
    await _service.updateAddress(
      orderId: widget.orderId,
      address: _newAddress,
      previousAddress: _originalAddress,
      staff: ref.read(staffSessionProvider),
      area: _addrArea.text,
      fujitsuAddressId: _addressFieldsEdited ? null : picked?.fujitsuAddressId,
    );
    final customer = _customer;
    final updatesSaved = picked != null && !_addressFieldsEdited;
    if (!_saveAddressToCustomer || customer == null || updatesSaved) return;
    String? blank(TextEditingController c) =>
        c.text.trim().isEmpty ? null : c.text.trim();
    try {
      await ref.read(phoneOrdersRepositoryProvider).upsertCustomerAddress(
            posCustomerId: customer.posCustomerId,
            userId: customer.userId,
            addressId: picked?.customerAddressId,
            address: _newAddress,
            zone: blank(_addrArea),
            building: blank(_addrBuilding),
            street: blank(_addrStreet),
            landmark: blank(_addrLandmark),
            floor: blank(_addrFloor),
            apartment: blank(_addrApartment),
          );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        backgroundColor: AppColors.secondary,
        content: Text('تم تعديل عنوان الطلب، وتعذّر حفظه في بيانات العميل: $error'),
      ));
    }
  }

  Widget _addressSection(AppPalette palette) {
    InputDecoration deco(String label) => InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          isDense: true,
        );
    Widget part(TextEditingController c, String label, String key) => SizedBox(
          width: 150,
          child: TextField(
            key: Key('edit-order-address-$key'),
            controller: c,
            decoration: deco(label),
            onChanged: _onAddressPartChanged,
          ),
        );
    return Container(
      key: const Key('edit-order-address-section'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.card,
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.location_on_outlined,
                  size: 18, color: palette.accent),
              const SizedBox(width: 6),
              const Text(
                'عنوان العميل',
                style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15),
              ),
            ],
          ),
          if (_savedAddresses.length > 1 ||
              (_savedAddresses.length == 1 &&
                  _savedAddresses.first.address.trim() !=
                      (_originalAddress ?? '').trim())) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var i = 0; i < _savedAddresses.length; i++)
                  ChoiceChip(
                    key: Key('edit-order-saved-address-$i'),
                    label: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 260),
                      child: Text(
                        _savedAddresses[i].address,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    selected: _pickedAddress?.id == _savedAddresses[i].id,
                    onSelected: (_) => _pickSavedAddress(_savedAddresses[i]),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              part(_addrStreet, 'الشارع', 'street'),
              part(_addrBuilding, 'العمارة', 'building'),
              part(_addrFloor, 'الدور', 'floor'),
              part(_addrApartment, 'الشقة', 'apartment'),
              part(_addrArea, 'المنطقة', 'area'),
              part(_addrLandmark, 'علامة مميزة', 'landmark'),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            key: const Key('edit-order-address-full'),
            controller: _addrFull,
            minLines: 1,
            maxLines: 3,
            decoration: deco('العنوان بالكامل'),
            onChanged: (_) => setState(() => _addressFieldsEdited = true),
          ),
          if (_addressChanged) ...[
            const SizedBox(height: 6),
            Text(
              'سيتم تغيير العنوان من «${_originalAddress ?? '—'}»',
              key: const Key('edit-order-address-change-note'),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: palette.accent,
              ),
            ),
          ],
          if (_customer != null)
            CheckboxListTile(
              key: const Key('edit-order-address-save-to-customer'),
              contentPadding: EdgeInsets.zero,
              dense: true,
              controlAffinity: ListTileControlAffinity.leading,
              value: _saveAddressToCustomer,
              onChanged: (v) =>
                  setState(() => _saveAddressToCustomer = v ?? false),
              title: const Text('حفظ هذا العنوان أيضاً في بيانات العميل'),
            ),
        ],
      ),
    );
  }

  Future<void> _closeWithoutSave() async {
    if (_saving) return;
    try {
      if (_lockHeld) {
        await _service.cancelEdit(widget.orderId);
        _lockHeld = false;
      }
    } catch (_) {}
    if (mounted) Navigator.pop(context, false);
  }

  Future<void> _confirm() async {
    if (_saving) return;
    if (_lines.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          backgroundColor: AppColors.secondary,
          content: Text('يجب أن يحتوي الطلب على صنف واحد على الأقل'),
        ),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final addressOnly = !_paymentChanged && !_itemsChanged &&
          (_addressChanged || _addressSaved);
      if (_addressChanged) {
        await _saveAddress();
        _addressSaved = true;
        _originalAddress = _newAddress;
      }
      if (addressOnly) {
        // Address only: release the edit lock, items stay untouched.
        await _service.cancelEdit(widget.orderId);
      } else if (_paymentChanged && !_itemsChanged) {
        // Only the payment method changed: leave the items (and their
        // Fujitsu item sync) alone; the lock is released by the RPC.
        await _service.updatePaymentMethod(
          orderId: widget.orderId,
          paymentMethod: _payment!,
        );
      } else {
        // apply_order_edit → is_being_edited=false + items_updated_at=now()
        // which enqueues fujitsu_sync_queue action=update_items.
        OrderVoiceSelfActions.mark(widget.orderId);
        await _service.applyEdit(
          orderId: widget.orderId,
          lines: _lines,
          paymentMethod: _paymentChanged ? _payment : null,
        );
        if (widget.startedBy != 'customer' && mounted) {
          unawaited(logOrderActivity(
            widget.orderId,
            diffOrderEdit(_originalLines, _lines),
            staff: ref.read(staffSessionProvider),
          ));
        }
      }
      _lockHeld = false;
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: AppColors.secondary,
          content: Text('تعذّر حفظ التعديلات: $error'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final height = MediaQuery.sizeOf(context).height * 0.92;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        await _closeWithoutSave();
      },
      child: SizedBox(
        height: height,
        child: Material(
          color: palette.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
          child: Column(
            children: [
              const SizedBox(height: 8),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: palette.border,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'تعديل الطلب',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: _saving ? null : _closeWithoutSave,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(child: _body(palette)),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'الأصناف: ${AppCurrency.of(_itemsTotal)}  •  '
                        'التوصيل: ${AppCurrency.of(widget.deliveryFee)}  •  '
                        'الإجمالي: ${AppCurrency.of(_grandTotal)}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 8),
                      FilledButton.icon(
                        key: const Key('confirm-order-edits'),
                        onPressed: (_saving || _loading) ? null : _confirm,
                        icon: _saving
                            ? const SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.check_rounded),
                        label: const Text('تأكيد التعديلات'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(AppPalette palette) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('تعذّر فتح التعديل:\n$_error', textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: _bootstrap,
                child: const Text('إعادة المحاولة'),
              ),
              const SizedBox(height: 8),
              Text(
                'شغّل في Supabase:\n'
                '20261124020000_order_live_editing_and_fujitsu_item_sync.sql',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: palette.muted),
              ),
            ],
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      children: [
        if (widget.allowPaymentChange) ...[
          _PaymentMethodSection(
            current: _originalPayment,
            selected: _payment,
            onChanged: (value) => setState(() => _payment = value),
          ),
          const SizedBox(height: 14),
        ],
        if (_addressEditable) ...[
          _addressSection(palette),
          const SizedBox(height: 14),
        ],
        TextField(
          key: const Key('edit-order-search'),
          controller: _search,
          onChanged: _onSearchChanged,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: 'بحث بالاسم أو الباركود',
            prefixIcon: const Icon(Icons.qr_code_scanner_rounded),
            suffixIcon: ProductSearchFilterButton(
              mode: _filter,
              onChanged: (mode) {
                setState(() => _filter = mode);
                _onSearchChanged(_search.text);
              },
            ),
            border: const OutlineInputBorder(),
            isDense: true,
          ),
        ),
        if (_hits.isNotEmpty) ...[
          const SizedBox(height: 8),
          const Text(
            'نتائج البحث',
            style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15),
          ),
          const SizedBox(height: 4),
          for (final product in _hits) ...[
            StaffProductSearchTile(
              product: product,
              quantityLabel: _qtyLabel(product),
              inCart: _lineOf(product.id) != null,
              showZeroStockInRed:
                  _filter == ProductSearchFilterMode.allItems ||
                      _filter == ProductSearchFilterMode.outOfStock,
              openOnDoubleTap: true,
              onAdd: () => _addProduct(product),
              onRemove: () => _removeOne(product.id),
              onOpen: () => _openLineEditor(product),
            ),
            const Divider(height: 1, indent: 12),
          ],
          const SizedBox(height: 12),
        ],
        const Text(
          'أصناف الطلب',
          style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15),
        ),
        const SizedBox(height: 8),
        if (_lines.isEmpty)
          Text(
            'لا توجد أصناف — أضف منتجاً من البحث',
            style: TextStyle(color: palette.muted),
          )
        else
          for (final line in _lines)
            _OrderLineAsProductTile(
              line: line,
              onAdd: () {
                if (line.soldByWeight) {
                  final next = WeightOptions.nextAdmin(
                    line.weightInGrams ?? 0,
                    maxGramsLimit: WeightOptions.adminMaxGrams,
                  );
                  _applyWeight(line.toProduct(), next, line.notes);
                } else {
                  setState(() => line.quantity += 1);
                }
              },
              onRemove: () => _removeOne(line.productId),
              onOpen: () => unawaited(_openLineEditor(line.toProduct())),
            ),
      ],
    );
  }
}

/// «طريقة الدفع»: the order's methods as selectable chips, pre-selected with
/// the current one. Shows what will change once another is picked.
class _PaymentMethodSection extends StatelessWidget {
  const _PaymentMethodSection({
    required this.current,
    required this.selected,
    required this.onChanged,
  });

  final String? current;
  final String? selected;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final changed = selected != null && selected != current;
    return Container(
      key: const Key('edit-order-payment-section'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.card,
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.payments_outlined, size: 18, color: palette.accent),
              const SizedBox(width: 6),
              const Text(
                'طريقة الدفع',
                style: TextStyle(fontWeight: FontWeight.w900, fontSize: 15),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final choice in orderPaymentChoicesFor(current))
                ChoiceChip(
                  key: Key('edit-order-payment-${choice.value}'),
                  label: Text(
                    choice.label,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  selected: selected == choice.value,
                  onSelected: (_) => onChanged(choice.value),
                ),
            ],
          ),
          if (changed) ...[
            const SizedBox(height: 8),
            Text(
              'سيتم تغيير الدفع من «${orderPaymentChoiceLabel(current)}» '
              'إلى «${orderPaymentChoiceLabel(selected)}»',
              key: const Key('edit-order-payment-change-note'),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: palette.accent,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Existing cart line rendered with the same staff product tile chrome.
class _OrderLineAsProductTile extends StatelessWidget {
  const _OrderLineAsProductTile({
    required this.line,
    required this.onAdd,
    required this.onRemove,
    required this.onOpen,
  });

  final OrderEditLine line;
  final VoidCallback onAdd;
  final VoidCallback onRemove;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final grams = line.weightInGrams;
    final qtyLabel = line.soldByWeight && grams != null && grams > 0
        ? WeightOptions.compactLabel(grams)
        : '${line.quantity}';
    return StaffProductSearchTile(
      product: line.toProduct(),
      quantityLabel: qtyLabel,
      inCart: true,
      openOnDoubleTap: true,
      onAdd: onAdd,
      onRemove: onRemove,
      onOpen: onOpen,
    );
  }
}

/// Quick piece-quantity editor (pre-filled, +/- keys, cancel item).
class _EditOrderQtyDialog extends StatefulWidget {
  const _EditOrderQtyDialog({
    required this.productName,
    required this.initialQuantity,
    required this.onSave,
    required this.onRemove,
    this.initialNotes,
  });

  final String productName;
  final int initialQuantity;
  final String? initialNotes;
  final void Function(int quantity, String? notes) onSave;
  final VoidCallback onRemove;

  @override
  State<_EditOrderQtyDialog> createState() => _EditOrderQtyDialogState();
}

class _EditOrderQtyDialogState extends State<_EditOrderQtyDialog> {
  static const _maxQty = 9999;
  late final TextEditingController _qty;
  late final TextEditingController _notes;
  late final FocusNode _focus;

  @override
  void initState() {
    super.initState();
    _qty = TextEditingController(text: '${widget.initialQuantity}');
    _notes = TextEditingController(text: widget.initialNotes ?? '');
    _focus = FocusNode(onKeyEvent: _onKey);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _selectAll();
      _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _qty.dispose();
    _notes.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _selectAll() {
    _qty.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _qty.text.length,
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final ch = event.character;
    final isInc = ch == '+' ||
        key == LogicalKeyboardKey.add ||
        key == LogicalKeyboardKey.numpadAdd ||
        key == LogicalKeyboardKey.arrowUp ||
        (key == LogicalKeyboardKey.equal && ch == '+');
    if (isInc) {
      _bump(1);
      return KeyEventResult.handled;
    }
    final isDec = ch == '-' ||
        key == LogicalKeyboardKey.minus ||
        key == LogicalKeyboardKey.numpadSubtract ||
        key == LogicalKeyboardKey.arrowDown;
    if (isDec) {
      _bump(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _save();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _bump(int delta) {
    final current = int.tryParse(_qty.text.trim()) ?? widget.initialQuantity;
    final next = (current + delta).clamp(1, _maxQty);
    setState(() {
      _qty.text = '$next';
      _selectAll();
    });
  }

  void _save() {
    final q = int.tryParse(_qty.text.trim()) ?? 0;
    final notes = _notes.text.trim();
    widget.onSave(q, notes.isEmpty ? null : notes);
    Navigator.of(context).pop();
  }

  void _cancelItem() {
    widget.onRemove();
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const Key('edit-order-qty-dialog'),
      title: Text(
        widget.productName,
        style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              IconButton(
                key: const Key('edit-order-qty-dec'),
                onPressed: () => _bump(-1),
                icon: const Icon(Icons.remove_circle_outline),
              ),
              Expanded(
                child: TextField(
                  key: const Key('edit-order-qty-field'),
                  controller: _qty,
                  focusNode: _focus,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  textAlign: TextAlign.center,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(5),
                  ],
                  onSubmitted: (_) => _save(),
                  decoration: const InputDecoration(
                    labelText: 'الكمية',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              IconButton(
                key: const Key('edit-order-qty-inc'),
                onPressed: () => _bump(1),
                icon: const Icon(Icons.add_circle_outline),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('edit-order-item-notes'),
            controller: _notes,
            maxLines: 2,
            decoration: const InputDecoration(
              labelText: 'ملاحظة للصنف',
              hintText: 'مثال: على ربعين، تقطيع رفيع...',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const Key('edit-order-qty-remove'),
          onPressed: _cancelItem,
          style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
          child: const Text('إلغاء الصنف'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('إغلاق'),
        ),
        FilledButton(
          key: const Key('edit-order-qty-save'),
          onPressed: _save,
          child: const Text('حفظ'),
        ),
      ],
    );
  }
}
