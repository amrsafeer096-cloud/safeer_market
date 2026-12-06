import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../../core/constants/app_currency.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../cart/domain/weight_options.dart';
import '../../../orders/domain/order_editability.dart';
import '../../../orders/presentation/widgets/edit_order_sheet.dart';
import '../../domain/admin_permissions.dart';
import '../../domain/phone_order.dart';
import '../providers/admin_providers.dart';
import '../providers/phone_order_providers.dart';
import '../providers/staff_session_providers.dart';
import '../providers/system_admin_providers.dart';
import 'draggable_product_image.dart';
import 'fujitsu_customer_code_badge.dart';
import 'phone_order_today_panel.dart';

/// Full read-only snapshot of a same-day order inside «تلقي الطلبات».
class PhoneOrderReadOnlyView extends ConsumerWidget {
  const PhoneOrderReadOnlyView({super.key});

  static String paymentLabel(PhoneOrderPayment method) => switch (method) {
        PhoneOrderPayment.cash => 'كاش',
        PhoneOrderPayment.visaOnDelivery => 'فيزا',
        PhoneOrderPayment.instaPay => 'إنستا باي',
      };

  static String statusLabel(String? raw) {
    final s = (raw ?? '').toLowerCase().trim();
    return switch (s) {
      'pending' || 'new' => 'جديد',
      'preparing' || 'prep' => 'قيد التحضير',
      'ready' || 'ready_for_delivery' => 'جاهز',
      'out_for_delivery' || 'delivering' => 'خرج للتوصيل',
      'delivered' || 'completed' => 'تم التسليم',
      'cancelled' || 'canceled' => 'ملغي',
      _ => (raw?.trim().isNotEmpty ?? false) ? raw!.trim() : '—',
    };
  }

  bool _canShowEditButton(WidgetRef ref, PhoneOrderState state) {
    final orderId = state.sourceOrderId?.trim();
    if (orderId == null || orderId.isEmpty) return false;
    final staff = ref.watch(staffSessionProvider);
    final blockedStaffRole =
        staff?.isPreparer == true || staff?.isDriver == true;
    if (blockedStaffRole) return false;
    final hasEditPermission = ref.watch(isRealAdminProvider) ||
        staff?.isAdmin == true ||
        staff?.isTaker == true ||
        ref.watch(adminCanProvider(AdminPermission.editOrders));
    if (!hasEditPermission) return false;
    return orderAllowsLiveEdit(
      status: state.sourceOrderStatus ?? '',
      prepCompletedAt: state.sourcePrepCompletedAt,
    );
  }

  Future<void> _openEditOrder(
    BuildContext context,
    WidgetRef ref,
    PhoneOrderState state,
  ) async {
    final orderId = state.sourceOrderId?.trim();
    if (orderId == null || orderId.isEmpty) return;
    final staff = ref.read(staffSessionProvider);
    final startedBy = staff?.isAdmin == true || ref.read(isRealAdminProvider)
        ? 'admin'
        : 'taker';
    final saved = await showEditOrderSheet(
      context,
      orderId: orderId,
      startedBy: startedBy,
      deliveryFee: state.deliveryFee,
      allowPaymentChange: true,
    );
    ref.invalidate(adminOrderItemsProvider(orderId));
    ref.invalidate(takerTodayOrdersProvider);
    if (!saved || !context.mounted) return;

    try {
      final detail = await ref
          .read(phoneOrdersRepositoryProvider)
          .fetchCustomerPastOrderDetail(orderId);
      if (!context.mounted) return;
      ref
          .read(phoneOrderControllerProvider.notifier)
          .refreshReadOnlyFromDetail(detail);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(
          backgroundColor: AppColors.success,
          content: Text('تم حفظ تعديلات الطلب'),
        ));
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          backgroundColor: AppColors.secondary,
          content: Text('تم الحفظ، لكن تعذر تحديث العرض: $error'),
        ));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final state = ref.watch(phoneOrderControllerProvider);
    if (!state.isReadOnly) return const SizedBox.shrink();

    final customer = state.customer;
    final timeFmt = DateFormat('hh:mm a');
    final created = state.sourceOrderCreatedAt;
    final orderNo = state.sourceOrderNumber?.trim();
    final address = customer?.address?.trim();
    final note = state.sourceAdminNote?.trim();
    final showEdit = _canShowEditButton(ref, state);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: palette.accent.withValues(alpha: 0.1),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              children: [
                Icon(Icons.visibility_rounded,
                    size: 18, color: palette.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'عرض طلب سابق اليوم (للقراءة فقط)'
                    '${orderNo == null || orderNo.isEmpty ? '' : ' — #$orderNo'}'
                    '${created == null ? '' : ' • ${timeFmt.format(created)}'}',
                    key: const Key('phone-order-readonly-banner'),
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 13,
                      color: palette.accent,
                    ),
                  ),
                ),
                if (showEdit) ...[
                  const SizedBox(width: 4),
                  FilledButton.icon(
                    key: const Key('phone-order-readonly-edit'),
                    onPressed: () => _openEditOrder(context, ref, state),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF00897B),
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    label: const Text(
                      'تعديل الطلب',
                      style: TextStyle(fontWeight: FontWeight.w900),
                    ),
                  ),
                ],
                TextButton(
                  key: const Key('phone-order-readonly-close'),
                  onPressed: () {
                    ref
                        .read(phoneOrderControllerProvider.notifier)
                        .dismissReadOnlyTab(state.id);
                  },
                  child: const Text(
                    'إغلاق العرض',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 16),
            children: [
              if (customer != null) ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        customer.fullName?.trim().isNotEmpty == true
                            ? customer.fullName!.trim()
                            : 'عميل بدون اسم',
                        style: const TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 16,
                        ),
                      ),
                    ),
                    if (customer.hasFujitsuCustomerCode)
                      FujitsuCustomerCodeBadge(
                        customer: customer,
                        compact: true,
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  [
                    for (final p in customer.phoneSlots)
                      if ((p ?? '').trim().isNotEmpty) p!.trim(),
                  ].join('  •  '),
                  textDirection: TextDirection.ltr,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: palette.muted,
                  ),
                ),
                if (address != null && address.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    address,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    _InfoChip(
                      label: 'الدفع',
                      value: paymentLabel(state.paymentMethod),
                    ),
                    _InfoChip(
                      label: 'الحالة',
                      value: statusLabel(state.sourceOrderStatus),
                    ),
                    if (orderNo != null && orderNo.isNotEmpty)
                      _InfoChip(label: 'رقم الطلب', value: orderNo),
                  ],
                ),
                if (note != null && note.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    'ملاحظة: $note',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: palette.muted,
                    ),
                  ),
                ],
                const Divider(height: 22),
              ],
              Text(
                'الأصناف (${state.lines.length})',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  color: palette.accent,
                ),
              ),
              const SizedBox(height: 8),
              for (final line in state.lines)
                _ReadOnlyLine(line: line),
              const Divider(height: 22),
              _kv('عدد المنتجات', '${state.itemCount}'),
              _kv('قيمة الأصناف', AppCurrency.of(state.itemsTotal)),
              _kv('رسوم التوصيل', AppCurrency.of(state.deliveryFee)),
              _kv('الإجمالي', AppCurrency.of(state.total), strong: true),
              _kv('طريقة الدفع', paymentLabel(state.paymentMethod),
                  strong: true),
            ],
          ),
        ),
      ],
    );
  }

  static Widget _kv(String label, String value, {bool strong = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontWeight: strong ? FontWeight.w900 : FontWeight.w600,
              ),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontWeight: strong ? FontWeight.w900 : FontWeight.w800,
              fontSize: strong ? 15 : 13.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoChip extends StatelessWidget {
  const _InfoChip({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: palette.border),
      ),
      child: Text(
        '$label: $value',
        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12),
      ),
    );
  }
}

class _ReadOnlyLine extends StatelessWidget {
  const _ReadOnlyLine({required this.line});

  final PhoneOrderLine line;

  Future<void> _copyBarcode(BuildContext context, String barcode) async {
    await Clipboard.setData(ClipboardData(text: barcode));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(
        duration: Duration(seconds: 2),
        content: Text('تم نسخ الباركود'),
      ));
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final product = line.product;
    final barcode = product.barcode?.trim();
    final hasBarcode = barcode != null && barcode.isNotEmpty;
    final weightLabel = line.weightInGrams == null
        ? null
        : WeightOptions.compactLabel(line.weightInGrams!);
    final qtyLabel =
        weightLabel != null ? weightLabel : '× ${line.quantity}';
    final imageUrl = product.hasValidImageUrl ? product.imageUrl : null;
    final notes = line.trimmedNotes;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox.square(
            dimension: 52,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: ColoredBox(
                color: Colors.white,
                child: DraggableProductImage(
                  imageUrl: imageUrl,
                  iconSize: 22,
                  fit: BoxFit.contain,
                  padding: const EdgeInsets.all(3),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  product.name,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 2),
                Text(
                  '$qtyLabel  •  ${AppCurrency.of(line.total)}',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: palette.muted,
                    fontSize: 12.5,
                  ),
                ),
                if (notes != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    notes,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: palette.muted,
                    ),
                  ),
                ],
                if (hasBarcode) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          barcode,
                          key: Key('readonly-barcode-${product.id}'),
                          textDirection: TextDirection.ltr,
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 12.5,
                            letterSpacing: 0.2,
                          ),
                        ),
                      ),
                      IconButton(
                        key: Key('readonly-copy-barcode-${product.id}'),
                        tooltip: 'نسخ الباركود',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                        onPressed: () => _copyBarcode(context, barcode),
                        icon: Icon(Icons.copy,
                            size: 16, color: palette.accent),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
