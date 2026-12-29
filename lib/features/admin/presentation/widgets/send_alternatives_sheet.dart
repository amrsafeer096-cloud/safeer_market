import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/app_currency.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../../core/widgets/barcode_scan_icon.dart';
import '../../../home/presentation/widgets/product_thumb.dart';
import '../../../search/presentation/providers/barcode_scanner_provider.dart';
import '../../data/order_activity_log_service.dart';
import '../../data/order_alternatives_service.dart';
import '../../domain/substitute_quantity.dart';
import 'substitute_qty_control.dart';
import '../../domain/entities/admin_order.dart';
import '../../domain/order_item_alternative.dart';
import '../providers/order_alternatives_providers.dart';
import 'voice_notification_controls.dart';
import '../providers/staff_session_providers.dart';

/// Opens the «إرسال بدائل» flow for [item] on [orderId].
Future<bool> showSendAlternativesSheet(
  BuildContext context, {
  required String orderId,
  required AdminOrderItem item,
  required bool notifyCustomer,
  String? customerUserId,
}) async {
  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _SendAlternativesSheet(
      orderId: orderId,
      item: item,
      notifyCustomer: notifyCustomer,
      customerUserId: customerUserId,
    ),
  );
  return result == true;
}

class _SendAlternativesSheet extends ConsumerStatefulWidget {
  const _SendAlternativesSheet({
    required this.orderId,
    required this.item,
    required this.notifyCustomer,
    this.customerUserId,
  });

  final String orderId;
  final AdminOrderItem item;
  final bool notifyCustomer;
  final String? customerUserId;

  @override
  ConsumerState<_SendAlternativesSheet> createState() =>
      _SendAlternativesSheetState();
}

class _SendAlternativesSheetState extends ConsumerState<_SendAlternativesSheet> {
  final _search = TextEditingController();
  final _picked = <AlternativeProduct>[];
  var _searching = false;
  var _submitting = false;
  List<AlternativeProduct> _matches = const [];
  String? _error;
  var _available = 0;

  /// Substitutes whose quantity the preparer set by hand.
  final _manualQty = <String>{};

  int get _requested => requestedItemQty(widget.item);
  int get _missing => _requested - _available;

  int _defaultQty(AlternativeProduct p) => defaultSubstituteQty(
        missing: _missing,
        originalWeighted: widget.item.isWeighted,
        substituteWeighted: p.weighted,
      );

  void _setAvailable(int value) {
    if (!isValidAvailableQty(value, _requested)) return;
    setState(() {
      _available = value;
      for (var i = 0; i < _picked.length; i++) {
        final p = _picked[i];
        if (!_manualQty.contains(p.productId)) {
          _picked[i] = p.withQty(_defaultQty(p));
        }
      }
    });
  }

  void _setQty(AlternativeProduct p, int qty) {
    final i = _picked.indexWhere((e) => e.productId == p.productId);
    if (i < 0) return;
    setState(() {
      _manualQty.add(p.productId);
      _picked[i] = p.withQty(qty);
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    if (kIsWeb) {
      setState(() => _error = 'امسح يدوياً بالبحث عن الباركود على الويب');
      return;
    }
    try {
      final code = await ref.read(barcodeScannerProvider)(context);
      if (code == null || code == '-1' || !mounted) return;
      await _addByBarcode(code);
    } catch (error) {
      if (mounted) setState(() => _error = 'تعذر فتح الماسح: $error');
    }
  }

  Future<void> _addByBarcode(String code) async {
    setState(() {
      _error = null;
      _searching = true;
    });
    try {
      final product = await ref
          .read(orderAlternativesServiceProvider)
          .findProductByBarcode(code);
      if (!mounted) return;
      if (product == null) {
        setState(() => _error = 'لا يوجد منتج بهذا الباركود');
        return;
      }
      _addProduct(product);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _runSearch(String query) async {
    if (query.trim().length < 2) {
      setState(() => _matches = const []);
      return;
    }
    setState(() {
      _searching = true;
      _error = null;
    });
    try {
      final matches = await ref
          .read(orderAlternativesServiceProvider)
          .searchProducts(query);
      if (mounted) setState(() => _matches = matches);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  void _addProduct(AlternativeProduct product) {
    if (_picked.any((p) => p.productId == product.productId)) {
      setState(() => _error = 'هذا المنتج مضاف بالفعل');
      return;
    }
    if (product.productId == widget.item.productId) {
      setState(() => _error = 'لا يمكن إضافة نفس المنتج الأصلي');
      return;
    }
    if (_picked.length >= 3) {
      setState(() => _error = 'الحد الأقصى 3 بدائل');
      return;
    }
    setState(() {
      _manualQty.remove(product.productId);
      _picked.add(product.withQty(_defaultQty(product)));
      _error = null;
      _matches = const [];
      _search.clear();
    });
  }

  Future<void> _submit() async {
    if (_picked.isEmpty || _submitting) return;
    if (!isValidAvailableQty(_available, _requested)) {
      setState(() => _error = 'الكمية المتوفرة يجب أن تكون أقل من المطلوب');
      return;
    }
    setState(() => _submitting = true);
    try {
      final staff = ref.read(staffSessionProvider);
      OrderVoiceSelfActions.mark(widget.orderId);
      await ref.read(orderAlternativesServiceProvider).submitAlternatives(
            orderId: widget.orderId,
            orderItemId: widget.item.id,
            products: _picked,
            staffId: staff?.id,
            notifyCustomer: widget.notifyCustomer,
            customerUserId: widget.customerUserId,
            availableOriginalQty: _available,
          );
      final weighted = widget.item.isWeighted;
      final options = _picked
          .map((p) =>
              '${formatItemQty(p.proposedQty ?? _defaultQty(p), weighted: p.weighted)}'
              ' × (${p.name})')
          .join(' أو ');
      unawaited(logOrderActivity(
        widget.orderId,
        [
          OrderActivityEntry(
            actionType: OrderActivityType.substituteProposed,
            itemName: widget.item.productName,
            details: _available > 0
                ? 'اقتراح بديل لـ ${itemQtyNumber(_missing, weighted: weighted)} '
                    'من ${itemQtyNumber(_requested, weighted: weighted)} ← $options'
                : 'اقتراح بديل ← $options',
          ),
        ],
        staff: staff,
      ));
      if (mounted) Navigator.pop(context, true);
    } on OrderAlternativesFailure catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    final weighted = widget.item.isWeighted;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(16, 12, 16, 16 + bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'إرسال بدائل',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
                ),
              ),
              IconButton(
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          Text(
            'الأصل: ${widget.item.productName}',
            style: TextStyle(color: palette.muted, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: palette.accent.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: palette.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'المطلوب: ${formatItemQty(_requested, weighted: weighted)}',
                  key: const Key('substitute-requested-qty'),
                  style: const TextStyle(fontWeight: FontWeight.w900),
                ),
                const SizedBox(height: 8),
                const Text(
                  'الكمية المتوفرة من الصنف الأصلي',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                ),
                const SizedBox(height: 4),
                SubstituteQtyControl(
                  keyPrefix: 'substitute-available',
                  value: _available,
                  weighted: weighted,
                  min: 0,
                  max: _requested - 1,
                  onChanged: _setAvailable,
                ),
                const SizedBox(height: 6),
                Text(
                  'الكمية المطلوب تبديلها: '
                  '${itemQtyNumber(_missing, weighted: weighted)}',
                  key: const Key('substitute-missing-qty'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    color: Color(0xFFC2410C),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _search,
                  onChanged: _runSearch,
                  decoration: const InputDecoration(
                    hintText: 'بحث بالاسم أو الباركود',
                    prefixIcon: Icon(Icons.search_rounded),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: _scan,
                icon: const BarcodeIcon(size: 20, color: Colors.white),
                label: const Text('مسح'),
              ),
            ],
          ),
          if (_searching) const LinearProgressIndicator(),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(_error!,
                  style: const TextStyle(
                      color: Colors.red, fontWeight: FontWeight.w700)),
            ),
          if (_matches.isNotEmpty)
            SizedBox(
              height: 140,
              child: ListView.builder(
                itemCount: _matches.length,
                itemBuilder: (context, index) {
                  final p = _matches[index];
                  return ListTile(
                    dense: true,
                    leading: ProductThumb(
                        imageUrl: p.imageUrl, size: 40, iconSize: 16),
                    title: Text(p.name,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      [
                        if (p.barcode != null) p.barcode!,
                        AppCurrency.of(p.price),
                      ].join(' • '),
                      textDirection: TextDirection.ltr,
                    ),
                    trailing: const Icon(Icons.add_circle_outline),
                    onTap: () => _addProduct(p),
                  );
                },
              ),
            ),
          const SizedBox(height: 8),
          Text(
            'البدائل المختارة (${_picked.length}/3)',
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          if (_picked.isEmpty)
            Text('امسح أو ابحث لإضافة حتى 3 منتجات بديلة',
                style: TextStyle(color: palette.muted))
          else
            for (final p in _picked) ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: ProductThumb(
                    imageUrl: p.imageUrl, size: 44, iconSize: 18),
                title: Text(p.name,
                    maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  [
                    if (p.barcode != null) p.barcode!,
                    AppCurrency.of(p.price),
                  ].join(' • '),
                  textDirection: TextDirection.ltr,
                ),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline, color: Colors.red),
                  onPressed: () => setState(() => _picked.remove(p)),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text(
                      'الكمية المقترحة من البديل',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                    ),
                    SubstituteQtyControl(
                      keyPrefix: 'substitute-qty-${p.productId}',
                      value: p.proposedQty ?? _defaultQty(p),
                      weighted: p.weighted,
                      max: p.weighted ? 50000 : 999,
                      onChanged: (v) => _setQty(p, v),
                    ),
                  ],
                ),
              ),
            ],
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _picked.isEmpty || _submitting ? null : _submit,
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.secondary,
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            child: _submitting
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white),
                  )
                : Text(
                    widget.notifyCustomer
                        ? 'إرسال البدائل للعميل'
                        : 'إرسال البدائل للمتلقي',
                    style: const TextStyle(fontWeight: FontWeight.w900),
                  ),
          ),
        ],
      ),
    );
  }
}
