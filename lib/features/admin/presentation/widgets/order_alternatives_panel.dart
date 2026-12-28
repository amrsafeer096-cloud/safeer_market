import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/constants/app_currency.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../../core/widgets/barcode_scan_icon.dart';
import '../../../home/presentation/widgets/product_thumb.dart';
import '../../data/order_action_log_service.dart';
import '../../data/order_alternatives_service.dart';
import '../../domain/entities/admin_order.dart';
import '../../domain/order_item_alternative.dart';
import '../../../orders/presentation/providers/orders_providers.dart';
import '../providers/admin_providers.dart';
import '../providers/order_alternatives_providers.dart';
import '../providers/staff_session_providers.dart';
import 'voice_notification_controls.dart';

/// Pending alternative suggestions for an order — used by customers (app)
/// and by taker/admin (phone orders).
class OrderAlternativesPanel extends ConsumerWidget {
  const OrderAlternativesPanel({
    super.key,
    required this.orderId,
    this.forStaff = false,
    this.staffDecision = false,
    this.customerPhone,
  });

  final String orderId;

  /// When true, copy emphasises calling the customer.
  final bool forStaff;

  /// Order Status: pair the original line under each substitute and allow
  /// the receiver to keep the original item.
  final bool staffDecision;
  final String? customerPhone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pending = ref.watch(pendingOrderAlternativesProvider(orderId));
    return pending.when(
      loading: () => const SizedBox.shrink(),
      error: (_, __) => const SizedBox.shrink(),
      data: (items) {
        if (items.isEmpty) return const SizedBox.shrink();
        final panel = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final alt in items)
              _AlternativeCard(
                alternative: alt,
                forStaff: forStaff,
                staffDecision: staffDecision,
                customerPhone: customerPhone,
              ),
          ],
        );
        if (!staffDecision) return panel;
        return _FocusPendingAlternatives(child: panel);
      },
    );
  }
}

class _AlternativeCard extends ConsumerStatefulWidget {
  const _AlternativeCard({
    required this.alternative,
    required this.forStaff,
    required this.staffDecision,
    this.customerPhone,
  });

  final OrderItemAlternative alternative;
  final bool forStaff;
  final bool staffDecision;
  final String? customerPhone;

  @override
  ConsumerState<_AlternativeCard> createState() => _AlternativeCardState();
}

class _AlternativeCardState extends ConsumerState<_AlternativeCard> {
  String? _busyProductId;
  var _removing = false;
  var _rejecting = false;
  Map<String, num> _substituteStock = const {};

  @override
  void initState() {
    super.initState();
    if (widget.staffDecision) _loadSubstituteStock();
  }

  Future<void> _loadSubstituteStock() async {
    try {
      final stock =
          await ref.read(orderAlternativesServiceProvider).stockForProducts(
                widget.alternative.suggestedProducts.map((p) => p.productId),
              );
      if (mounted) setState(() => _substituteStock = stock);
    } catch (_) {}
  }

  Future<void> _select(AlternativeProduct product) async {
    if (_busyProductId != null || _removing || _rejecting) return;
    setState(() => _busyProductId = product.productId);
    try {
      OrderVoiceSelfActions.mark(widget.alternative.orderId);
      await ref.read(orderAlternativesServiceProvider).selectAlternative(
            alternativeId: widget.alternative.id,
            productId: product.productId,
          );
      _refresh();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('تم استبدال المنتج بالبديل المختار'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } on OrderAlternativesFailure catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(error.message),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busyProductId = null);
    }
  }

  Future<void> _reject() async {
    if (_busyProductId != null || _removing || _rejecting) return;
    setState(() => _rejecting = true);
    try {
      OrderVoiceSelfActions.mark(widget.alternative.orderId);
      await ref.read(orderAlternativesServiceProvider).rejectAlternative(
            alternativeId: widget.alternative.id,
          );
      final items =
          ref.read(adminOrderItemsProvider(widget.alternative.orderId)).valueOrNull;
      AdminOrderItem? original;
      if (items != null) {
        for (final item in items) {
          if (item.id == widget.alternative.originalOrderItemId) {
            original = item;
            break;
          }
        }
      }
      final staff = ref.read(staffSessionProvider);
      try {
        await logOrderAction(
          Supabase.instance.client,
          orderId: widget.alternative.orderId,
          actionType: OrderActionType.rejectSubstitute,
          staff: staff,
          previousValue: widget.alternative.originalOrderItemId,
          newValue: original?.productName ??
              widget.alternative.originalProductName,
        );
      } catch (_) {}
      ref.read(originalItemRequiredProvider.notifier).update(
            (state) => {
              ...state,
              widget.alternative.originalOrderItemId: DateTime.now(),
            },
          );
      _refresh();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'تم رفض البديل والإبقاء على الصنف الأصلي وإبلاغ المحضر ✓',
            ),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } on OrderAlternativesFailure catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(error.message),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _rejecting = false);
    }
  }

  Future<void> _remove() async {
    if (_busyProductId != null || _removing || _rejecting) return;
    setState(() => _removing = true);
    try {
      await ref
          .read(orderAlternativesServiceProvider)
          .removeOriginalItem(alternativeId: widget.alternative.id);
      OrderVoiceSelfActions.mark(widget.alternative.orderId);
      _refresh();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('تم حذف المنتج من الطلب'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } on OrderAlternativesFailure catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(error.message),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _removing = false);
    }
  }

  void _refresh() {
    final orderId = widget.alternative.orderId;
    ref.invalidate(orderAlternativesProvider(orderId));
    ref.invalidate(pendingOrderAlternativesProvider(orderId));
    ref.invalidate(pendingAlternativeOrderIdsProvider);
    ref.invalidate(adminOrderItemsProvider(orderId));
    ref.invalidate(customerOrderItemsProvider(orderId));
    ref.invalidate(myOrdersProvider);
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final alt = widget.alternative;
    final phone = widget.customerPhone?.trim();

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.deepOrange.withValues(alpha: 0.08),
        border: Border.all(color: Colors.deepOrange.withValues(alpha: 0.45)),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.swap_horiz_rounded,
                  color: Colors.deepOrange, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.forStaff
                      ? 'بدائل بانتظار قرار العميل'
                      : 'منتج غير متوفر — اختر بديلاً',
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 14,
                    color: Colors.deepOrange,
                  ),
                ),
              ),
            ],
          ),
          if (widget.forStaff) ...[
            const SizedBox(height: 6),
            Text(
              phone != null && phone.isNotEmpty
                  ? 'اتصل بالعميل ($phone) واختر البديل نيابة عنه'
                  : 'اتصل بالعميل واختر البديل نيابة عنه',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: palette.muted,
              ),
            ),
          ],
          const SizedBox(height: 10),
          if (widget.staffDecision)
            const Padding(
              padding: EdgeInsets.only(bottom: 6),
              child: Text(
                'البديل المقترح',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 12,
                  color: Colors.deepOrange,
                ),
              ),
            ),
          for (final product in alt.suggestedProducts)
            _SuggestionTile(
              product: product,
              stock: _substituteStock[product.productId],
              busy: _busyProductId == product.productId,
              enabled: _busyProductId == null && !_removing && !_rejecting,
              onSelect: () => _select(product),
            ),
          if (widget.staffDecision) ...[
            const SizedBox(height: 4),
            _OriginalRequestedCard(
              orderId: alt.orderId,
              orderItemId: alt.originalOrderItemId,
              fallbackName: alt.originalProductName,
            ),
          ],
          const SizedBox(height: 6),
          if (widget.staffDecision)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                Tooltip(
                  message: 'رفض البديل والإبقاء على الصنف المطلوب',
                  child: FilledButton.icon(
                    onPressed: _busyProductId != null || _removing || _rejecting
                        ? null
                        : _reject,
                    icon: _rejecting
                        ? const SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.undo_rounded, size: 18),
                    label: const Text('الإصرار على الصنف الأصلي'),
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                    ),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _busyProductId != null || _removing || _rejecting
                      ? null
                      : _remove,
                  icon: _removing
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.delete_outline, size: 18),
                  label: const Text('حذف المنتج من الطلب'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.red,
                    side: const BorderSide(color: Colors.red),
                  ),
                ),
              ],
            )
          else
            OutlinedButton.icon(
              onPressed: _busyProductId != null || _removing ? null : _remove,
              icon: _removing
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.delete_outline, size: 18),
              label: const Text('حذف المنتج من الطلب'),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.red,
                side: const BorderSide(color: Colors.red),
              ),
            ),
        ],
      ),
    );
  }
}

class _FocusPendingAlternatives extends ConsumerStatefulWidget {
  const _FocusPendingAlternatives({required this.child});

  final Widget child;

  @override
  ConsumerState<_FocusPendingAlternatives> createState() =>
      _FocusPendingAlternativesState();
}

class _FocusPendingAlternativesState
    extends ConsumerState<_FocusPendingAlternatives> {
  final _anchor = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final focus = ref.watch(focusPendingAlternativesProvider);
    if (focus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = _anchor.currentContext;
        if (target == null || !mounted) return;
        Scrollable.ensureVisible(
          target,
          alignment: 0.02,
          duration: const Duration(milliseconds: 280),
        );
        ref.read(focusPendingAlternativesProvider.notifier).state = false;
      });
    }
    return KeyedSubtree(key: _anchor, child: widget.child);
  }
}

class _OriginalRequestedCard extends ConsumerWidget {
  const _OriginalRequestedCard({
    required this.orderId,
    required this.orderItemId,
    this.fallbackName,
  });

  final String orderId;
  final String orderItemId;
  final String? fallbackName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final items = ref.watch(adminOrderItemsProvider(orderId)).valueOrNull;
    AdminOrderItem? item;
    if (items != null) {
      for (final row in items) {
        if (row.id == orderItemId) {
          item = row;
          break;
        }
      }
    }
    final stock = item?.stockQuantity;
    final stockText = item?.stockLabel;
    final inStock = stock != null && stock > 0;
    final name = item?.productName ?? fallbackName ?? 'الصنف الأصلي';

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.primary.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'الصنف الأصلي المطلوب',
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 12,
              color: AppColors.primary,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ProductThumb(imageUrl: item?.imageUrl, size: 52, iconSize: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                      ),
                    ),
                    if (item != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        item.quantityLabel,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 12,
                          color: palette.muted,
                        ),
                      ),
                      Text(
                        AppCurrency.of(item.price),
                        style: TextStyle(
                          color: palette.accent,
                          fontWeight: FontWeight.w800,
                          fontSize: 12,
                        ),
                      ),
                      if (item.hasOffer && item.listPrice != null)
                        Text(
                          AppCurrency.of(item.listPrice!),
                          style: TextStyle(
                            fontSize: 11,
                            color: palette.muted,
                            decoration: TextDecoration.lineThrough,
                          ),
                        ),
                      if (item.barcode != null && item.barcode!.isNotEmpty)
                        Text(
                          item.barcode!,
                          textDirection: TextDirection.ltr,
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11,
                            color: palette.muted,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              if (stockText != null)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  decoration: BoxDecoration(
                    color: (inStock ? AppColors.success : Colors.red)
                        .withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'المخزون: $stockText',
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 13,
                      color: inStock ? AppColors.success : Colors.red,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SuggestionTile extends StatelessWidget {
  const _SuggestionTile({
    required this.product,
    required this.busy,
    required this.enabled,
    required this.onSelect,
    this.stock,
  });

  final AlternativeProduct product;
  final num? stock;
  final bool busy;
  final bool enabled;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return InkWell(
      onTap: enabled ? onSelect : null,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: palette.card,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: palette.border),
        ),
        child: Row(
          children: [
            ProductThumb(
                imageUrl: product.imageUrl, size: 44, iconSize: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    product.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontWeight: FontWeight.w800, fontSize: 13),
                  ),
                  if (product.barcode != null && product.barcode!.isNotEmpty)
                    Row(
                      children: [
                        BarcodeIcon(size: 12, color: palette.muted),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            product.barcode!,
                            textDirection: TextDirection.ltr,
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 11,
                              color: palette.muted,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  Text(
                    AppCurrency.of(product.price),
                    style: TextStyle(
                      color: palette.accent,
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                  if (stock != null)
                    Text(
                      'المخزون: ${stock == stock!.roundToDouble() ? stock!.round() : stock}',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 11,
                        color: stock! > 0 ? AppColors.success : Colors.red,
                      ),
                    ),
                ],
              ),
            ),
            if (busy)
              const SizedBox.square(
                dimension: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              FilledButton(
                onPressed: enabled ? onSelect : null,
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.secondary,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text(
                  'اختيار',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
