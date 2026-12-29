import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/constants/app_currency.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../cart/domain/weight_options.dart';
import '../../../cart/presentation/widgets/weight_picker_sheet.dart';
import '../../../home/domain/entities/product.dart';
import '../../../home/presentation/widgets/product_thumb.dart';
import '../../../orders/data/order_edit_service.dart';
import '../../../search/presentation/providers/barcode_scanner_provider.dart';
import '../../data/order_activity_log_service.dart';
import '../../data/order_add_item_service.dart';
import '../../domain/substitute_quantity.dart';
import '../../domain/product_search_filter.dart';

Future<bool> showAddOrderItemSheet(
  BuildContext context, {
  required String orderId,
}) async {
  final added = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => AddOrderItemSheet(orderId: orderId),
  );
  return added == true;
}

class AddOrderItemSheet extends ConsumerStatefulWidget {
  const AddOrderItemSheet({super.key, required this.orderId});

  final String orderId;

  @override
  ConsumerState<AddOrderItemSheet> createState() => _AddOrderItemSheetState();
}

class _AddOrderItemSheetState extends ConsumerState<AddOrderItemSheet> {
  final _query = TextEditingController();
  var _loading = false;
  var _saving = false;
  String? _error;
  List<Product> _hits = const [];

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _search(String raw) async {
    final q = raw.trim();
    if (q.isEmpty) {
      setState(() {
        _hits = const [];
        _error = null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final hits = await OrderEditService(Supabase.instance.client).searchCatalog(
        q,
        filter: ProductSearchFilterMode.allItems,
      );
      if (!mounted || _query.text.trim() != q) return;
      setState(() {
        _hits = hits;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _scan() async {
    try {
      final code = await ref.read(barcodeScannerProvider)(context);
      if (!mounted || code == null || code == '-1' || code.trim().isEmpty) {
        return;
      }
      _query.text = code.trim();
      await _search(code);
      final exact = _hits.where((p) => (p.barcode ?? '').trim() == code.trim());
      if (exact.isNotEmpty) await _pick(exact.first);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('تعذّر فتح الماسح: $error'),
        backgroundColor: AppColors.secondary,
      ));
    }
  }

  Future<void> _pick(Product product) async {
    var quantity = 1;
    int? grams;
    if (product.isWeightBased) {
      final pick = await showWeightPickerSheet(
        context,
        product: product,
        title: 'اختر الوزن المطلوب',
        labelFor: WeightOptions.adminQuickPickLabel,
        fastAdminEntry: true,
      );
      if (pick == null) return;
      grams = pick.grams;
    } else {
      final picked = await showDialog<int>(
        context: context,
        builder: (ctx) => _QuantityDialog(product: product),
      );
      if (picked == null) return;
      quantity = picked;
    }
    if (!mounted) return;
    setState(() => _saving = true);
    try {
      await OrderAddItemService(Supabase.instance.client).addItem(
        orderId: widget.orderId,
        productId: product.id,
        quantity: quantity,
        weightInGrams: grams,
      );
      unawaited(logOrderActivity(widget.orderId, [
        OrderActivityEntry(
          actionType: OrderActivityType.itemAdded,
          itemName: product.name,
          details: 'إضافة ${formatItemQty(grams ?? quantity, weighted: grams != null)}'
              ' — ${product.name}',
        ),
      ]));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('تمت إضافة الصنف للطلب ✓'),
        backgroundColor: AppColors.success,
      ));
      setState(() {
        _saving = false;
        _hits = const [];
        _query.clear();
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('$error'),
        backgroundColor: AppColors.secondary,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final bottom = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 12, 16, 16 + bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.82,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'إضافة صنف للطلب',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('add-order-item-search'),
                    controller: _query,
                    autofocus: true,
                    textInputAction: TextInputAction.search,
                    onChanged: _search,
                    decoration: const InputDecoration(
                      hintText: 'ابحث بالاسم أو الباركود...',
                      prefixIcon: Icon(Icons.search_rounded),
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  key: const Key('add-order-item-scan'),
                  tooltip: 'مسح الباركود',
                  onPressed: _saving ? null : _scan,
                  icon: const Icon(Icons.qr_code_scanner_rounded),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (_loading || _saving) const LinearProgressIndicator(),
            if (_error != null)
              Text(_error!, style: TextStyle(color: palette.muted)),
            Expanded(
              child: ListView.builder(
                itemCount: _hits.length,
                itemBuilder: (context, index) {
                  final product = _hits[index];
                  return ListTile(
                    leading: ProductThumb(imageUrl: product.imageUrl, size: 44),
                    title: Text(product.name, maxLines: 2),
                    subtitle: Text(
                      '${AppCurrency.of(product.effectivePrice)}'
                      ' · مخزون ${product.stockQuantity}'
                      '${(product.barcode ?? '').isEmpty ? '' : ' · ${product.barcode}'}',
                    ),
                    trailing: const Icon(Icons.add_circle_outline_rounded),
                    onTap: _saving ? null : () => _pick(product),
                  );
                },
              ),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('تم'),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuantityDialog extends StatefulWidget {
  const _QuantityDialog({required this.product});
  final Product product;

  @override
  State<_QuantityDialog> createState() => _QuantityDialogState();
}

class _QuantityDialogState extends State<_QuantityDialog> {
  var _qty = 1;

  @override
  Widget build(BuildContext context) {
    final product = widget.product;
    return AlertDialog(
      title: Text(product.name),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('المخزون: ${product.stockQuantity}'),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                onPressed: _qty > 1 ? () => setState(() => _qty--) : null,
                icon: const Icon(Icons.remove_circle_outline),
              ),
              Text('$_qty', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
              IconButton(
                onPressed: () => setState(() => _qty++),
                icon: const Icon(Icons.add_circle_outline),
              ),
            ],
          ),
          Text(AppCurrency.of(product.effectivePrice * _qty)),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
        FilledButton(
          key: const Key('add-order-item-confirm'),
          onPressed: () => Navigator.pop(context, _qty),
          child: const Text('إضافة للطلب'),
        ),
      ],
    );
  }
}
