import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/backend/hub_backend.dart';

import '../../../../core/constants/app_currency.dart';
import '../../../../core/network/supabase_providers.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../../core/utils/whatsapp_launcher.dart';
import '../../../../core/widgets/barcode_scan_icon.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../driver/presentation/screens/order_map_screen.dart';
import '../../../orders/domain/delivery_instructions.dart';
import '../../../orders/presentation/widgets/delivery_instruction_chips.dart';
import '../../../home/presentation/widgets/product_thumb.dart';
import '../../../orders/presentation/widgets/cancel_order_dialog.dart';
import '../../domain/entities/admin_order.dart';
import '../../domain/entities/order_status.dart';
import '../../domain/order_prep_timer.dart';
import '../providers/admin_providers.dart';
import 'admin_status_chip.dart';
import 'order_status_widgets.dart';
import 'admin_transfer_receipt_dialog.dart';
import 'order_source_badge.dart';

/// Edit / clear `orders.admin_note` («ملحوظة للأوردر»).
Future<String?> showOrderAdminNoteDialog(
  BuildContext context, {
  required String orderId,
  String? initialNote,
}) {
  final controller = TextEditingController(text: initialNote ?? '');
  return showDialog<String?>(
    context: context,
    builder: (ctx) {
      final palette = ctx.palette;
      return AlertDialog(
        key: const Key('order-admin-note-dialog'),
        backgroundColor: palette.card,
        title: const Text(
          'ملحوظة للأوردر',
          style: TextStyle(fontWeight: FontWeight.w900),
        ),
        content: TextField(
          key: const Key('order-admin-note-field'),
          controller: controller,
          maxLines: 4,
          minLines: 2,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'مثال: التوصيل الساعة 9:00 — عدم التأخير عن 6 مساءً',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            key: const Key('order-admin-note-clear'),
            onPressed: () => Navigator.pop(ctx, ''),
            child: const Text('مسح'),
          ),
          TextButton(
            key: const Key('order-admin-note-cancel'),
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('order-admin-note-save'),
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text(
              'حفظ',
              style: TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
        ],
      );
    },
  ).whenComplete(controller.dispose);
}

Future<void> saveOrderAdminNote(
  WidgetRef ref,
  BuildContext context, {
  required String orderId,
  required String? note,
}) async {
  final trimmed = note?.trim();
  try {
    await updateOrderRow(ref.read(supabaseClientProvider), orderId, <String, dynamic>{
      'admin_note': (trimmed == null || trimmed.isEmpty) ? null : trimmed,
    });
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(
          (trimmed == null || trimmed.isEmpty)
              ? 'تم مسح ملحوظة الأوردر'
              : 'تم حفظ ملحوظة الأوردر',
        ),
      ));
  } catch (e) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      backgroundColor: AppColors.secondary,
      content: Text('تعذر حفظ الملحوظة: $e'),
    ));
  }
}

Widget orderAdminNoteBanner(String note, {bool compact = false}) {
  return Container(
    key: const Key('order-admin-note-banner'),
    width: double.infinity,
    margin: EdgeInsets.only(top: compact ? 6 : 10),
    padding: EdgeInsets.symmetric(
      horizontal: compact ? 8 : 12,
      vertical: compact ? 7 : 10,
    ),
    decoration: BoxDecoration(
      color: Colors.amber.shade50,
      borderRadius: BorderRadius.circular(compact ? 8 : 12),
      border: Border.all(color: Colors.orange.shade600, width: 1.3),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          Icons.sticky_note_2_rounded,
          size: compact ? 16 : 18,
          color: Colors.orange.shade800,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            'ملحوظة: $note',
            style: TextStyle(
              fontSize: compact ? 12.5 : 14,
              fontWeight: FontWeight.w900,
              color: Colors.orange.shade900,
              height: 1.3,
            ),
          ),
        ),
      ],
    ),
  );
}

// ------------------------------------------------------------ order fields

double? orderCoordinate(Object? value) => switch (value) {
      final num number => number.toDouble(),
      final String text => double.tryParse(text),
      _ => null,
    };

/// The order's saved Google Maps pin link, if any.
Uri? orderMapPinUri(Map<String, dynamic> order) =>
    savedMapPinUri(order['delivery_map_url']);

/// Whether the order was placed with a GPS pin (or a saved map link). Legacy
/// imported customers only have a written building / apartment address, and
/// get no «التوجه عبر الخريطة» button.
bool orderHasMapPin(Map<String, dynamic> order) =>
    hasValidDeliveryCoordinates(
      orderCoordinate(order['delivery_latitude']),
      orderCoordinate(order['delivery_longitude']),
    ) ||
    orderMapPinUri(order) != null;

String? orderReceiptUrl(Map<String, dynamic> order) {
  final raw = order['receipt_url'] ?? order['receiptUrl'];
  final text = raw?.toString().trim();
  if (text == null || text.isEmpty) return null;
  return text;
}

String? _text(Object? value) {
  final text = value?.toString().trim();
  return text == null || text.isEmpty ? null : text;
}

/// Google Maps directions to the order's delivery pin, else its saved map
/// link. Does nothing for orders without either ([orderHasMapPin]); the
/// coordinates arrive as numbers or text.
Future<void> navigateToOrder(
  BuildContext context,
  WidgetRef ref,
  Map<String, dynamic> order,
) async {
  if (!orderHasMapPin(order)) return;
  await openCustomerInGoogleMaps(
    context,
    ref,
    latitude: orderCoordinate(order['delivery_latitude']),
    longitude: orderCoordinate(order['delivery_longitude']),
    mapPinUri: orderMapPinUri(order),
  );
}

/// «كاش عند الاستلام» / «فيزا عند الاستلام» / «فيزا أونلاين» / «إنستا باي».

String orderPaymentLabel(String? method) => switch (method) {
      'paid_in_store' => 'مدفوع في المحل',
      'cash' || 'cash_on_delivery' => 'كاش عند الاستلام',
      'visa_on_delivery' => 'فيزا عند الاستلام',
      'card' || 'visa' => 'فيزا أونلاين',
      'instapay' => 'إنستا باي',
      _ => paymentMethodLabel(method),
    };

/// «مدفوع» / «غير مدفوع»… for orders.payment_status.
String orderPaymentStatusLabel(String status) => switch (status) {
      'paid' => 'مدفوع',
      'unpaid' => 'غير مدفوع',
      'pending' => 'قيد الانتظار',
      'pending_verification' => 'بانتظار التحقق',
      'failed' => 'فشل الدفع',
      _ => status,
    };

// ----------------------------------------------------------------- badges

class PaymentMethodBadge extends StatelessWidget {
  const PaymentMethodBadge({super.key, required this.method});

  final String method;

  @override
  Widget build(BuildContext context) {
    final isCredit = method == 'visa' || method == 'card';
    final isInstaPay = method == 'instapay';
    final isPaidInStore = method == 'paid_in_store';
    final color = isCredit
        ? AppColors.success
        : isInstaPay
            ? const Color(0xFF5A2D82)
            : isPaidInStore
                ? const Color(0xFF00695C)
                : method == 'visa_on_delivery'
                    ? Colors.indigo
                    : Colors.blueGrey;
    return Container(
      key: Key('payment-method-$method'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        orderPaymentLabel(method),
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w800,
          color: color,
        ),
      ),
    );
  }
}

class DashboardStatusBadge extends StatelessWidget {
  const DashboardStatusBadge({super.key, required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    // The live stream and the staff screens mix snake_case and camelCase.
    final normalized = OrderStatus.normalize(status);
    final (Color c, String l) = switch (normalized) {
      'pending' => (Colors.blue, l10n.statusNew),
      'preparing' => (Colors.orange, l10n.adminStatusPreparingShort),
      'ready_for_delivery' => (
          Colors.purple,
          l10n.adminStatusReadyForDriverShort
        ),
      'out_for_delivery' => (Colors.blueAccent, l10n.orderStatusOutForDelivery),
      'delivered' => (AppColors.success, l10n.adminStatusCompletedShort),
      'cancelled' => (Colors.red, l10n.orderStatusCancelled),
      _ => (Colors.grey, l10n.adminStatusUnknown),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(l, style: TextStyle(color: c, fontWeight: FontWeight.bold)),
    );
  }
}

// ----------------------------------------------------------------- panels

/// A titled card, for the products and actions panels.
class OrderPanel extends StatelessWidget {
  const OrderPanel({
    super.key,
    required this.title,
    required this.child,
    this.icon,
  });

  final String title;
  final IconData? icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: palette.surface,
        border: Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 20, color: palette.accent),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w900,
                    color: palette.accent,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          child,
        ],
      ),
    );
  }
}

/// A read-only product line of an order.
class OrderProductTile extends StatelessWidget {
  const OrderProductTile({super.key, required this.item});

  final AdminOrderItem item;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final barcode = item.barcode?.trim();
    final prepared = item.isPrepared;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: prepared
            ? (palette.isDark
                ? Colors.green.withValues(alpha: 0.12)
                : Colors.green.shade50)
            : null,
        border: Border.all(
          color: prepared ? Colors.green : palette.border,
          width: prepared ? 1.5 : 1,
        ),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            prepared
                ? Icons.check_circle_rounded
                : Icons.radio_button_unchecked_rounded,
            size: 22,
            color: prepared ? Colors.green : palette.muted,
          ),
          const SizedBox(width: 8),
          ProductThumb(
            imageUrl: item.imageUrl,
            size: 46,
            iconSize: 20,
            openLightboxOnTap: true,
            productName: item.productName,
            barcode: item.barcode,
            heroTag: 'prep-thumb-${item.id}',
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        item.productName,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          decoration:
                              prepared ? TextDecoration.lineThrough : null,
                          color: prepared ? palette.muted : palette.onSurface,
                        ),
                      ),
                    ),
                    if (item.hasOffer) ...[
                      const SizedBox(width: 6),
                      Container(
                        key: Key('order-item-offer-${item.id}'),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.red.shade50,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: Colors.red.shade300),
                        ),
                        child: Text(
                          'عرض',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w900,
                            color: Colors.red.shade800,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                if (item.isWeighted)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      item.quantityLabel,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: palette.accent,
                      ),
                    ),
                  ),
                if (item.trimmedNotes case final note?)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 5),
                      decoration: BoxDecoration(
                        color: Colors.amber.shade100,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.amber.shade700),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.comment_rounded,
                              size: 15, color: Colors.amber.shade900),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              note,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: Colors.amber.shade900,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (barcode != null && barcode.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: InkWell(
                      onTap: () {
                        Clipboard.setData(ClipboardData(text: barcode));
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('تم نسخ الباركود'),
                            behavior: SnackBarBehavior.floating,
                            duration: Duration(seconds: 1),
                          ),
                        );
                      },
                      borderRadius: BorderRadius.circular(6),
                      child: Row(
                        children: [
                          BarcodeIcon(size: 14, color: palette.muted),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              barcode,
                              textDirection: TextDirection.ltr,
                              style: TextStyle(
                                fontSize: 11,
                                fontFamily: 'monospace',
                                fontWeight: FontWeight.w700,
                                color: palette.muted,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(Icons.copy_rounded,
                              size: 12, color: palette.muted),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    if (item.displayListPrice case final list?) ...[
                      Text(
                        AppCurrency.of(list),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.grey.shade600,
                          decoration: TextDecoration.lineThrough,
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    Text(
                      AppCurrency.of(item.displaySoldPrice),
                      style: TextStyle(
                        color: palette.accent,
                        fontSize: 13,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: palette.card,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              item.quantityLabel,
              style:
                  const TextStyle(fontWeight: FontWeight.w900, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}

/// Every product of an order, read-only.
class OrderProductsList extends ConsumerWidget {
  const OrderProductsList({super.key, required this.orderId});

  final String orderId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final items = ref.watch(adminOrderItemsProvider(orderId));
    return items.when(
      loading: () => const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: CircularProgressIndicator(),
        ),
      ),
      error: (e, _) => Text(l10n.failedToLoadProducts),
      data: (items) => items.isEmpty
          ? Text(l10n.adminNoItemsInOrder)
          : Column(children: [
              for (final item in items) OrderProductTile(item: item),
            ]),
    );
  }
}

// -------------------------------------------------------------- info card

/// The complete order details: customer, address, amounts, staff and
/// payment.
///
/// When [compact] is true (desktop middle column), fields stack into a
/// dense scannable block with thin dividers — about half the usual height.
class OrderInfoCard extends ConsumerWidget {
  const OrderInfoCard({
    super.key,
    required this.order,
    this.customerName,
    this.customerPhone,
    this.compact = false,
    this.hideTotal = false,
  });

  final Map<String, dynamic> order;
  final String? customerName;
  final String? customerPhone;
  final bool compact;

  /// Preparer before «بدء التجهيز»: total and points (which leak it) hidden.
  final bool hideTotal;

  Future<void> _call(BuildContext context, String phone) async {
    final uri =
        Uri(scheme: 'tel', path: phone.replaceAll(RegExp(r'[^\d+]'), ''));
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    } else if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(AppLocalizations.of(context)!.adminCallFailed)));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final palette = context.palette;

    final id = '${order['id']}';
    final daily = order['daily_order_number'];
    final shortId = daily != null && '$daily'.trim().isNotEmpty
        ? '$daily'
        : (id.length > 6 ? id.substring(0, 6) : id);
    final status = '${order['status'] ?? ''}';
    final rawPhone = _text(customerPhone);
    final name = _text(customerName) ?? l10n.adminNoName;
    final address = order['address_details'] ??
        order['addressDetails'] ??
        l10n.adminAddressNotSet;
    final fee = _toDouble(order['delivery_fee']);
    final total = _toDouble(order['total_amount']);
    final totalLabel =
        hideTotal ? 'مخفي حتى بدء التجهيز' : AppCurrency.of(total);
    final totalColor = hideTotal ? palette.muted : palette.accent;
    final pointsRedeemed = hideTotal
        ? 0
        : switch (order['points_redeemed']) {
            final num n => n.toInt(),
            final String t => int.tryParse(t) ?? 0,
            _ => 0,
          };
    final pointsDiscount =
        hideTotal ? 0.0 : _toDouble(order['points_discount']);
    final pointsEarned = hideTotal
        ? 0
        : switch (order['points_earned']) {
            final num n => n.toInt(),
            final String t => int.tryParse(t) ?? 0,
            _ => 0,
          };
    final created = DateTime.tryParse('${order['created_at'] ?? ''}')?.toLocal();
    final prepCompletedLabel = adminClockTime(order['prep_completed_at']);
    final pickedUpLabel = adminClockTime(order['picked_up_at']);
    final orderSource = _text(order['order_source']);
    final isPhoneOrder = orderSource == 'phone';
    final isExternalOrder = orderSource == 'external';
    final receiver = _text(order['taker_name']) ??
        (isExternalOrder
            ? 'أوردر خارجي'
            : (isPhoneOrder ? null : 'التطبيق'));
    final method = _text(order['payment_method']);
    final paymentStatus = _text(order['payment_status']);
    final receiptUrl = orderReceiptUrl(order);
    final cancelled = OrderStatus.normalize(status) == 'cancelled';
    final reason = order['cancellation_reason']?.toString().trim();
    final adminNote = _text(order['admin_note']);
    final deliveryInstructions =
        DeliveryInstructions.parse(order['delivery_instructions']);

    Future<void> editAdminNote() async {
      final result = await showOrderAdminNoteDialog(
        context,
        orderId: id,
        initialNote: adminNote,
      );
      if (result == null || !context.mounted) return;
      await saveOrderAdminNote(
        ref,
        context,
        orderId: id,
        note: result,
      );
    }

    Widget noteActionButton({bool compactBtn = false}) => IconButton(
          key: const Key('order-admin-note-button'),
          tooltip: adminNote == null ? 'إضافة ملحوظة' : 'تعديل الملحوظة',
          onPressed: editAdminNote,
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: BoxConstraints(
            minWidth: compactBtn ? 32 : 36,
            minHeight: compactBtn ? 32 : 36,
          ),
          icon: Icon(
            adminNote == null
                ? Icons.sticky_note_2_outlined
                : Icons.sticky_note_2_rounded,
            size: compactBtn ? 18 : 20,
            color: Colors.orange.shade800,
          ),
        );

    Widget cell({
      required IconData icon,
      required String label,
      required Widget value,
      Color? iconColor,
    }) =>
        _InfoCell(
          icon: icon,
          iconColor: iconColor ?? palette.accent,
          label: label,
          value: value,
        );

    Widget boldText(String text, {Key? key}) => Text(
          text,
          key: key,
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
        );

    Widget staffText(String? value) => boldText(value ?? '—');

    return LayoutBuilder(builder: (context, outerConstraints) {
      final narrow = outerConstraints.maxWidth < 600;
      final useCompact = compact || narrow;
      final denseDesktop = compact && !narrow;
      return Container(
      key: const Key('order-info-card'),
      padding: EdgeInsets.all(
          denseDesktop ? 0 : (useCompact ? 12 : 16)),
      decoration: BoxDecoration(
        color: palette.surface,
        border: denseDesktop
            ? null
            : Border.all(color: palette.border),
        borderRadius: BorderRadius.circular(compact ? 12 : 16),
      ),
      child: LayoutBuilder(builder: (context, constraints) {
        const gap = 16.0;
        final isMobile = constraints.maxWidth < 600;
        final columns = constraints.maxWidth >= 860
            ? 4
            : constraints.maxWidth >= 600
                ? 3
                : constraints.maxWidth >= 360
                    ? 2
                    : 1;
        final cellWidth =
            (constraints.maxWidth - gap * (columns - 1)) / columns;

        Widget sized(Widget child, {int span = 1}) => SizedBox(
              width: cellWidth * span + gap * (span - 1),
              child: child,
            );

        final header = Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              daily != null && '$daily'.trim().isNotEmpty
                  ? 'طلب #$shortId'
                  : '#$shortId',
              style: TextStyle(
                fontSize: compact ? 14 : (isMobile ? 18 : 20),
                fontWeight: FontWeight.w900,
              ),
            ),
            DashboardStatusBadge(status: status),
            OrderSourceBadge(orderSource: orderSource, compact: compact),
            OrderCustomerCode(order: order, compact: compact),
          ],
        );
        final durationLabel = orderClosedAt(order) != null
            ? 'مدة تنفيذ الطلب'
            : 'الوقت المنقضي حتى الآن';
        final durationValue = OrderDurationText(
          order: order,
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: compact && !isMobile ? 12.5 : 15,
          ),
        );

        final phoneValue = Row(
          children: [
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    rawPhone ?? l10n.adminNoPhoneNumber,
                    key: const Key('order-customer-phone'),
                    textDirection: TextDirection.ltr,
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: compact ? 12.5 : 15,
                    ),
                  ),
                ),
              ),
            ),
            if (rawPhone != null) ...[
              WhatsAppIconButton(
                key: const Key('order-customer-whatsapp'),
                size: compact ? 16 : 18,
                onPressed: () => openWhatsAppChat(context, rawPhone),
              ),
              InkWell(
                onTap: () => _call(context, rawPhone),
                borderRadius: BorderRadius.circular(20),
                child: Padding(
                  padding: EdgeInsets.all(compact ? 2 : 4),
                  child: Icon(Icons.call,
                      size: compact ? 16 : 20, color: AppColors.success),
                ),
              ),
            ],
          ],
        );

        final paymentValue = Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (method == null)
              boldText(l10n.notSpecified)
            else
              PaymentMethodBadge(method: method),
            if (paymentStatus != null)
              Text(
                orderPaymentStatusLabel(paymentStatus),
                style: TextStyle(fontSize: 12, color: palette.muted),
              ),
            if (receiptUrl != null)
              OutlinedButton.icon(
                key: const Key('order-view-instapay-receipt'),
                onPressed: () =>
                    showAdminTransferReceiptDialog(context, receiptUrl),
                icon: const Icon(Icons.receipt_long_outlined, size: 18),
                label: Text(l10n.adminViewTransferReceipt),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF5A2D82),
                  visualDensity: VisualDensity.compact,
                  side: BorderSide(
                    color: const Color(0xFF5A2D82).withValues(alpha: 0.45),
                  ),
                  textStyle: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w800),
                ),
              ),
          ],
        );

        final footerExtras = <Widget>[
          if (cancelled) ...[
            const SizedBox(height: 8),
            Container(
              key: const Key('order-cancellation-reason'),
              width: double.infinity,
              padding: EdgeInsets.all(compact ? 8 : 12),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(compact ? 8 : 12),
                border: Border.all(color: Colors.red.withValues(alpha: 0.35)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.cancel_outlined, color: Colors.red, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.cancellationReasonLine(
                        cancellationReasonLabel(l10n, reason),
                      ),
                      style: TextStyle(
                        fontSize: compact ? 12 : 15,
                        fontWeight: FontWeight.w900,
                        color: Colors.red,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          // Full-width map button only when NOT in compact desktop grid
          // (compact puts a small map pill in the header row).
          if (!compact && orderHasMapPin(order)) ...[
            const SizedBox(height: 12),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton.icon(
                key: const Key('order-navigate'),
                onPressed: () => navigateToOrder(context, ref, order),
                icon: const Icon(Icons.navigation_rounded),
                label: Text(l10n.driverNavigateViaMap),
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.secondary,
                  minimumSize: const Size(0, 44),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                  textStyle: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w900),
                ),
              ),
            ),
          ],
        ];

        // Desktop middle-column: bordered multi-column grid (~half height).
        if (compact && !isMobile) {
          final line = BorderSide(
            color: palette.border.withValues(alpha: 0.9),
            width: 0.7,
          );

          Widget label(String text) => Text(
                text,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: palette.muted,
                  height: 1.15,
                ),
              );

          Widget valueText(String text, {Key? key, Color? color}) => Text(
                text,
                key: key,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  height: 1.15,
                  color: color,
                ),
              );

          Widget gridCell({
            required String title,
            required Widget child,
            bool showEndBorder = true,
          }) =>
              Expanded(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                  decoration: BoxDecoration(
                    border: BorderDirectional(
                      end: showEndBorder ? line : BorderSide.none,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      label(title),
                      const SizedBox(height: 2),
                      child,
                    ],
                  ),
                ),
              );

          Widget gridRow(List<Widget> cells) => IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: cells,
                ),
              );

          final headerActions = Row(
            children: [
              Expanded(child: header),
              noteActionButton(compactBtn: true),
              if (rawPhone != null) ...[
                WhatsAppIconButton(
                  key: const Key('order-header-whatsapp'),
                  size: 16,
                  onPressed: () => openWhatsAppChat(context, rawPhone),
                ),
                IconButton(
                  key: const Key('order-header-call'),
                  tooltip: rawPhone,
                  onPressed: () => _call(context, rawPhone),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 32, minHeight: 32),
                  icon: const Icon(Icons.call, size: 18, color: AppColors.success),
                ),
              ],
              if (orderHasMapPin(order))
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 2),
                  child: TextButton.icon(
                    key: const Key('order-navigate'),
                    onPressed: () => navigateToOrder(context, ref, order),
                    icon: const Icon(Icons.navigation_rounded, size: 16),
                    label: Text(
                      l10n.driverNavigateViaMap,
                      style: const TextStyle(
                          fontSize: 11, fontWeight: FontWeight.w800),
                    ),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.secondary,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 30),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ),
            ],
          );

          final phoneOnly = Text(
            rawPhone ?? l10n.adminNoPhoneNumber,
            key: const Key('order-customer-phone'),
            textDirection: TextDirection.ltr,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
          );

          final paymentCompact = method == null
              ? valueText(l10n.notSpecified)
              : PaymentMethodBadge(method: method);

          return Container(
            decoration: BoxDecoration(
              border: Border.all(color: palette.border),
              borderRadius: BorderRadius.circular(10),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  child: headerActions,
                ),
                if (adminNote != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                    child: orderAdminNoteBanner(adminNote, compact: true),
                  ),
                Divider(height: 1, thickness: 0.7, color: palette.border),
                gridRow([
                  gridCell(
                    title: 'العميل',
                    child: valueText(name,
                        key: const Key('order-customer-name')),
                  ),
                  gridCell(title: 'الهاتف', child: phoneOnly),
                  gridCell(
                    title: 'الإجمالي',
                    child: valueText(
                      totalLabel,
                      key: const Key('order-total'),
                      color: totalColor,
                    ),
                  ),
                  gridCell(
                    title: 'رسوم التوصيل',
                    showEndBorder: false,
                    child: valueText(AppCurrency.of(fee),
                        key: const Key('order-delivery-fee')),
                  ),
                ]),
                if (pointsRedeemed > 0 || pointsDiscount > 0) ...[
                  Divider(height: 1, thickness: 0.7, color: palette.border),
                  gridRow([
                    gridCell(
                      title: 'نقاط مستبدلة',
                      child: valueText(
                        '$pointsRedeemed نقطة',
                        key: const Key('order-points-redeemed'),
                        color: const Color(0xFFC2410C),
                      ),
                    ),
                    gridCell(
                      title: 'خصم النقاط',
                      showEndBorder: false,
                      child: valueText(
                        AppCurrency.of(pointsDiscount),
                        key: const Key('order-points-discount'),
                        color: const Color(0xFFC2410C),
                      ),
                    ),
                  ]),
                ],
                if (pointsEarned > 0) ...[
                  Divider(height: 1, thickness: 0.7, color: palette.border),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 6),
                    child: Text(
                      'نقاط مكتسبة: $pointsEarned',
                      key: const Key('order-points-earned'),
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 12.5,
                        color: const Color(0xFF15803D),
                      ),
                    ),
                  ),
                ],
                Divider(height: 1, thickness: 0.7, color: palette.border),
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      label('العنوان'),
                      const SizedBox(height: 2),
                      SelectableText(
                        '$address',
                        key: const Key('order-delivery-address'),
                        maxLines: 2,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                        ),
                      ),
                      DeliveryInstructionChips(
                        instructions: deliveryInstructions,
                        compact: true,
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, thickness: 0.7, color: palette.border),
                gridRow([
                  gridCell(title: 'طريقة الدفع', child: paymentCompact),
                  gridCell(
                    title: 'المحضر',
                    child:
                        valueText(_text(order['preparer_name']) ?? '—'),
                  ),
                  gridCell(
                    title: 'الطيار',
                    child: valueText(_text(order['driver_name']) ?? '—'),
                  ),
                  gridCell(
                    title: 'المتلقي',
                    showEndBorder: false,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        valueText(receiver ?? '—'),
                        const SizedBox(height: 1),
                        valueText(
                          created == null
                              ? '—'
                              : adminDateFormat.format(created),
                          key: const Key('order-time'),
                          color: palette.muted,
                        ),
                      ],
                    ),
                  ),
                ]),
                Divider(height: 1, thickness: 0.7, color: palette.border),
                gridRow([
                  gridCell(
                    title: 'وقت إتمام المحضر',
                    child: valueText(
                      prepCompletedLabel,
                      key: const Key('order-prep-completed-at'),
                    ),
                  ),
                  gridCell(
                    title: 'وقت استلام الطيار',
                    child: valueText(
                      pickedUpLabel,
                      key: const Key('order-picked-up-at'),
                    ),
                  ),
                  gridCell(
                    title: durationLabel,
                    showEndBorder: false,
                    child: durationValue,
                  ),
                ]),
                if (cancelled)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
                    child: Column(children: footerExtras),
                  ),
              ],
            ),
          );
        }

        // Compact mobile: tight rows, no sparse multi-column gaps.
        if (isMobile) {
          Widget miniCell({
            required IconData icon,
            required String label,
            required Widget value,
            Color? iconColor,
          }) =>
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(icon, size: 14, color: iconColor ?? palette.accent),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: palette.muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  value,
                ],
              );

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: header),
                  noteActionButton(compactBtn: true),
                ],
              ),
              if (adminNote != null)
                orderAdminNoteBanner(adminNote, compact: true),
              const SizedBox(height: 10),
              miniCell(
                icon: Icons.person,
                label: l10n.adminCustomerInfo,
                value: boldText(name, key: const Key('order-customer-name')),
              ),
              const SizedBox(height: 8),
              miniCell(
                icon: Icons.phone,
                label: 'رقم الهاتف',
                value: phoneValue,
              ),
              const SizedBox(height: 8),
              miniCell(
                icon: Icons.location_on,
                iconColor: Colors.red,
                label: 'العنوان',
                value: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SelectableText(
                      '$address',
                      key: const Key('order-delivery-address'),
                      style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          height: 1.3),
                    ),
                    DeliveryInstructionChips(
                      instructions: deliveryInstructions,
                      compact: true,
                    ),
                    if (orderHasMapPin(order))
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton.icon(
                          key: const Key('order-navigate'),
                          onPressed: () => navigateToOrder(context, ref, order),
                          icon: const Icon(Icons.navigation_rounded, size: 16),
                          label: Text(
                            l10n.driverNavigateViaMap,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          style: TextButton.styleFrom(
                            foregroundColor: AppColors.secondary,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            minimumSize: const Size(0, 32),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: miniCell(
                      icon: Icons.delivery_dining,
                      label: 'رسوم التوصيل',
                      value: boldText(AppCurrency.of(fee),
                          key: const Key('order-delivery-fee')),
                    ),
                  ),
                  Expanded(
                    child: miniCell(
                      icon: Icons.receipt_long,
                      label: 'إجمالي الطلب',
                      value: Text(
                        totalLabel,
                        key: const Key('order-total'),
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: hideTotal ? 12.5 : 15,
                          color: totalColor,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (pointsRedeemed > 0 || pointsDiscount > 0) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: miniCell(
                        icon: Icons.stars_rounded,
                        iconColor: const Color(0xFFC2410C),
                        label: 'نقاط مستبدلة',
                        value: boldText(
                          '$pointsRedeemed نقطة',
                          key: const Key('order-points-redeemed'),
                        ),
                      ),
                    ),
                    Expanded(
                      child: miniCell(
                        icon: Icons.discount_rounded,
                        iconColor: const Color(0xFFC2410C),
                        label: 'خصم النقاط',
                        value: boldText(
                          AppCurrency.of(pointsDiscount),
                          key: const Key('order-points-discount'),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (pointsEarned > 0) ...[
                const SizedBox(height: 8),
                Text(
                  'نقاط مكتسبة: $pointsEarned',
                  key: const Key('order-points-earned'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF15803D),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              // Row 1: payment method + status pill
              miniCell(
                icon: Icons.payments_outlined,
                iconColor: AppColors.success,
                label: 'طريقة الدفع',
                value: paymentValue,
              ),
              const SizedBox(height: 10),
              // Row 2: preparer & driver side-by-side
              Row(
                children: [
                  Expanded(
                    child: miniCell(
                      icon: Icons.inventory_2_outlined,
                      label: 'المحضر',
                      value: staffText(_text(order['preparer_name'])),
                    ),
                  ),
                  Expanded(
                    child: miniCell(
                      icon: Icons.motorcycle_rounded,
                      label: 'الطيار',
                      value: staffText(_text(order['driver_name'])),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: miniCell(
                      icon: Icons.schedule,
                      label: 'وقت الطلب',
                      value: boldText(
                        created == null
                            ? '—'
                            : adminDateFormat.format(created),
                        key: const Key('order-time'),
                      ),
                    ),
                  ),
                  Expanded(
                    child: miniCell(
                      icon: Icons.support_agent,
                      label: 'المتلقي',
                      value: staffText(receiver),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: miniCell(
                      icon: Icons.inventory_2_rounded,
                      label: 'وقت إتمام المحضر',
                      value: boldText(
                        prepCompletedLabel,
                        key: const Key('order-prep-completed-at'),
                      ),
                    ),
                  ),
                  Expanded(
                    child: miniCell(
                      icon: Icons.motorcycle_outlined,
                      label: 'وقت استلام الطيار',
                      value: boldText(
                        pickedUpLabel,
                        key: const Key('order-picked-up-at'),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              miniCell(
                icon: Icons.timer_outlined,
                label: durationLabel,
                value: durationValue,
              ),
              ...footerExtras,
            ],
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: header),
                noteActionButton(),
              ],
            ),
            if (adminNote != null) orderAdminNoteBanner(adminNote),
            const SizedBox(height: 14),
            Wrap(
              spacing: gap,
              runSpacing: 14,
              children: [
                sized(cell(
                  icon: Icons.person,
                  label: l10n.adminCustomerInfo,
                  value: boldText(name, key: const Key('order-customer-name')),
                )),
                sized(cell(
                  icon: Icons.phone,
                  label: 'رقم الهاتف',
                  value: phoneValue,
                )),
                sized(cell(
                  icon: Icons.delivery_dining,
                  label: 'رسوم التوصيل',
                  value: boldText(AppCurrency.of(fee),
                      key: const Key('order-delivery-fee')),
                )),
                sized(cell(
                  icon: Icons.receipt_long,
                  label: 'إجمالي الطلب',
                  value: Text(
                    totalLabel,
                    key: const Key('order-total'),
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: hideTotal ? 13 : 16,
                      color: totalColor,
                    ),
                  ),
                )),
                if (pointsRedeemed > 0)
                  sized(cell(
                    icon: Icons.stars_rounded,
                    iconColor: const Color(0xFFC2410C),
                    label: 'نقاط مستبدلة',
                    value: boldText(
                      '$pointsRedeemed نقطة',
                      key: const Key('order-points-redeemed'),
                    ),
                  )),
                if (pointsDiscount > 0)
                  sized(cell(
                    icon: Icons.discount_rounded,
                    iconColor: const Color(0xFFC2410C),
                    label: 'خصم النقاط',
                    value: boldText(
                      AppCurrency.of(pointsDiscount),
                      key: const Key('order-points-discount'),
                    ),
                  )),
                if (pointsEarned > 0)
                  sized(cell(
                    icon: Icons.emoji_events_rounded,
                    iconColor: const Color(0xFF15803D),
                    label: 'نقاط مكتسبة',
                    value: boldText(
                      '$pointsEarned',
                      key: const Key('order-points-earned'),
                    ),
                  )),
                sized(
                  cell(
                    icon: Icons.location_on,
                    iconColor: Colors.red,
                    label: 'العنوان',
                    value: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SelectableText(
                          '$address',
                          key: const Key('order-delivery-address'),
                          style: const TextStyle(
                              fontSize: 15, fontWeight: FontWeight.w700),
                        ),
                        DeliveryInstructionChips(
                          instructions: deliveryInstructions,
                        ),
                      ],
                    ),
                  ),
                  span: columns >= 2 ? 2 : 1,
                ),
                sized(cell(
                  icon: Icons.schedule,
                  label: 'وقت الطلب',
                  value: boldText(
                    created == null ? '—' : adminDateFormat.format(created),
                    key: const Key('order-time'),
                  ),
                )),
                sized(cell(
                  icon: Icons.support_agent,
                  label: 'المتلقي',
                  value: staffText(receiver),
                )),
                sized(cell(
                  icon: Icons.inventory_2_outlined,
                  label: 'المحضر',
                  value: staffText(_text(order['preparer_name'])),
                )),
                sized(cell(
                  icon: Icons.motorcycle_rounded,
                  label: 'الطيار',
                  value: staffText(_text(order['driver_name'])),
                )),
                sized(cell(
                  icon: Icons.inventory_2_rounded,
                  label: 'وقت إتمام المحضر',
                  value: boldText(
                    prepCompletedLabel,
                    key: const Key('order-prep-completed-at'),
                  ),
                )),
                sized(cell(
                  icon: Icons.motorcycle_outlined,
                  label: 'وقت استلام الطيار',
                  value: boldText(
                    pickedUpLabel,
                    key: const Key('order-picked-up-at'),
                  ),
                )),
                sized(cell(
                  icon: Icons.timer_outlined,
                  label: durationLabel,
                  value: durationValue,
                )),
                sized(
                  cell(
                    icon: Icons.payments_outlined,
                    iconColor: AppColors.success,
                    label: 'طريقة الدفع',
                    value: paymentValue,
                  ),
                  span: columns >= 2 ? 2 : 1,
                ),
              ],
            ),
            ...footerExtras,
          ],
        );
      }),
    );
    });
  }

  static double _toDouble(Object? value) => switch (value) {
        final num number => number.toDouble(),
        final String text => double.tryParse(text) ?? 0,
        _ => 0,
      };
}

// ------------------------------------------------------ customer code / time

String? _positiveCode(Object? raw) {
  final n = switch (raw) {
    final num v => v.toInt(),
    final String t => int.tryParse(t.trim()),
    _ => null,
  };
  return n != null && n > 0 ? '$n' : null;
}

/// Fujitsu customer number on the order row, else the cashier receipt.
String? orderCustomerCode(Map<String, dynamic> order) {
  final direct = _positiveCode(order['fujitsu_customer_no']);
  if (direct != null) return direct;
  final snap = order['pos_receipt_snapshot'];
  return snap is Map ? _positiveCode(snap['customer_no']) : null;
}

/// `pos_customers.fujitsu_customer_no` of the linked customer (cloud only).
final _posCustomerCodeProvider =
    FutureProvider.autoDispose.family<String?, int>((ref, id) async {
  if (HubApi.instance.usable && HubApi.instance.cloudKnownOffline) return null;
  try {
    final row = await ref
        .read(supabaseClientProvider)
        .from('pos_customers')
        .select('fujitsu_customer_no')
        .eq('id', id)
        .maybeSingle();
    return _positiveCode(row?['fujitsu_customer_no']);
  } catch (_) {
    return null;
  }
});

/// «كود العميل: 2003083» + one-tap copy.
class OrderCustomerCode extends ConsumerWidget {
  const OrderCustomerCode({super.key, required this.order, this.compact = false});

  final Map<String, dynamic> order;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    var code = orderCustomerCode(order);
    if (code == null) {
      final posId = int.tryParse('${order['pos_customer_id'] ?? ''}');
      if (posId != null) {
        code = ref.watch(_posCustomerCodeProvider(posId)).valueOrNull;
      }
    }
    if (code == null) return const SizedBox.shrink();
    final value = code;
    final palette = context.palette;
    return Material(
      color: palette.accent.withValues(alpha: 0.08),
      shape: StadiumBorder(
        side: BorderSide(color: palette.accent.withValues(alpha: 0.35)),
      ),
      child: InkWell(
        key: const Key('order-customer-code'),
        customBorder: const StadiumBorder(),
        onTap: () async {
          await Clipboard.setData(ClipboardData(text: value));
          if (!context.mounted) return;
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(const SnackBar(
              duration: Duration(seconds: 2),
              content: Text('تم نسخ كود العميل'),
            ));
        },
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 8 : 10,
            vertical: compact ? 2 : 4,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'كود العميل: ',
                style: TextStyle(
                  fontSize: compact ? 11 : 12.5,
                  fontWeight: FontWeight.w700,
                  color: palette.muted,
                ),
              ),
              Text(
                value,
                style: TextStyle(
                  fontSize: compact ? 12 : 14,
                  fontWeight: FontWeight.w900,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 4),
              Icon(Icons.copy_rounded,
                  size: compact ? 14 : 16, color: palette.accent),
            ],
          ),
        ),
      ),
    );
  }
}

/// «X دقيقة» from `created_at`: live while open, frozen once closed.
class OrderDurationText extends StatelessWidget {
  const OrderDurationText({super.key, required this.order, this.style});

  final Map<String, dynamic> order;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return LiveClock(
      active: orderClosedAt(order) == null,
      builder: (context, now) {
        final elapsed = orderElapsed(order, now);
        return Text(
          elapsed == null ? '—' : orderDurationLabel(elapsed),
          key: const Key('order-total-duration'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
        );
      },
    );
  }
}

class _InfoCell extends StatelessWidget {
  const _InfoCell({
    required this.icon,
    required this.iconColor,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final Color iconColor;
  final String label;
  final Widget value;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 16, color: iconColor),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: palette.muted,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        value,
      ],
    );
  }
}
