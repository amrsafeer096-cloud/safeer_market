import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/constants/app_currency.dart';
import '../../../../core/providers/settings_providers.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../../core/widgets/top_countdown_notification.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../auth/domain/customer_phone.dart';
import '../../../cart/domain/weight_options.dart';
import '../../../cart/presentation/widgets/weight_picker_sheet.dart';
import '../../../checkout/domain/delivery_pricing.dart';
import '../../../home/domain/entities/product.dart';
import '../../data/promo_program_service.dart';
import '../../domain/admin_permissions.dart';
import '../../domain/phone_order.dart';
import '../../domain/product_search_filter.dart';
import '../../domain/repositories/phone_orders_repository.dart';
import '../providers/order_alternatives_providers.dart';
import '../providers/phone_order_providers.dart';
import '../providers/staff_session_providers.dart';
import '../providers/system_admin_providers.dart';
import 'customer_details_sheet.dart';
import 'customer_purchase_history_dialog.dart';
import 'draggable_product_image.dart';
import 'fujitsu_customer_code_badge.dart';
import 'new_customer_dialogs.dart';
import 'payment_confirm_dialog.dart';
import 'phone_order_customer_history_panel.dart';
import 'phone_order_readonly_view.dart';
import 'phone_order_staged_review.dart';
import 'phone_order_today_panel.dart';
import 'product_inquiry_view.dart';
import 'product_details_dialog.dart';
import 'external_order_dialog.dart';
import 'same_day_order_dialog.dart';
import 'staff_product_search_tile.dart';

/// «تلقي الطلبات»: find (or add) the caller, build their cart, and place
/// the order. [onPlaced] gets the new order's id.
///
/// When [splitLayout] is true (wide dashboard): RTL 3 columns —
/// far right «طلبات اليوم», center search+cart (search overlays cart),
/// far left customer history tabs.
class PhoneOrderColumn extends ConsumerWidget {
  const PhoneOrderColumn({
    super.key,
    this.onPlaced,
    this.splitLayout = false,
    this.onOpenPendingAlternatives,
  });

  /// How long typing pauses before a search runs.
  static const searchDebounce = Duration(milliseconds: 200);

  final ValueChanged<String>? onPlaced;
  final bool splitLayout;

  /// Opens «حالة الطلب» when the taker taps the pending-alternatives banner.
  final VoidCallback? onOpenPendingAlternatives;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final palette = context.palette;
    final hasCustomer = ref.watch(
      phoneOrderControllerProvider.select((state) => state.customer != null),
    );
    final hasLines = ref.watch(
      phoneOrderControllerProvider.select((state) => state.lines.isNotEmpty),
    );
    final isReadOnly = ref.watch(
      phoneOrderControllerProvider.select((state) => state.isReadOnly),
    );
    final canPark = ref.watch(
      phoneOrderControllerProvider.select(
        (state) => !state.isBlank && !state.submitting,
      ),
    );
    final inquiry = ref.watch(phoneOrderInquiryProvider);
    // Picking / opening a customer leaves the inquiry for the order flow.
    ref.listen(
      phoneOrderControllerProvider.select((state) => state.customer?.key),
      (previous, next) {
        if (next != null && previous != next) {
          ref.read(phoneOrderInquiryProvider.notifier).state = false;
        }
      },
    );
    final showOpenOrders = ref.watch(
      phoneOrderControllerProvider
          .select((state) => state.openOrders.length > 1),
    );

    Widget? customerChrome() {
      final controller = ref.read(phoneOrderControllerProvider.notifier);
      if (hasCustomer) {
        final state = ref.watch(phoneOrderControllerProvider);
        final customer = state.customer!;
        return _LockedCustomer(
          customer: customer,
          isSupplemental: state.isSupplemental,
          readOnly: state.isReadOnly,
          compact: true,
          onChange: state.isReadOnly ? () {} : controller.detachCustomer,
          onRemove: state.isReadOnly ? () {} : controller.detachCustomer,
          onSelectAddress: state.isReadOnly
              ? (_) async {}
              : (updated) async {
                  // Keep supplemental fee at 0; otherwise refresh zone fee.
                  if (state.isSupplemental) {
                    controller.selectCustomer(updated);
                    return;
                  }
                  await controller.selectCustomerWithZoneFee(updated);
                },
          onEdit: state.isReadOnly
              ? null
              : () async {
                  final confirmed = await showCustomerDetailsSheet(
                    context,
                    customer: customer,
                  );
                  if (confirmed == null || !context.mounted) return;
                  await _handleSameDayCustomerSelection(
                    context,
                    ref,
                    confirmed,
                  );
                },
          onShowHistory: () =>
              showCustomerPurchaseHistoryDialog(context, customer),
        );
      }
      // Cart kept after detach: empty slot; lookup sits above the cart.
      if (hasLines) return const _EmptyCustomerSlot();
      return null;
    }

    Widget header() {
      final chrome = customerChrome();
      // The action buttons scroll sideways when the bar is narrow instead of
      // overflowing.
      final actions = SingleChildScrollView(
        key: const Key('phone-order-header-actions'),
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Parks this order (caller, cart, fee, payment, receipt) and
            // opens a blank one.
            OutlinedButton.icon(
              key: const Key('phone-order-add-order'),
              onPressed: canPark
                  ? ref.read(phoneOrderControllerProvider.notifier).parkAndNew
                  : null,
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                foregroundColor: palette.accent,
                side: BorderSide(color: palette.accent.withValues(alpha: 0.5)),
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text(
                'إضافة طلب',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
            const SizedBox(width: 6),
            FilledButton.icon(
              key: const Key('phone-order-cancel'),
              onPressed: () => isReadOnly
                  ? _closeReadOnlyView(context, ref)
                  : _cancelOrder(context, ref),
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                backgroundColor: AppColors.secondary,
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              icon: Icon(
                isReadOnly ? Icons.close_rounded : Icons.cancel_rounded,
                size: 18,
              ),
              label: Text(
                isReadOnly ? 'إغلاق العرض' : 'إلغاء الطلب',
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
            if (!isReadOnly) ...[
              const SizedBox(width: 6),
              FilledButton.icon(
                key: const Key('phone-order-external'),
                onPressed: () => _openExternalOrder(context, ref, onPlaced),
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  backgroundColor: const Color(0xFFE65100),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                icon: const Icon(Icons.delivery_dining_rounded, size: 18),
                label: const Text(
                  'أوردر خارجي',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ],
            const SizedBox(width: 6),
            // Product lookup without a customer: toggles the read-only
            // product search in place of the customer search.
            FilledButton.icon(
              key: const Key('phone-order-inquiry-toggle'),
              onPressed: () =>
                  ref.read(phoneOrderInquiryProvider.notifier).state = !inquiry,
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                backgroundColor: inquiry
                    ? palette.accent
                    : palette.accent.withValues(alpha: 0.12),
                foregroundColor: inquiry ? Colors.white : palette.accent,
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              icon: Icon(
                inquiry ? Icons.manage_search_rounded : Icons.search_rounded,
                size: 18,
              ),
              label: const Text(
                'استعلام عن منتج',
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
      );
      final titleBits = <Widget>[
        Icon(Icons.headset_mic_rounded, color: palette.accent, size: 22),
        const SizedBox(width: 6),
        Text(
          l10n.adminMenuReceiveOrders,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14),
        ),
        const SizedBox(width: 8),
      ];
      return Container(
        constraints: const BoxConstraints(minHeight: 56),
        padding: const EdgeInsetsDirectional.fromSTEB(12, 6, 8, 6),
        alignment: AlignmentDirectional.centerStart,
        child: LayoutBuilder(builder: (context, constraints) {
          // Narrow: the customer card gets its own line under the buttons.
          if (constraints.maxWidth < 900) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [...titleBits, Flexible(child: actions)]),
                if (chrome != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: chrome,
                  ),
              ],
            );
          }
          return Row(
            children: [
              ...titleBits,
              ConstrainedBox(
                constraints:
                    BoxConstraints(maxWidth: constraints.maxWidth * 0.6),
                child: actions,
              ),
              if (chrome != null) ...[
                const SizedBox(width: 10),
                Expanded(child: chrome),
              ] else
                const Spacer(),
            ],
          );
        }),
      );
    }

    Widget orderWorkspace() {
      if (inquiry) {
        return ProductInquiryView(
          onExit: () =>
              ref.read(phoneOrderInquiryProvider.notifier).state = false,
        );
      }
      if (isReadOnly) {
        return const PhoneOrderReadOnlyView();
      }
      // Keep product search + cart when the caller was detached mid-basket.
      if (hasCustomer || hasLines) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!hasCustomer) ...[
              const SizedBox(
                height: 220,
                child: _CustomerLookup(compact: true),
              ),
              const Divider(height: 1),
            ],
            Expanded(
              child: _OrderBuilder(
                onPlaced: onPlaced,
                splitLayout: splitLayout,
              ),
            ),
          ],
        );
      }
      return const _CustomerLookup();
    }

    Widget pendingBanner() {
      final pending = ref.watch(pendingAlternativeOrderIdsProvider);
      final count = pending.valueOrNull?.length ?? 0;
      if (count == 0) return const SizedBox.shrink();
      return Material(
        color: Colors.deepOrange.withValues(alpha: 0.1),
        child: InkWell(
          onTap: onOpenPendingAlternatives,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              children: [
                const Icon(Icons.swap_horiz_rounded,
                    color: Colors.deepOrange, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'بدائل بانتظار المتلقي ($count) — افتح حالة الطلب',
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
                      color: Colors.deepOrange,
                    ),
                  ),
                ),
                if (onOpenPendingAlternatives != null)
                  const Icon(Icons.chevron_left_rounded,
                      color: Colors.deepOrange),
              ],
            ),
          ),
        ),
      );
    }

    if (!splitLayout) {
      return Material(
        color: palette.card,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header(),
            const Divider(height: 1),
            pendingBanner(),
            if (showOpenOrders) const _OpenOrdersStrip(),
            Expanded(child: orderWorkspace()),
          ],
        ),
      );
    }

    return Material(
      color: palette.background,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(color: palette.card, child: header()),
          const Divider(height: 1),
          pendingBanner(),
          Expanded(
            child: _ResizableSplitBody(
              showOpenOrders: showOpenOrders,
              center: orderWorkspace(),
              history: hasCustomer
                  ? PhoneOrderCustomerHistoryPanel(
                      customer:
                          ref.watch(phoneOrderControllerProvider).customer!,
                      onAddProduct: isReadOnly
                          ? null
                          : (product) => _addProduct(context, ref, product),
                    )
                  : Center(
                      child: Padding(
                        padding: const EdgeInsets.all(20),
                        child: Text(
                          l10n.adminSelectCustomerFirst,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            color: palette.muted,
                          ),
                        ),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Prefs keys for the receive-orders column widths.
abstract final class _SplitWidthPrefs {
  static const today = 'phone_order_today_panel_width';
  static const history = 'phone_order_history_panel_width';
  static const todayVisible = 'phone_order_today_panel_visible';
  static const min = 180.0;
  static const max = 450.0;
  static const todayDefault = PhoneOrderTodayPanel.defaultWidth;
  static const historyDefault = 320.0;
}

/// RTL 3-column body with draggable dividers between today | center | history.
class _ResizableSplitBody extends ConsumerStatefulWidget {
  const _ResizableSplitBody({
    required this.showOpenOrders,
    required this.center,
    required this.history,
  });

  final bool showOpenOrders;
  final Widget center;
  final Widget history;

  @override
  ConsumerState<_ResizableSplitBody> createState() =>
      _ResizableSplitBodyState();
}

class _ResizableSplitBodyState extends ConsumerState<_ResizableSplitBody> {
  late double _todayWidth;
  late double _historyWidth;
  late bool _todayVisible;

  @override
  void initState() {
    super.initState();
    final prefs = ref.read(sharedPreferencesProvider);
    _todayWidth = _readWidth(
      prefs,
      _SplitWidthPrefs.today,
      _SplitWidthPrefs.todayDefault,
    );
    _historyWidth = _readWidth(
      prefs,
      _SplitWidthPrefs.history,
      _SplitWidthPrefs.historyDefault,
    );
    _todayVisible = prefs?.getBool(_SplitWidthPrefs.todayVisible) ?? true;
  }

  static double _readWidth(
    SharedPreferences? prefs,
    String key,
    double fallback,
  ) {
    final saved = prefs?.getDouble(key);
    if (saved == null) return fallback;
    return saved.clamp(_SplitWidthPrefs.min, _SplitWidthPrefs.max);
  }

  void _persist() {
    final prefs = ref.read(sharedPreferencesProvider);
    if (prefs == null) return;
    unawaited(prefs.setDouble(_SplitWidthPrefs.today, _todayWidth));
    unawaited(prefs.setDouble(_SplitWidthPrefs.history, _historyWidth));
    unawaited(prefs.setBool(_SplitWidthPrefs.todayVisible, _todayVisible));
  }

  void _toggleTodayVisible() {
    setState(() => _todayVisible = !_todayVisible);
    _persist();
  }

  void _onTodayDrag(double dx) {
    // Handle is the left edge of the right (today) panel: drag right → shrink.
    setState(() {
      _todayWidth =
          (_todayWidth - dx).clamp(_SplitWidthPrefs.min, _SplitWidthPrefs.max);
    });
  }

  void _onHistoryDrag(double dx) {
    // Handle is the right edge of the left (history) panel: drag right → grow.
    setState(() {
      _historyWidth = (_historyWidth + dx)
          .clamp(_SplitWidthPrefs.min, _SplitWidthPrefs.max);
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_todayVisible) ...[
          PhoneOrderTodayPanel(
            width: _todayWidth,
            onHide: _toggleTodayVisible,
          ),
          _ColumnResizeHandle(
            onDrag: _onTodayDrag,
            onDragEnd: _persist,
          ),
        ] else
          Material(
            color: palette.card,
            child: InkWell(
              key: const Key('phone-order-today-show'),
              onTap: _toggleTodayVisible,
              child: Tooltip(
                message: 'إظهار طلبات اليوم',
                child: SizedBox(
                  width: 40,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.view_sidebar_rounded,
                        color: palette.accent,
                        size: 22,
                      ),
                      const SizedBox(height: 6),
                      RotatedBox(
                        quarterTurns: 3,
                        child: Text(
                          'إظهار طلبات اليوم',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: palette.accent,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (widget.showOpenOrders) ...[
          const _OpenOrdersSidebar(),
          const VerticalDivider(width: 1),
        ],
        Expanded(
          child: Material(
            color: palette.card,
            child: widget.center,
          ),
        ),
        _ColumnResizeHandle(
          onDrag: _onHistoryDrag,
          onDragEnd: _persist,
        ),
        SizedBox(
          key: const Key('phone-order-history-panel'),
          width: _historyWidth,
          child: Material(
            color: palette.card,
            child: widget.history,
          ),
        ),
      ],
    );
  }
}

/// Thin vertical drag strip between split columns.
class _ColumnResizeHandle extends StatefulWidget {
  const _ColumnResizeHandle({
    required this.onDrag,
    required this.onDragEnd,
  });

  final ValueChanged<double> onDrag;
  final VoidCallback onDragEnd;

  @override
  State<_ColumnResizeHandle> createState() => _ColumnResizeHandleState();
}

class _ColumnResizeHandleState extends State<_ColumnResizeHandle> {
  var _hovering = false;
  var _dragging = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final active = _hovering || _dragging;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (_) => setState(() => _dragging = true),
        onHorizontalDragUpdate: (details) => widget.onDrag(details.delta.dx),
        onHorizontalDragEnd: (_) {
          setState(() => _dragging = false);
          widget.onDragEnd();
        },
        onHorizontalDragCancel: () {
          setState(() => _dragging = false);
          widget.onDragEnd();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: active ? 5 : 4,
          color: active
              ? palette.accent.withValues(alpha: 0.55)
              : palette.border.withValues(alpha: 0.9),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

/// «طلب جديد» for an order with no caller yet.
String _openOrderTitle(PhoneOrderState order) {
  if (order.isReadOnly) {
    final no = order.sourceOrderNumber?.trim();
    if (no != null && no.isNotEmpty) return '#$no';
  }
  final name = order.customer?.fullName?.trim();
  if (name != null && name.isNotEmpty) return name;
  final phone = order.customer?.phone?.trim();
  if (phone != null && phone.isNotEmpty) return phone;
  return order.customer == null ? 'طلب جديد' : 'عميل بدون اسم';
}

String _openOrderTimeLabel(PhoneOrderState order) {
  final at = order.sourceOrderCreatedAt;
  if (at == null) return '';
  final h = at.hour.toString().padLeft(2, '0');
  final m = at.minute.toString().padLeft(2, '0');
  return '$h:$m';
}

/// One open (active or parked) order: caller, item count and total.
class _OpenOrderCard extends StatelessWidget {
  const _OpenOrderCard({
    required this.order,
    required this.selected,
    required this.onTap,
    this.onDismiss,
  });

  final PhoneOrderState order;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final readOnly = order.isReadOnly;
    final time = _openOrderTimeLabel(order);
    return Material(
      color: selected
          ? palette.accent.withValues(alpha: 0.12)
          : palette.background,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        key: Key('phone-order-open-${order.id}'),
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? palette.accent : palette.border,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _openOrderTitle(order),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 13,
                        color: selected ? palette.accent : null,
                      ),
                    ),
                  ),
                  if (readOnly && onDismiss != null)
                    InkWell(
                      key: Key('phone-order-open-dismiss-${order.id}'),
                      onTap: onDismiss,
                      borderRadius: BorderRadius.circular(999),
                      child: Padding(
                        padding: const EdgeInsets.all(2),
                        child:
                            Icon(Icons.close, size: 14, color: palette.muted),
                      ),
                    ),
                ],
              ),
              if (readOnly) ...[
                const SizedBox(height: 3),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: palette.accent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    time.isEmpty ? 'للقراءة فقط' : 'للقراءة فقط • $time',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      color: palette.accent,
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 2),
              Text(
                '${order.itemCount} منتج',
                style: TextStyle(fontSize: 12, color: palette.muted),
              ),
              Text(
                AppCurrency.of(order.total),
                style:
                    const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// All open orders as a compact vertical list (wide layout).
class _OpenOrdersSidebar extends ConsumerWidget {
  const _OpenOrdersSidebar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final state = ref.watch(phoneOrderControllerProvider);
    return Material(
      color: palette.card,
      child: SizedBox(
        key: const Key('phone-order-open-orders'),
        width: 148,
        child: ListView(
          padding: const EdgeInsets.all(8),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 2, 2, 6),
              child: Text(
                'الطلبات المفتوحة (${state.openOrders.length})',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: palette.muted,
                ),
              ),
            ),
            for (final order in state.openOrders)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: _OpenOrderCard(
                  order: order,
                  selected: order.id == state.id,
                  onTap: () => ref
                      .read(phoneOrderControllerProvider.notifier)
                      .switchTo(order.id),
                  onDismiss: order.isReadOnly
                      ? () => ref
                          .read(phoneOrderControllerProvider.notifier)
                          .dismissReadOnlyTab(order.id)
                      : null,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The same list as a horizontal strip (narrow layout).
class _OpenOrdersStrip extends ConsumerWidget {
  const _OpenOrdersStrip();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(phoneOrderControllerProvider);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          key: const Key('phone-order-open-orders'),
          height: 100,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(8),
            children: [
              for (final order in state.openOrders)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 6),
                  child: SizedBox(
                    width: 148,
                    child: _OpenOrderCard(
                      order: order,
                      selected: order.id == state.id,
                      onTap: () => ref
                          .read(phoneOrderControllerProvider.notifier)
                          .switchTo(order.id),
                      onDismiss: order.isReadOnly
                          ? () => ref
                              .read(phoneOrderControllerProvider.notifier)
                              .dismissReadOnlyTab(order.id)
                          : null,
                    ),
                  ),
                ),
            ],
          ),
        ),
        const Divider(height: 1),
      ],
    );
  }
}

/// Places the active order; failures show as a message and keep the draft.
Future<void> _confirmOrder(
  BuildContext context,
  WidgetRef ref,
  ValueChanged<String>? onPlaced,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final container = ProviderScope.containerOf(context);
  final l10n = AppLocalizations.of(context)!;
  final controller = ref.read(phoneOrderControllerProvider.notifier);
  final current = ref.read(phoneOrderControllerProvider);

  // Immediate client-side lock — disables the button before any dialog await.
  if (!current.canSubmit) return;

  final confirmedPayment = await showPaymentConfirmDialog(
    context,
    current: current.paymentMethod,
  );
  if (confirmedPayment == null || !context.mounted) return;
  controller.setPayment(confirmedPayment);

  // InstaPay: attach receipt here (payment UI was removed from the cart).
  if (confirmedPayment.needsReceipt &&
      !ref.read(phoneOrderControllerProvider).hasReceipt) {
    await _pickReceipt(context, ref);
    if (!context.mounted) return;
    if (!ref.read(phoneOrderControllerProvider).hasReceipt) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(
          backgroundColor: AppColors.secondary,
          content: Text('أرفق صورة التحويل قبل تسجيل طلب إنستا باي'),
        ));
      return;
    }
  }

  // Lock again right before the network call (covers double-tap after dialog).
  if (!controller.beginSubmitLock()) return;

  void fail(String message) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      backgroundColor: AppColors.secondary,
      content: Text(message),
    ));
  try {
    final orderId = await controller.submit(alreadyLocked: true);
    container.invalidate(takerTodayOrdersProvider);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        key: const Key('phone-order-placed-snack'),
        backgroundColor: AppColors.success,
        content: Text('تم إرسال الطلب #${phoneOrderShortCode(orderId)} بنجاح'),
      ));
    onPlaced?.call(orderId);
  } on PhoneOrderFailure catch (failure) {
    controller.releaseSubmitLock();
    fail(failure.message);
  } catch (error) {
    controller.releaseSubmitLock();
    fail(l10n.phoneOrderFailed('$error'));
  }
}

/// Opens the quick «أوردر خارجي» dialog and refreshes today's list on success.
Future<void> _openExternalOrder(
  BuildContext context,
  WidgetRef ref,
  ValueChanged<String>? onPlaced,
) async {
  final orderId = await showExternalOrderDialog(context);
  if (orderId == null || orderId.isEmpty) return;
  ref.invalidate(takerTodayOrdersProvider);
  if (context.mounted) {
    _showMessage(
      context,
      'تم تسجيل الأوردر الخارجي #${_shortId(orderId)}',
      ok: true,
    );
  }
  onPlaced?.call(orderId);
}

/// «إلغاء الطلب»: drops the active draft (asks first when it has items).
Future<void> _cancelOrder(BuildContext context, WidgetRef ref) async {
  final controller = ref.read(phoneOrderControllerProvider.notifier);
  if (ref.read(phoneOrderControllerProvider).lines.isNotEmpty) {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('phone-order-cancel-dialog'),
        title: const Text('إلغاء الطلب'),
        content: const Text(
          'سيتم حذف السلة والعميل ورسوم التوصيل وطريقة الدفع لهذا الطلب. '
          'هل تريد المتابعة؟',
        ),
        actions: [
          TextButton(
            key: const Key('phone-order-cancel-dismiss'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('رجوع'),
          ),
          FilledButton(
            key: const Key('phone-order-cancel-confirm'),
            style: FilledButton.styleFrom(backgroundColor: AppColors.secondary),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('إلغاء الطلب'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
  }
  controller.cancelCurrent();
  if (context.mounted) _showMessage(context, 'تم إلغاء الطلب', ok: true);
}

/// Closes the active read-only tab locally only — never deletes the real order.
void _closeReadOnlyView(BuildContext context, WidgetRef ref) {
  final state = ref.read(phoneOrderControllerProvider);
  if (!state.isReadOnly) return;
  ref.read(phoneOrderControllerProvider.notifier).dismissReadOnlyTab(state.id);
  _showMessage(context, 'تم إغلاق العرض', ok: true);
}

Future<List<CustomerPastOrderDetail>> _loadTodayOrderDetails(
  PhoneOrdersRepository repo,
  PhoneOrderCustomer customer,
) async {
  try {
    return await repo.fetchCustomerOrdersToday(customer);
  } catch (_) {
    // Fallback when the dedicated RPC isn't deployed yet.
    try {
      final now = DateTime.now();
      final start = DateTime(now.year, now.month, now.day);
      final end = start.add(const Duration(days: 1));
      final summaries = await repo.fetchCustomerPastOrders(customer);
      final today = [
        for (final s in summaries)
          if (!s.createdAt.isBefore(start) && s.createdAt.isBefore(end)) s,
      ];
      final details = <CustomerPastOrderDetail>[];
      for (final summary in today) {
        try {
          details.add(await repo.fetchCustomerPastOrderDetail(summary.orderId));
        } catch (_) {}
      }
      return details;
    } catch (_) {
      return const [];
    }
  }
}

/// Same-day prompt after locking a customer: fresh / supplemental / view today.
Future<void> _handleSameDayCustomerSelection(
  BuildContext context,
  WidgetRef ref,
  PhoneOrderCustomer confirmed,
) async {
  final controller = ref.read(phoneOrderControllerProvider.notifier);
  final repo = ref.read(phoneOrdersRepositoryProvider);
  final hasToday = await repo.hasOrderToday(confirmed);
  if (!context.mounted) return;
  if (!hasToday) {
    await controller.selectCustomerWithZoneFee(confirmed);
    controller.setSupplemental(false);
    return;
  }

  var todayOrders = await _loadTodayOrderDetails(repo, confirmed);
  if (!context.mounted) return;

  final kind = await showSameDayOrderDialog(
    context,
    todayCount: todayOrders.isEmpty ? null : todayOrders.length,
  );
  if (kind == null || !context.mounted) return;

  if (kind == SameDayOrderKind.viewToday) {
    if (todayOrders.isEmpty) {
      todayOrders = await _loadTodayOrderDetails(repo, confirmed);
    }
    if (!context.mounted) return;
    if (todayOrders.isEmpty) {
      _showMessage(context, 'لا توجد طلبات لهذا العميل اليوم');
      return;
    }
    controller.openReadOnlyTodayOrders(
      customer: confirmed,
      details: todayOrders,
    );
    return;
  }

  await controller.selectCustomerWithZoneFee(confirmed);
  if (kind == SameDayOrderKind.supplemental) {
    controller
      ..setDeliveryFee(0)
      ..setSupplemental(true);
  } else {
    controller.setSupplemental(false);
  }
}

/// Picks the InstaPay transfer screenshot for the active order.
Future<void> _pickReceipt(BuildContext context, WidgetRef ref) async {
  try {
    final receipt = await ref.read(phoneOrderReceiptPickerProvider)();
    if (receipt == null) return;
    ref.read(phoneOrderControllerProvider.notifier).setReceipt(receipt);
  } catch (_) {
    if (context.mounted) _showMessage(context, 'تعذّر اختيار الصورة');
  }
}

String _shortId(String id) => id.length >= 6 ? id.substring(0, 6) : id;

void _showMessage(BuildContext context, String message, {bool ok = false}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      backgroundColor: ok ? AppColors.success : AppColors.secondary,
      content: Text(message),
    ));
}

/// Unit products go straight into the cart; weight-based products open the
/// weight sheet first (same flow as the customer app).
Future<void> _addProduct(
  BuildContext context,
  WidgetRef ref,
  Product product, {
  String? initialNotes,
}) async {
  final controller = ref.read(phoneOrderControllerProvider.notifier);
  if (!product.isWeightBased) {
    controller.add(product);
    if (initialNotes != null && initialNotes.trim().isNotEmpty) {
      controller.setLineNotes(product, initialNotes);
    }
    return;
  }
  final state = ref.read(phoneOrderControllerProvider);
  PhoneOrderLine? existing;
  for (final line in state.lines) {
    if (line.product.id == product.id) {
      existing = line;
      break;
    }
  }
  final pick = await showWeightPickerSheet(
    context,
    product: product,
    initialGrams: existing?.weightInGrams ?? state.weightOf(product.id),
    initialNotes: initialNotes ?? existing?.notes,
    title: 'اختر الوزن المطلوب',
    labelFor: WeightOptions.adminQuickPickLabel,
    fastAdminEntry: true,
  );
  if (pick == null || !context.mounted) return;
  controller.setWeight(product, pick.grams, notes: pick.notes);
}

// ---------------------------------------------------------------------------
// Customer lookup
// ---------------------------------------------------------------------------

class _CustomerLookup extends ConsumerStatefulWidget {
  const _CustomerLookup({this.compact = false});

  /// Compact strip above an existing cart after «إزالة العميل».
  final bool compact;

  @override
  ConsumerState<_CustomerLookup> createState() => _CustomerLookupState();
}

class _CustomerLookupState extends ConsumerState<_CustomerLookup> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  Timer? _debounce;
  String _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _onChanged(String text) {
    _debounce?.cancel();
    _debounce = Timer(PhoneOrderColumn.searchDebounce, () {
      if (mounted) setState(() => _query = text.trim());
    });
  }

  Future<void> _confirmCustomer(PhoneOrderCustomer draft) async {
    final confirmed = await showCustomerDetailsSheet(context, customer: draft);
    if (confirmed == null || !mounted) return;
    await _handleSameDayCustomerSelection(context, ref, confirmed);
  }

  Future<void> _addCustomer() async {
    final typed = _search.text.trim();
    final looksLikePhone = RegExp(r'^[\d\s+()-]+$').hasMatch(typed);
    final customer = await showDialog<PhoneOrderCustomer>(
      context: context,
      builder: (_) => NewCustomerDialog(
        initialName: looksLikePhone ? '' : typed,
        initialPhone: looksLikePhone ? typed : '',
      ),
    );
    if (customer != null) {
      await _confirmCustomer(customer);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final palette = context.palette;
    final compact = widget.compact;
    return Padding(
      padding: EdgeInsets.all(compact ? 8 : 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (compact)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                'اختر / إضافة عميل للسلة الحالية',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 12.5,
                  color: palette.accent,
                ),
              ),
            ),
          TextField(
            key: const Key('phone-order-customer-search'),
            controller: _search,
            focusNode: _searchFocus,
            autofocus: true,
            onChanged: _onChanged,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'ابحث بالهاتف أو الاسم أو رقم فوجيتسو',
              prefixIcon: const Icon(Icons.person_search_rounded),
              border: const OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: OutlinedButton(
              key: const Key('phone-order-new-customer'),
              onPressed: _addCustomer,
              child: Text(l10n.phoneOrderNewCustomer),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: _query.length < 2
                ? Center(
                    child: Text(
                        compact
                            ? 'ابحث لإرفاق عميل دون فقدان السلة'
                            : l10n.phoneOrderTypeToSearch,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: palette.muted)),
                  )
                : ref.watch(phoneOrderCustomersProvider(_query)).when(
                      loading: () =>
                          const Center(child: CircularProgressIndicator()),
                      error: (error, _) => Center(
                        child: Text('$error', textAlign: TextAlign.center),
                      ),
                      data: (customers) => customers.isEmpty
                          ? Center(
                              child: Text(l10n.phoneOrderNoCustomers,
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: palette.muted)),
                            )
                          : ListView.separated(
                              itemCount: customers.length,
                              separatorBuilder: (_, __) =>
                                  const Divider(height: 1),
                              itemBuilder: (context, index) {
                                final customer = customers[index];
                                return _CustomerTile(
                                  customer: customer,
                                  onTap: () => _confirmCustomer(customer),
                                );
                              },
                            ),
                    ),
          ),
        ],
      ),
    );
  }
}

class _CustomerTile extends StatelessWidget {
  const _CustomerTile({required this.customer, required this.onTap});

  final PhoneOrderCustomer customer;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final palette = context.palette;
    final isApp = customer.source == PhoneOrderCustomerSource.app;
    return ListTile(
      key: Key('phone-order-customer-${customer.key}'),
      onTap: onTap,
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: CircleAvatar(
        backgroundColor:
            (isApp ? palette.accent : Colors.orange).withValues(alpha: 0.15),
        child: Icon(
          isApp ? Icons.phone_iphone_rounded : Icons.point_of_sale_rounded,
          color: isApp ? palette.accent : Colors.orange.shade800,
        ),
      ),
      title: Row(
        children: [
          Expanded(
            child: Text(customer.fullName ?? l10n.adminNoName,
                style: const TextStyle(fontWeight: FontWeight.w800)),
          ),
          if (customer.hasFujitsuCustomerCode) ...[
            const SizedBox(width: 6),
            // Absorb ListTile tap so copy still works without selecting.
            GestureDetector(
              onTap: () {},
              child: FujitsuCustomerCodeBadge(
                customer: customer,
                compact: true,
              ),
            ),
          ],
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(customer.phone ?? l10n.adminNoPhoneNumber,
              textDirection: TextDirection.ltr),
          Text(
            customer.address ?? l10n.phoneOrderNoAddress,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: palette.muted),
          ),
        ],
      ),
      trailing: Text(
        isApp ? l10n.phoneOrderAppCustomer : l10n.phoneOrderPosCustomer,
        style: TextStyle(fontSize: 11, color: palette.muted),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Products, cart and confirmation
// ---------------------------------------------------------------------------

class _OrderBuilder extends ConsumerStatefulWidget {
  const _OrderBuilder({required this.onPlaced, this.splitLayout = false});

  final ValueChanged<String>? onPlaced;
  final bool splitLayout;

  @override
  ConsumerState<_OrderBuilder> createState() => _OrderBuilderState();
}

/// Packaging filter chips beside «نتائج البحث» (multi-select OR).
enum _UnitPackFilter { piece, box, weight }

class _OrderBuilderState extends ConsumerState<_OrderBuilder> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _searchListController = ScrollController();
  Timer? _debounce;
  String _query = '';

  /// Stock scope: «المخزون الفعلي» / «كل الأصناف» / «الغير متوفر».
  var _stockScope = ProductSearchFilterMode.inStock;

  /// Independent «العروض» toggle (AND with stock / unit filters).
  var _offersOnly = false;

  /// Empty = «الكل»; otherwise OR across selected unit chips.
  final Set<_UnitPackFilter> _unitPacks = {};

  /// «سعر البيع»: exact retail price (±0.01); works with or without text.
  double? _exactPrice;

  /// The filters bar under the search field (collapsible, open by default).
  var _filtersExpanded = true;

  var _popupOpen = false;

  /// Highlighted cart line for keyboard nav when the search popup is closed.
  int _cartSelectedIndex = 0;

  /// Keyboard highlight in the product search results list.
  int _searchHighlightIndex = 0;
  List<Product> _visibleSearchProducts = const [];

  /// Staged +/- picks inside the search popup (not yet in the cart).
  final Map<String, StagedCartItem> _staged = {};

  /// Blocks a leaked Enter from the weight dialog from also submitting search.
  var _suppressSearchSubmit = false;

  /// «مراجعة وتأكيد» is on screen (one at a time).
  var _reviewOpen = false;

  /// The cart and delivery fee panel; closed, it is one summary line so the
  /// product results keep the height.
  bool _cartOpen = false;

  PhoneOrderProductQuery get _productQuery => (
        text: _query,
        category: null,
        filter: _stockScope,
        offersOnly: _offersOnly,
        exactPrice: _exactPrice,
      );

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleCartKey);
    WidgetsBinding.instance.addPostFrameCallback((_) => _restoreSearchFocus());
  }

  @override
  void deactivate() {
    ref.read(phoneOrderSearchOpenProvider.notifier).state = false;
    super.deactivate();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleCartKey);
    _debounce?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    _searchListController.dispose();
    super.dispose();
  }

  /// Search-list arrows/Enter while the popup is open; cart nav when closed.
  ///
  /// Global handler: ignored whenever a dialog (كارتة الصنف, review, …) sits
  /// above Reception, so their Enter never reaches the staging review.
  bool _handleCartKey(KeyEvent event) {
    if (!mounted || event is! KeyDownEvent) return false;
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    if (TopCountdownNotification.claimsKey(event)) return false;
    final key = event.logicalKey;
    final isEnter = key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter;
    if (isEnter && _staged.isNotEmpty) {
      // `+` cache waiting: Enter always reviews it (even a single item).
      if (_suppressSearchSubmit) return true;
      _suppressEnterBriefly();
      unawaited(_barcodeOrReview(_search.text.trim()));
      return true;
    }
    if (_popupOpen) return _handleSearchListKey(key);
    final lines = ref.read(phoneOrderControllerProvider).lines;
    if (lines.isEmpty) return false;

    void select(int index) {
      setState(() => _cartSelectedIndex = index.clamp(0, lines.length - 1));
    }

    if (key == LogicalKeyboardKey.arrowDown) {
      select(_cartSelectedIndex + 1);
      return true;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      select(_cartSelectedIndex - 1);
      return true;
    }

    final selected = lines[_cartSelectedIndex.clamp(0, lines.length - 1)];
    final controller = ref.read(phoneOrderControllerProvider.notifier);

    if (key == LogicalKeyboardKey.numpadAdd ||
        key == LogicalKeyboardKey.add ||
        (key == LogicalKeyboardKey.equal &&
            HardwareKeyboard.instance.isShiftPressed)) {
      _addProduct(context, ref, selected.product);
      return true;
    }
    if (key == LogicalKeyboardKey.numpadSubtract ||
        key == LogicalKeyboardKey.minus) {
      // Don't steal `-` while typing a search query.
      if (_search.text.trim().isNotEmpty && _searchFocus.hasFocus) {
        return false;
      }
      controller.remove(selected.product);
      return true;
    }
    if (key == LogicalKeyboardKey.delete) {
      if (selected.weightInGrams != null) {
        controller.setWeight(selected.product, 0);
      } else {
        controller.setQuantity(selected.product, 0);
      }
      setState(() {
        final nextLen = ref.read(phoneOrderControllerProvider).lines.length;
        _cartSelectedIndex =
            nextLen == 0 ? 0 : _cartSelectedIndex.clamp(0, nextLen - 1);
      });
      return true;
    }
    return false;
  }

  bool _handleSearchListKey(LogicalKeyboardKey key) {
    if (_visibleSearchProducts.isEmpty) return false;
    final last = _visibleSearchProducts.length - 1;
    if (key == LogicalKeyboardKey.arrowDown) {
      setState(() {
        _searchHighlightIndex = (_searchHighlightIndex + 1).clamp(0, last);
      });
      _scrollSearchHighlightIntoView();
      return true;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      setState(() {
        _searchHighlightIndex = (_searchHighlightIndex - 1).clamp(0, last);
      });
      _scrollSearchHighlightIntoView();
      return true;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final index = _searchHighlightIndex.clamp(0, last);
      _suppressSearchSubmit = true;
      unawaited(_openDetails(_visibleSearchProducts[index]));
      return true;
    }
    return false;
  }

  void _resetSearchHighlight() {
    _searchHighlightIndex = 0;
    if (_searchListController.hasClients) {
      _searchListController.jumpTo(0);
    }
  }

  void _scrollSearchHighlightIntoView() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_searchListController.hasClients) return;
      const itemExtent = 86.0;
      final target = (_searchHighlightIndex * itemExtent).clamp(
        0.0,
        _searchListController.position.maxScrollExtent,
      );
      _searchListController.animateTo(
        target,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
      );
    });
  }

  void _restoreSearchFocus() {
    if (!mounted) return;
    // Keep the search field ready whenever no dialog owns focus.
    if (ModalRoute.of(context)?.isCurrent != true) return;
    if (_searchFocus.hasFocus) return;
    _searchFocus.requestFocus();
  }

  /// Restore search focus after a weight/product dialog without letting the
  /// closing Enter also trigger [TextField.onSubmitted] / staged review.
  void _restoreSearchFocusAfterDialog() {
    _suppressSearchSubmit = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _restoreSearchFocus();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _suppressSearchSubmit = false;
      });
    });
  }

  void _setPopupOpen(bool open) {
    if (_popupOpen == open) {
      ref.read(phoneOrderSearchOpenProvider.notifier).state = open;
      return;
    }
    setState(() => _popupOpen = open);
    ref.read(phoneOrderSearchOpenProvider.notifier).state = open;
  }

  /// «سعر البيع» chip: asks for the price; an empty / invalid entry clears it.
  Future<void> _editExactPrice() async {
    final controller = TextEditingController(
      text: _exactPrice?.toStringAsFixed(2) ?? '',
    );
    final result = await showDialog<double?>(
      context: context,
      builder: (context) {
        void submit() =>
            Navigator.of(context).pop(parseSellingPrice(controller.text) ?? -1);
        return Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('بحث بسعر البيع'),
            content: TextField(
              key: const Key('phone-order-price-filter-field'),
              controller: controller,
              autofocus: true,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                hintText: 'مثال: 15 أو ١٥٫٥',
                suffixText: 'ج.م',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onSubmitted: (_) => submit(),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(-1),
                child: const Text('مسح'),
              ),
              FilledButton(
                key: const Key('phone-order-price-filter-apply'),
                onPressed: submit,
                child: const Text('تطبيق'),
              ),
            ],
          ),
        );
      },
    );
    controller.dispose();
    if (!mounted || result == null) {
      _restoreSearchFocus();
      return;
    }
    final price = result > 0 ? result : null;
    setState(() {
      _exactPrice = price;
      _resetSearchHighlight();
    });
    _setPopupOpen(price != null || _search.text.trim().isNotEmpty);
    _restoreSearchFocus();
  }

  /// Clears the search field / closes the popup.
  /// Staging is kept by default — cleared only after cart commit, explicit
  /// «إلغاء المحدد», or order/tab switch ([clearStaged]).
  void _dismissSearch({bool clearStaged = false}) {
    _debounce?.cancel();
    _search.clear();
    if (!mounted) return;
    setState(() {
      _query = '';
      _popupOpen = false;
      if (clearStaged) _staged.clear();
    });
    ref.read(phoneOrderSearchOpenProvider.notifier).state = false;
    WidgetsBinding.instance.addPostFrameCallback((_) => _restoreSearchFocus());
  }

  void _onChanged(String text) {
    _debounce?.cancel();
    final trimmed = text.trim();
    // Open / rebuild from the first character so previous-products
    // filtering updates immediately (network search stays debounced).
    // Never wipe [_staged] when the query changes or becomes empty.
    final open = trimmed.isNotEmpty || _exactPrice != null;
    setState(() {
      _popupOpen = open;
      if (trimmed.isEmpty) _query = '';
      _resetSearchHighlight();
    });
    ref.read(phoneOrderSearchOpenProvider.notifier).state = open;
    _debounce = Timer(PhoneOrderColumn.searchDebounce, () {
      if (mounted) setState(() => _query = trimmed);
    });
  }

  /// Blocks the TextField's own submit for the Enter the global handler
  /// already acted on (web delivers both).
  void _suppressEnterBriefly() {
    _suppressSearchSubmit = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_reviewOpen) _suppressSearchSubmit = false;
      });
    });
  }

  static final _barcodePattern = RegExp(r'^\d{6,}$');

  /// Enter with a non-empty `+` cache: a scanned barcode still goes straight
  /// to the cart; anything else opens «مراجعة وتأكيد الأصناف المحددة».
  Future<void> _barcodeOrReview(String code) async {
    if (_barcodePattern.hasMatch(code)) {
      try {
        final products = await ref.read(phoneOrderProductsProvider((
          text: code,
          category: null,
          filter: _stockScope,
          offersOnly: _offersOnly,
          exactPrice: null,
        )).future);
        final match =
            products.where((product) => product.barcode?.trim() == code);
        if (match.length == 1 && mounted) {
          await _pickProduct(match.single);
          return;
        }
      } catch (_) {
        // Fall through to the review.
      }
      if (!mounted) return;
    }
    await _openStagedReview();
  }

  /// Enter: staged review first; otherwise barcode → cart.
  Future<void> _onSubmitted(String text) async {
    if (_suppressSearchSubmit) return;
    if (TopCountdownNotification.suppressesSubmit) {
      _searchFocus.requestFocus();
      return;
    }
    if (_staged.isNotEmpty) {
      await _barcodeOrReview(text.trim());
      return;
    }
    final code = text.trim();
    _debounce?.cancel();
    setState(() => _query = code);
    _setPopupOpen(code.isNotEmpty);
    if (code.isEmpty) return;
    try {
      final products = await ref.read(phoneOrderProductsProvider((
        text: code,
        category: null,
        filter: _stockScope,
        offersOnly: _offersOnly,
        exactPrice: null,
      )).future);
      final match =
          products.where((product) => product.barcode?.trim() == code);
      if (match.length == 1 && mounted) {
        await _pickProduct(match.single);
      }
    } catch (_) {
      // The results list shows the error.
    }
  }

  Future<void> _openStagedReview() async {
    if (_staged.isEmpty || _reviewOpen) return;
    _reviewOpen = true;
    try {
      await _runStagedReview();
    } finally {
      _reviewOpen = false;
      if (mounted) _restoreSearchFocusAfterDialog();
    }
  }

  Future<void> _runStagedReview() async {
    final snapshot = {
      for (final e in _staged.entries)
        e.key: StagedCartItem(
          product: e.value.product,
          quantity: e.value.quantity,
          weightInGrams: e.value.weightInGrams,
          notes: e.value.notes,
        ),
    };
    final confirmed = await showStagedReviewDialog(context, staged: snapshot);
    if (!mounted) return;
    if (confirmed == null) {
      // «رجوع» — keep staging intact.
      _restoreSearchFocus();
      return;
    }
    final controller = ref.read(phoneOrderControllerProvider.notifier);
    for (final item in confirmed.values) {
      if (item.weightInGrams != null) {
        controller.setWeight(
          item.product,
          item.weightInGrams!,
          notes: item.notes,
        );
      } else {
        controller.addQuantity(
          item.product,
          item.quantity,
          notes: item.notes,
        );
      }
    }
    // Commit → clear staging + search.
    _dismissSearch(clearStaged: true);
  }

  /// `+` in the search list: stage only — keep popup open.
  void _stageInc(Product product) {
    setState(() {
      final existing = _staged[product.id];
      if (product.isWeightBased) {
        final grams = existing?.weightInGrams ?? 0;
        final next = WeightOptions.nextAdmin(
          grams,
          maxGramsLimit: WeightOptions.adminMaxGrams,
        );
        _staged[product.id] = StagedCartItem(
          product: product,
          weightInGrams: next,
          notes: existing?.notes,
        );
      } else {
        final qty = (existing?.quantity ?? 0) + 1;
        if (qty > PhoneOrderState.maxQuantity) return;
        _staged[product.id] = StagedCartItem(
          product: product,
          quantity: qty,
          notes: existing?.notes,
        );
      }
    });
    _restoreSearchFocus();
  }

  /// «إلغاء وحذف المنتجات المعلّقة» — drop the `+` cache, cart untouched.
  void _clearStaged() {
    if (_staged.isEmpty) return;
    setState(_staged.clear);
    _restoreSearchFocus();
  }

  /// `-` in the search list: decrement staged only.
  void _stageDec(Product product) {
    final existing = _staged[product.id];
    if (existing == null) return;
    setState(() {
      if (existing.weightInGrams != null) {
        final prev = WeightOptions.previousAdmin(existing.weightInGrams!);
        if (prev <= 0) {
          _staged.remove(product.id);
        } else {
          existing.weightInGrams = prev;
        }
      } else if (existing.quantity <= 1) {
        _staged.remove(product.id);
      } else {
        existing.quantity -= 1;
      }
    });
    _restoreSearchFocus();
  }

  /// Barcode Enter with a single exact match: add and clear search.
  Future<void> _pickProduct(Product product) async {
    await _addProduct(context, ref, product);
    if (!mounted) return;
    // Keep staged cache; suppress the Enter that may have closed a weight sheet.
    _suppressSearchSubmit = true;
    _dismissSearch(clearStaged: false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _suppressSearchSubmit = false;
      });
    });
  }

  /// Single tap opens the detail card. Unit and weight confirms both go
  /// straight into the cart (no review) and leave the `+` cache untouched.
  Future<void> _openDetails(Product product) async {
    String? cartNotes;
    int? cartGrams;
    int? cartQty;
    for (final line in ref.read(phoneOrderControllerProvider).lines) {
      if (line.product.id == product.id) {
        cartNotes = line.notes;
        cartGrams = line.weightInGrams;
        cartQty = line.quantity;
        break;
      }
    }
    void clearSearchAfterAdd() {
      _debounce?.cancel();
      _search.clear();
      if (!mounted) return;
      setState(() {
        _query = '';
        _popupOpen = false;
      });
      ref.read(phoneOrderSearchOpenProvider.notifier).state = false;
    }

    final controller = ref.read(phoneOrderControllerProvider.notifier);
    await showProductDetailsDialog(
      context,
      product: product,
      initialNotes: cartNotes,
      initialGrams: cartGrams,
      initialQuantity: cartQty,
      // The card edits the cart line's absolute amount, like the cart editor.
      onAddQuantity: (quantity, notes) {
        controller.setQuantity(product, quantity, notes: notes);
        clearSearchAfterAdd();
      },
      onConfirmWeight: (grams, notes) {
        controller.setWeight(product, grams, notes: notes);
        clearSearchAfterAdd();
      },
    );
    if (!mounted) return;
    _restoreSearchFocusAfterDialog();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final palette = context.palette;
    final state = ref.watch(phoneOrderControllerProvider);
    final customer = state.customer!;

    ref.listen(phoneOrderDismissSearchProvider, (prev, next) {
      // Order/tab switch — wipe staging with the search session.
      if (prev != next) _dismissSearch(clearStaged: true);
    });

    final historyAsync =
        ref.watch(phoneOrderCustomerHistoryProvider(customer.key));

    bool matchesUnitPack(Product product) {
      if (_unitPacks.isEmpty) return true;
      return (_unitPacks.contains(_UnitPackFilter.piece) &&
              product.isPieceUnit) ||
          (_unitPacks.contains(_UnitPackFilter.box) && product.isBoxUnit) ||
          (_unitPacks.contains(_UnitPackFilter.weight) &&
              product.isWeightBased);
    }

    Widget productTile(Product product) {
      final staged = _staged[product.id];
      final countLabel = switch (staged) {
        StagedCartItem(:final weightInGrams?) =>
          WeightOptions.compactLabel(weightInGrams),
        StagedCartItem(:final quantity) => '$quantity',
        null => '0',
      };
      return StaffProductSearchTile(
        product: product,
        quantityLabel: countLabel,
        inCart: staged != null,
        // Single tap on the row body opens the card / weight picker.
        // +/- IconButtons keep their own handlers and do not open it.
        openOnDoubleTap: false,
        keyPrefix: 'phone-order',
        showZeroStockInRed: _stockScope == ProductSearchFilterMode.allItems ||
            _stockScope == ProductSearchFilterMode.outOfStock,
        onAdd: () => _stageInc(product),
        onOpen: () => _openDetails(product),
        onRemove: () => _stageDec(product),
      );
    }

    bool matchesSearchFilters(Product product) {
      switch (_stockScope) {
        case ProductSearchFilterMode.inStock:
          if (!product.isActive || product.stockQuantity <= 0) return false;
        case ProductSearchFilterMode.outOfStock:
          if (product.stockQuantity > 0) return false;
        case ProductSearchFilterMode.allItems:
        case ProductSearchFilterMode.offers:
          break;
      }
      if (_offersOnly && !product.hasActiveOffer) return false;
      final price = _exactPrice;
      if (price != null && (product.price - price).abs() >= 0.01) {
        return false;
      }
      return matchesUnitPack(product);
    }

    List<Product> previousMatches(String q) {
      final history = historyAsync.valueOrNull;
      final needle = q.trim();
      // From the first character: normalized Arabic substring match.
      if (history == null ||
          history.mostRecent.isEmpty ||
          (needle.isEmpty && _exactPrice == null)) {
        return const [];
      }
      // Live catalog rows (price / stock / offer / image), so both lists
      // render the same data.
      final catalog = ref.read(productsLocalCacheProvider);
      final liveById = catalog.isReady
          ? {for (final p in catalog.products) p.id: p}
          : const <String, Product>{};
      return [
        for (final item in history.mostRecent)
          if (needle.isEmpty ||
              arabicSearchContains(item.product.name, needle) ||
              arabicSearchContains(item.product.barcode ?? '', needle))
            if (liveById[item.product.id] ?? item.product
                case final product when matchesSearchFilters(product))
              product,
      ];
    }

    void toggleUnitPack(_UnitPackFilter? value) {
      setState(() {
        if (value == null) {
          _unitPacks.clear();
        } else if (!_unitPacks.remove(value)) {
          _unitPacks.add(value);
        }
        _resetSearchHighlight();
      });
      _restoreSearchFocus();
    }

    Widget filterChip({
      required Key key,
      required String label,
      required bool selected,
      required VoidCallback onTap,
      Color? selectedColor,
    }) {
      final color = selectedColor ?? palette.accent;
      return FilterChip(
        key: key,
        label: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w800,
            color: selected ? Colors.white : null,
          ),
        ),
        selected: selected,
        showCheckmark: false,
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        labelPadding: const EdgeInsets.symmetric(horizontal: 2),
        selectedColor: color,
        onSelected: (_) => onTap(),
      );
    }

    Widget searchPopup() {
      // Always use the live field text so 1-char typing filters immediately.
      final typed = _search.text.trim();
      final prev = previousMatches(typed);
      return Material(
        key: const Key('phone-order-search-popup'),
        elevation: 14,
        shadowColor: Colors.black54,
        color: palette.card,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 4, 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: Text(
                      'نتائج البحث',
                      style: TextStyle(fontWeight: FontWeight.w900),
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Spacer(),
                  IconButton(
                    key: const Key('phone-order-products-refresh'),
                    tooltip: 'تحديث أسعار ومخزون المنتجات',
                    visualDensity: VisualDensity.compact,
                    onPressed: () async {
                      final messenger = ScaffoldMessenger.of(context);
                      try {
                        await ref
                            .read(productsLocalCacheProvider)
                            .ensureLoaded(forceRefresh: true);
                        ref.invalidate(phoneOrderProductsProvider);
                        if (!context.mounted) return;
                        messenger
                          ..hideCurrentSnackBar()
                          ..showSnackBar(const SnackBar(
                            content: Text('تم تحديث قائمة المنتجات'),
                          ));
                      } catch (error) {
                        if (!context.mounted) return;
                        messenger
                          ..hideCurrentSnackBar()
                          ..showSnackBar(SnackBar(
                            backgroundColor: AppColors.secondary,
                            content: Text('تعذر تحديث المنتجات: $error'),
                          ));
                      }
                    },
                    icon: const Icon(Icons.sync_rounded),
                  ),
                  IconButton(
                    key: const Key('phone-order-search-dismiss'),
                    tooltip: 'إغلاق',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _dismissSearch(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // RTL: first child is on the right — previous products.
                  Expanded(
                    flex: 4,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
                          child: Text(
                            'المنتجات السابقة للعميل',
                            style: TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 13,
                              color: palette.muted,
                            ),
                          ),
                        ),
                        Expanded(
                          child: historyAsync.isLoading
                              ? const Center(child: CircularProgressIndicator())
                              : prev.isEmpty
                                  ? Center(
                                      child: Text(
                                        'لا توجد مشتريات مطابقة',
                                        style: TextStyle(color: palette.muted),
                                      ),
                                    )
                                  : ListView.separated(
                                      key: const Key(
                                          'phone-order-previous-products'),
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 6),
                                      itemCount: prev.length,
                                      separatorBuilder: (_, __) =>
                                          const Divider(height: 1),
                                      itemBuilder: (context, i) =>
                                          productTile(prev[i]),
                                    ),
                        ),
                      ],
                    ),
                  ),
                  VerticalDivider(width: 1, color: palette.border),
                  // Main catalog results (left in RTL).
                  Expanded(
                    flex: 6,
                    child: _query.isEmpty && _exactPrice == null
                        ? Center(
                            child: Text(
                              'جاري البحث…',
                              style: TextStyle(color: palette.muted),
                            ),
                          )
                        : ref
                            .watch(phoneOrderProductsProvider(_productQuery))
                            .when(
                              loading: () => const Center(
                                  child: CircularProgressIndicator()),
                              error: (error, _) => Center(
                                child:
                                    Text('$error', textAlign: TextAlign.center),
                              ),
                              data: (products) {
                                final filtered = [
                                  for (final p in products)
                                    if (matchesUnitPack(p)) p,
                                ];
                                if (filtered.isEmpty) {
                                  return Center(
                                    child: Text(l10n.phoneOrderNoProducts,
                                        style: TextStyle(color: palette.muted)),
                                  );
                                }
                                return ListView.separated(
                                  key: const Key('phone-order-products'),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 6, vertical: 4),
                                  itemCount: filtered.length,
                                  separatorBuilder: (_, __) =>
                                      const Divider(height: 1),
                                  itemBuilder: (context, index) =>
                                      productTile(filtered[index]),
                                );
                              },
                            ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final showClear = _popupOpen || _search.text.trim().isNotEmpty;

    final searchField = Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 2),
      child: TextField(
        key: const Key('phone-order-product-search'),
        controller: _search,
        focusNode: _searchFocus,
        autofocus: true,
        enabled: true,
        readOnly: false,
        enableInteractiveSelection: true,
        onChanged: _onChanged,
        onSubmitted: _onSubmitted,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: l10n.phoneOrderProductSearchHint,
          prefixIcon: const Icon(Icons.qr_code_scanner_rounded),
          suffixIcon: showClear
              ? TextButton(
                  key: const Key('phone-order-search-clear'),
                  onPressed: () => _dismissSearch(),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text(
                    'مسح',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                )
              : null,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );

    final price = _exactPrice;
    final filtersBar = Padding(
      padding: const EdgeInsets.fromLTRB(10, 2, 4, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: !_filtersExpanded
                ? Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'الفلاتر',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: palette.muted,
                      ),
                    ),
                  )
                : Wrap(
                    key: const Key('phone-order-filter-bar'),
                    spacing: 4,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      filterChip(
                        key: const Key('phone-order-filter-in-stock'),
                        label: 'المخزون الفعلي',
                        selected: _stockScope == ProductSearchFilterMode.inStock,
                        onTap: () {
                          setState(() =>
                              _stockScope = ProductSearchFilterMode.inStock);
                          _restoreSearchFocus();
                        },
                      ),
                      filterChip(
                        key: const Key('phone-order-filter-all-items'),
                        label: 'كل الأصناف',
                        selected:
                            _stockScope == ProductSearchFilterMode.allItems,
                        onTap: () {
                          setState(() =>
                              _stockScope = ProductSearchFilterMode.allItems);
                          _restoreSearchFocus();
                        },
                      ),
                      filterChip(
                        key: const Key('phone-order-filter-out-of-stock'),
                        label: 'الغير متوفر',
                        selected:
                            _stockScope == ProductSearchFilterMode.outOfStock,
                        selectedColor: Colors.red.shade600,
                        onTap: () {
                          setState(() => _stockScope =
                              ProductSearchFilterMode.outOfStock);
                          _restoreSearchFocus();
                        },
                      ),
                      filterChip(
                        key: const Key('phone-order-filter-offers'),
                        label: 'العروض',
                        selected: _offersOnly,
                        selectedColor: Colors.red.shade700,
                        onTap: () {
                          setState(() => _offersOnly = !_offersOnly);
                          _restoreSearchFocus();
                        },
                      ),
                      filterChip(
                        key: const Key('phone-order-filter-price'),
                        label: price == null
                            ? 'سعر البيع'
                            : 'سعر: ${price.toStringAsFixed(2)} ×',
                        selected: price != null,
                        selectedColor: const Color(0xFF0F766E),
                        onTap: _editExactPrice,
                      ),
                      filterChip(
                        key: const Key('phone-order-unit-filter-all'),
                        label: 'الكل',
                        selected: _unitPacks.isEmpty,
                        onTap: () => toggleUnitPack(null),
                      ),
                      filterChip(
                        key: const Key('phone-order-unit-filter-piece'),
                        label: 'قطعة',
                        selected: _unitPacks.contains(_UnitPackFilter.piece),
                        onTap: () => toggleUnitPack(_UnitPackFilter.piece),
                      ),
                      filterChip(
                        key: const Key('phone-order-unit-filter-box'),
                        label: 'علبة',
                        selected: _unitPacks.contains(_UnitPackFilter.box),
                        onTap: () => toggleUnitPack(_UnitPackFilter.box),
                      ),
                      filterChip(
                        key: const Key('phone-order-unit-filter-weight'),
                        label: 'وزن',
                        selected: _unitPacks.contains(_UnitPackFilter.weight),
                        onTap: () => toggleUnitPack(_UnitPackFilter.weight),
                      ),
                    ],
                  ),
          ),
          IconButton(
            key: const Key('phone-order-filters-toggle'),
            tooltip: _filtersExpanded ? 'إخفاء الفلاتر' : 'إظهار الفلاتر',
            visualDensity: VisualDensity.compact,
            onPressed: () =>
                setState(() => _filtersExpanded = !_filtersExpanded),
            icon: Icon(
              _filtersExpanded
                  ? Icons.expand_less_rounded
                  : Icons.expand_more_rounded,
            ),
          ),
        ],
      ),
    );

    // Wide layout: cart is the center base; product search overlays it.
    if (widget.splitLayout) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          searchField,
          filtersBar,
          const SizedBox(height: 4),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                _CartPanel(
                  open: true,
                  alwaysOpen: true,
                  onToggle: () {},
                  onPlaced: widget.onPlaced,
                  title: 'سلة العميل',
                  selectedIndex: _cartSelectedIndex,
                  keyboardNavEnabled: !_popupOpen,
                  onSelectedIndexChanged: (i) =>
                      setState(() => _cartSelectedIndex = i),
                  stagedItems: _staged.values.toList(growable: false),
                  onReviewStaged: _openStagedReview,
                  onClearStaged: _clearStaged,
                ),
                if (_popupOpen)
                  Positioned.fill(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
                      child: searchPopup(),
                    ),
                  ),
              ],
            ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        searchField,
        filtersBar,
        const SizedBox(height: 4),
        Expanded(
          child: _popupOpen
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
                  child: searchPopup(),
                )
              : Center(
                  child: Text(l10n.phoneOrderSearchProductsPrompt,
                      style: TextStyle(color: palette.muted)),
                ),
        ),
        _CartPanel(
          open: _cartOpen,
          onToggle: () => setState(() => _cartOpen = !_cartOpen),
          onPlaced: widget.onPlaced,
          selectedIndex: _cartSelectedIndex,
          keyboardNavEnabled: !_popupOpen,
          onSelectedIndexChanged: (i) => setState(() => _cartSelectedIndex = i),
          stagedItems: _staged.values.toList(growable: false),
          onReviewStaged: _openStagedReview,
          onClearStaged: _clearStaged,
        ),
      ],
    );
  }
}

enum _PendingStagedAction { review, discard, back }

/// «إتمام الطلب» while the `+` cache still holds items not in the cart.
Future<_PendingStagedAction?> _showPendingStagedDialog(
  BuildContext context,
  List<StagedCartItem> staged,
) {
  const maxListed = 6;
  return showDialog<_PendingStagedAction>(
    context: context,
    builder: (dialogContext) {
      final palette = dialogContext.palette;
      return Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          key: const Key('phone-order-pending-staged-dialog'),
          icon: Icon(Icons.warning_amber_rounded,
              color: Colors.orange.shade700, size: 34),
          title: const Text(
            'يوجد منتجات في الكاش لم تُضف للسلة بعد',
            textAlign: TextAlign.center,
            style: TextStyle(fontWeight: FontWeight.w900, fontSize: 17),
          ),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'لديك (${staged.length}) صنف معلّق لم يتم إنزاله في السلة. '
                  'راجعها وأنزلها في السلة أو احذفها قبل إتمام الطلب.',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 10),
                for (final item in staged.take(maxListed))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(children: [
                      Icon(Icons.circle, size: 6, color: palette.muted),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          item.product.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        item.quantityLabel,
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ]),
                  ),
                if (staged.length > maxListed)
                  Text(
                    '… و${staged.length - maxListed} أصناف أخرى',
                    style: TextStyle(color: palette.muted, fontSize: 12),
                  ),
              ],
            ),
          ),
          actionsAlignment: MainAxisAlignment.center,
          actionsOverflowButtonSpacing: 6,
          actions: [
            FilledButton.icon(
              key: const Key('phone-order-pending-review'),
              autofocus: true,
              onPressed: () =>
                  Navigator.of(dialogContext).pop(_PendingStagedAction.review),
              icon: const Icon(Icons.playlist_add_check_rounded),
              label: const Text('مراجعة وإنزال في السلة'),
            ),
            OutlinedButton.icon(
              key: const Key('phone-order-pending-discard'),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.red.shade700,
                side: BorderSide(color: Colors.red.shade300),
              ),
              onPressed: () =>
                  Navigator.of(dialogContext).pop(_PendingStagedAction.discard),
              icon: const Icon(Icons.delete_sweep_rounded),
              label: const Text('إلغاء وحذف المنتجات المعلّقة'),
            ),
            TextButton(
              key: const Key('phone-order-pending-back'),
              onPressed: () =>
                  Navigator.of(dialogContext).pop(_PendingStagedAction.back),
              child: const Text('رجوع'),
            ),
          ],
        ),
      );
    },
  );
}

/// Empty customer slot after detach — cart stays below.
class _EmptyCustomerSlot extends StatelessWidget {
  const _EmptyCustomerSlot();

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      key: const Key('phone-order-empty-customer'),
      padding: const EdgeInsetsDirectional.fromSTEB(10, 6, 10, 6),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        children: [
          Icon(Icons.person_add_alt_1_rounded, color: palette.muted, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'اختر / إضافة عميل',
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 13,
                color: palette.muted,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The caller (name, phone, address) in one compact bar, with the button
/// for their usual and past purchases. When the customer has multiple
/// addresses, shows a one-click switcher that also refreshes delivery fee.
class _LockedCustomer extends ConsumerStatefulWidget {
  const _LockedCustomer({
    required this.customer,
    required this.onChange,
    required this.onRemove,
    required this.onEdit,
    required this.onShowHistory,
    required this.onSelectAddress,
    this.isSupplemental = false,
    this.readOnly = false,
    this.compact = false,
  });

  final PhoneOrderCustomer customer;
  final VoidCallback onChange;
  final VoidCallback onRemove;
  final VoidCallback? onEdit;
  final VoidCallback onShowHistory;
  final Future<void> Function(PhoneOrderCustomer updated) onSelectAddress;
  final bool isSupplemental;
  final bool readOnly;
  final bool compact;

  @override
  ConsumerState<_LockedCustomer> createState() => _LockedCustomerState();
}

class _LockedCustomerState extends ConsumerState<_LockedCustomer> {
  List<PhoneOrderCustomerAddress> _addresses = const [];
  var _loadingAddresses = false;

  PhoneOrderCustomer get customer => widget.customer;
  bool get compact => widget.compact;
  bool get isSupplemental => widget.isSupplemental;
  bool get readOnly => widget.readOnly;

  @override
  void initState() {
    super.initState();
    _loadAddresses();
  }

  @override
  void didUpdateWidget(covariant _LockedCustomer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.customer.key != widget.customer.key ||
        oldWidget.customer.selectedAddressId !=
            widget.customer.selectedAddressId) {
      _loadAddresses();
    }
  }

  Future<void> _loadAddresses() async {
    setState(() => _loadingAddresses = true);
    try {
      final details = await ref
          .read(phoneOrdersRepositoryProvider)
          .fetchCustomerDetails(widget.customer);
      if (!mounted) return;
      setState(() {
        _addresses = details.addresses;
        _loadingAddresses = false;
      });
      // First lock: bind the primary (or first) address so orders carry
      // the exact fujitsu_address_id without opening «بيانات العميل».
      final needsBind = customer.selectedAddressId == null ||
          customer.fujitsuAddressId == null;
      if (needsBind && details.addresses.isNotEmpty) {
        final primary =
            details.addresses.where((a) => a.isPrimary).firstOrNull ??
                details.addresses.first;
        final sameAddress =
            (customer.address ?? '').trim() == primary.address.trim() ||
                customer.selectedAddressId == primary.id;
        if (!sameAddress ||
            customer.fujitsuAddressId != primary.fujitsuAddressId) {
          await _switchAddress(primary);
        }
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _addresses = [
          if ((widget.customer.address ?? '').trim().isNotEmpty)
            PhoneOrderCustomerAddress(
              id: widget.customer.selectedAddressId ?? 'legacy',
              address: widget.customer.address!,
              zone: widget.customer.zone,
              fujitsuZoneId: widget.customer.fujitsuZoneId,
              fujitsuAddressId: widget.customer.fujitsuAddressId,
              isPrimary: true,
            ),
        ];
        _loadingAddresses = false;
      });
    }
  }

  Future<void> _switchAddress(PhoneOrderCustomerAddress addr) async {
    final updated = customer.copyWith(
      address: addr.address,
      zone: addr.zone,
      fujitsuZoneId: addr.fujitsuZoneId,
      fujitsuAddressId: addr.fujitsuAddressId,
      clearFujitsuAddressId: addr.fujitsuAddressId == null,
      selectedAddressId: addr.id,
    );
    await widget.onSelectAddress(updated);
  }

  bool _canDeleteAddress(PhoneOrderCustomerAddress addr) =>
      _addresses.where((a) => !a.fromAppAddresses).length > 1 &&
      !addr.fromAppAddresses &&
      int.tryParse(addr.id) != null;

  Future<void> _deleteAddress(PhoneOrderCustomerAddress addr) async {
    final addressId = int.tryParse(addr.id);
    if (addressId == null || !_canDeleteAddress(addr)) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          key: const Key('phone-order-delete-address-dialog'),
          title: const Text('حذف العنوان'),
          content: Text('هل أنت متأكد من حذف هذا العنوان؟\n\n${addr.address}'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('phone-order-delete-address-confirm'),
              style: FilledButton.styleFrom(
                backgroundColor: Colors.red.shade700,
              ),
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('حذف العنوان'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final wasSelected = customer.selectedAddressId == addr.id ||
        (customer.selectedAddressId == null && addr.isPrimary);
    try {
      final promotedId = await ref
          .read(phoneOrdersRepositoryProvider)
          .softDeleteCustomerAddress(
            posCustomerId: customer.posCustomerId,
            userId: customer.userId,
            addressId: addressId,
            deletedBy: ref.read(staffSessionProvider)?.name,
          );
      if (!mounted) return;
      final details = await ref
          .read(phoneOrdersRepositoryProvider)
          .fetchCustomerDetails(customer);
      if (!mounted) return;
      setState(() => _addresses = details.addresses);
      if (wasSelected && details.addresses.isNotEmpty) {
        final next = details.addresses
                .where((a) => a.id == promotedId)
                .firstOrNull ??
            details.addresses.where((a) => a.isPrimary).firstOrNull ??
            details.addresses.first;
        await _switchAddress(next);
      }
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(
          backgroundColor: AppColors.success,
          content: Text('تم حذف العنوان'),
        ));
    } catch (error) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          backgroundColor: AppColors.secondary,
          content: Text(error.toString().contains('last_address')
              ? 'لا يمكن حذف العنوان الوحيد للعميل'
              : 'تعذّر حذف العنوان: $error'),
        ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final palette = context.palette;
    final place = [customer.address, customer.zone]
        .whereType<String>()
        .where((part) => part.trim().isNotEmpty)
        .join(' - ');
    final phones = CustomerPhone.formatPhones(customer.phoneSlots, empty: '');
    final iconSize = compact ? 18.0 : 22.0;
    final multi = _addresses.length > 1;
    final selectedIndex = () {
      final id = customer.selectedAddressId;
      if (id != null) {
        final i = _addresses.indexWhere((a) => a.id == id);
        if (i >= 0) return i;
      }
      final byFujitsu = customer.fujitsuAddressId;
      if (byFujitsu != null) {
        final i = _addresses.indexWhere((a) => a.fujitsuAddressId == byFujitsu);
        if (i >= 0) return i;
      }
      final primary = _addresses.indexWhere((a) => a.isPrimary);
      return primary >= 0 ? primary : 0;
    }();

    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: const Key('phone-order-locked-customer'),
        onTap: widget.onEdit,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          margin: compact
              ? EdgeInsets.zero
              : const EdgeInsets.fromLTRB(10, 8, 10, 4),
          padding: EdgeInsetsDirectional.fromSTEB(
              compact ? 8 : 10, compact ? 4 : 6, 2, compact ? 4 : 6),
          decoration: BoxDecoration(
            color: palette.accent.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: palette.accent.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              Icon(Icons.person_pin_rounded,
                  color: palette.accent, size: iconSize),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text.rich(
                            TextSpan(children: [
                              TextSpan(
                                text: customer.fullName ?? l10n.adminNoName,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: compact ? 14 : 15,
                                  color: const Color(0xFF111827),
                                  height: 1.25,
                                ),
                              ),
                              TextSpan(
                                text: '  •  ',
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: compact ? 13 : 13.5,
                                  color: const Color(0xFF111827),
                                ),
                              ),
                              TextSpan(
                                text: phones.isEmpty
                                    ? l10n.adminNoPhoneNumber
                                    : phones,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: compact ? 13 : 13.5,
                                  color: const Color(0xFF111827),
                                  height: 1.25,
                                ),
                              ),
                            ]),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (customer.hasFujitsuCustomerCode) ...[
                          const SizedBox(width: 6),
                          GestureDetector(
                            onTap: () {},
                            child: FujitsuCustomerCodeBadge(
                              customer: customer,
                              compact: compact,
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (multi && !readOnly)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: GestureDetector(
                          // Keep banner onTap from swallowing the switcher.
                          onTap: () {},
                          child: _AddressSwitcher(
                            addresses: _addresses,
                            selectedIndex:
                                selectedIndex.clamp(0, _addresses.length - 1),
                            loading: _loadingAddresses,
                            onSelected: _switchAddress,
                            canDelete: _canDeleteAddress,
                            onDelete: _deleteAddress,
                          ),
                        ),
                      )
                    else
                      Text(
                        place.isEmpty ? l10n.phoneOrderNoAddress : place,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: compact ? 12 : 12.5,
                          fontWeight: FontWeight.w600,
                          color: const Color(0xFF111827),
                          height: 1.25,
                        ),
                      ),
                  ],
                ),
              ),
              if (isSupplemental)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 4),
                  child: Chip(
                    key: const Key('phone-order-supplemental-badge'),
                    label: const Text('طلب ملحق',
                        style: TextStyle(
                            fontSize: 11, fontWeight: FontWeight.w800)),
                    visualDensity: VisualDensity.compact,
                    backgroundColor: Colors.orange.shade100,
                    side: BorderSide(color: Colors.orange.shade400),
                    padding: EdgeInsets.zero,
                  ),
                ),
              if (!readOnly) ...[
                IconButton(
                  key: const Key('phone-order-customer-history'),
                  tooltip: 'مشتريات العميل المعتادة والسابقة',
                  visualDensity: VisualDensity.compact,
                  constraints: compact
                      ? const BoxConstraints.tightFor(width: 34, height: 34)
                      : null,
                  onPressed: widget.onShowHistory,
                  icon: Icon(Icons.history_rounded,
                      color: palette.accent, size: iconSize),
                ),
                IconButton(
                  key: const Key('phone-order-edit-customer'),
                  tooltip: 'بيانات العميل',
                  visualDensity: VisualDensity.compact,
                  constraints: compact
                      ? const BoxConstraints.tightFor(width: 34, height: 34)
                      : null,
                  onPressed: widget.onEdit,
                  icon: Icon(Icons.edit_rounded,
                      color: palette.accent, size: iconSize),
                ),
                IconButton(
                  key: const Key('phone-order-change-customer'),
                  tooltip: l10n.phoneOrderChangeCustomer,
                  visualDensity: VisualDensity.compact,
                  constraints: compact
                      ? const BoxConstraints.tightFor(width: 34, height: 34)
                      : null,
                  onPressed: widget.onChange,
                  icon: Icon(Icons.swap_horiz_rounded,
                      color: palette.accent, size: iconSize),
                ),
                IconButton(
                  key: const Key('phone-order-remove-customer'),
                  tooltip: 'إزالة العميل',
                  visualDensity: VisualDensity.compact,
                  constraints: compact
                      ? const BoxConstraints.tightFor(width: 34, height: 34)
                      : null,
                  style: IconButton.styleFrom(
                    foregroundColor: Colors.red.shade700,
                    hoverColor: Colors.red.shade100,
                  ),
                  onPressed: widget.onRemove,
                  icon: Icon(
                    Icons.person_remove_rounded,
                    color: Colors.red.shade700,
                    size: 20,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact multi-address dropdown on the locked-customer banner.
class _AddressSwitcher extends StatelessWidget {
  const _AddressSwitcher({
    required this.addresses,
    required this.selectedIndex,
    required this.onSelected,
    required this.canDelete,
    required this.onDelete,
    this.loading = false,
  });

  final List<PhoneOrderCustomerAddress> addresses;
  final int selectedIndex;
  final Future<void> Function(PhoneOrderCustomerAddress addr) onSelected;
  final bool Function(PhoneOrderCustomerAddress addr) canDelete;
  final Future<void> Function(PhoneOrderCustomerAddress addr) onDelete;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final current = addresses[selectedIndex.clamp(0, addresses.length - 1)];
    final label = 'العنوان (${selectedIndex + 1} من ${addresses.length}) ▾';
    return SizedBox(
      width: double.infinity,
      child: PopupMenuButton<int>(
        key: const Key('phone-order-address-switcher'),
        tooltip: 'تبديل عنوان التوصيل',
        padding: EdgeInsets.zero,
        onSelected: (i) {
          if (i == selectedIndex) return;
          onSelected(addresses[i]);
        },
        itemBuilder: (context) => [
          for (var i = 0; i < addresses.length; i++)
            PopupMenuItem<int>(
              key: Key('phone-order-address-option-$i'),
              value: i,
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  i == selectedIndex
                      ? Icons.radio_button_checked
                      : Icons.radio_button_off,
                  size: 18,
                  color: palette.accent,
                ),
                title: Text(
                  addresses[i].address,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
                subtitle: Text(
                  [
                    if ((addresses[i].zone ?? '').isNotEmpty)
                      addresses[i].zone!,
                    if (addresses[i].isPrimary) 'افتراضي',
                  ].join(' • '),
                  style: TextStyle(fontSize: 11, color: palette.muted),
                ),
                trailing: IconButton(
                  key: Key('phone-order-address-delete-$i'),
                  tooltip: canDelete(addresses[i])
                      ? 'حذف العنوان'
                      : 'لا يمكن حذف العنوان الوحيد',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.delete_outline_rounded, size: 20),
                  color: Colors.red.shade700,
                  onPressed: canDelete(addresses[i])
                      ? () {
                          Navigator.of(context).pop();
                          onDelete(addresses[i]);
                        }
                      : null,
                ),
              ),
            ),
        ],
        child: Row(
          children: [
            Expanded(
              child: Text(
                current.displayLine,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF111827),
                  height: 1.25,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Container(
              key: const Key('phone-order-address-switcher-pill'),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: palette.accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(999),
                border:
                    Border.all(color: palette.accent.withValues(alpha: 0.35)),
              ),
              child: Text(
                loading ? '…' : label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  color: palette.accent,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The bottom bar: always the cart count, the total and «تأكيد وتسجيل الطلب»;
/// opened, also the cart lines and the delivery fee.
class _CartPanel extends ConsumerStatefulWidget {
  const _CartPanel({
    required this.open,
    required this.onToggle,
    required this.onPlaced,
    this.alwaysOpen = false,
    this.title,
    this.selectedIndex = 0,
    this.keyboardNavEnabled = false,
    this.onSelectedIndexChanged,
    this.stagedItems = const [],
    this.onReviewStaged,
    this.onClearStaged,
  });

  /// Cart lines shown before the list scrolls (collapsible bar mode).
  static const maxLinesHeight = 180.0;

  static final _fees = [
    0.0,
    for (final bracket in DeliveryPricing.brackets) bracket.fee,
  ];

  final bool open;
  final bool alwaysOpen;
  final VoidCallback onToggle;
  final ValueChanged<String>? onPlaced;

  /// Optional header shown in the always-open center cart.
  final String? title;

  /// Keyboard / click highlight in «سلة العميل».
  final int selectedIndex;
  final bool keyboardNavEnabled;
  final ValueChanged<int>? onSelectedIndexChanged;

  /// `+` cache not yet in the cart — blocks «إتمام الطلب» until resolved.
  final List<StagedCartItem> stagedItems;
  final Future<void> Function()? onReviewStaged;
  final VoidCallback? onClearStaged;

  @override
  ConsumerState<_CartPanel> createState() => _CartPanelState();
}

class _CartPanelState extends ConsumerState<_CartPanel> {
  /// Delivery-fee chips + line totals; grand total & confirm stay visible.
  var _feesExpanded = true;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final palette = context.palette;
    final expanded = widget.alwaysOpen || widget.open;
    final state = ref.watch(phoneOrderControllerProvider);
    final controller = ref.read(phoneOrderControllerProvider.notifier);
    void onAdd(Product product) => _addProduct(context, ref, product);
    void onRemove(Product product) => controller.remove(product);
    void onDelete(PhoneOrderLine line) {
      if (line.weightInGrams != null) {
        controller.setWeight(line.product, 0);
      } else {
        controller.setQuantity(line.product, 0);
      }
    }

    void onFee(double fee) => controller.setDeliveryFee(fee);
    final staged = widget.stagedItems;
    final hasStaged = staged.isNotEmpty;
    Future<void> onConfirm() async {
      if (widget.stagedItems.isNotEmpty) {
        final action = await _showPendingStagedDialog(context, staged);
        if (!mounted) return;
        switch (action) {
          case _PendingStagedAction.review:
            await widget.onReviewStaged?.call();
          case _PendingStagedAction.discard:
            widget.onClearStaged?.call();
          case _PendingStagedAction.back:
          case null:
            break;
        }
        return;
      }
      await _confirmOrder(context, ref, widget.onPlaced);
    }
    Future<void> onEditLine(PhoneOrderLine line) async {
      // Full «كارتة الصنف» (image / barcode / stock / weight↔price chips).
      await showProductDetailsDialog(
        context,
        product: line.product,
        initialNotes: line.notes,
        initialGrams: line.weightInGrams,
        initialQuantity: line.quantity,
        onAddQuantity: (quantity, notes) {
          controller.setQuantity(line.product, quantity, notes: notes);
        },
        onConfirmWeight: (grams, notes) {
          controller.setWeight(line.product, grams, notes: notes);
        },
        onRemoveFromCart: () => onDelete(line),
      );
    }

    Widget summaryRow(String label, String value,
            {Key? valueKey, bool strong = false}) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 1),
          child: Row(children: [
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: strong ? FontWeight.w900 : FontWeight.w500,
                ),
              ),
            ),
            Text(
              value,
              key: valueKey,
              style: TextStyle(
                fontWeight: strong ? FontWeight.w900 : FontWeight.w700,
                fontSize: strong ? 15 : 13,
                color: strong ? palette.accent : null,
              ),
            ),
          ]),
        );
    Widget amount(String label, double value, {bool strong = false}) =>
        summaryRow(label, AppCurrency.of(value), strong: strong);

    Widget linesList({required bool shrinkWrap}) {
      if (state.lines.isEmpty) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Text(l10n.phoneOrderCartEmpty,
              textAlign: TextAlign.center,
              style: TextStyle(color: palette.muted)),
        );
      }
      return ListView(
        shrinkWrap: shrinkWrap,
        children: [
          for (var i = 0; i < state.lines.length; i++)
            _CartLine(
              index: i + 1,
              line: state.lines[i],
              selected: widget.keyboardNavEnabled && i == widget.selectedIndex,
              onAdd: () => onAdd(state.lines[i].product),
              onRemove: () => onRemove(state.lines[i].product),
              onDelete: () => onDelete(state.lines[i]),
              onEdit: () => onEditLine(state.lines[i]),
              onSelect: () => widget.onSelectedIndexChanged?.call(i),
            ),
        ],
      );
    }

    final canSetFee =
        ref.watch(adminCanProvider(AdminPermission.canSetDeliveryFee));
    final showFeeChips = canSetFee && !state.isSupplemental;

    final feeHeader = Row(
      children: [
        Expanded(
          child: Text(
            l10n.deliveryFee,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              color: palette.muted,
            ),
          ),
        ),
        if (state.isSupplemental)
          const Padding(
            padding: EdgeInsetsDirectional.only(end: 4),
            child: Chip(
              key: Key('phone-order-cart-supplemental'),
              label: Text(
                'طلب ملحق',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800),
              ),
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
            ),
          ),
        // Last in RTL Row = left (شمال) edge of the fee title.
        IconButton(
          key: const Key('phone-order-fees-toggle'),
          tooltip: _feesExpanded ? 'طي رسوم التوصيل' : 'عرض رسوم التوصيل',
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          onPressed: () => setState(() => _feesExpanded = !_feesExpanded),
          icon: Icon(
            _feesExpanded
                ? Icons.keyboard_arrow_up_rounded
                : Icons.keyboard_arrow_down_rounded,
            size: 22,
            color: palette.muted,
          ),
        ),
      ],
    );

    final feeDetails = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showFeeChips) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final fee in _CartPanel._fees)
                ChoiceChip(
                  key: Key('phone-order-fee-${fee.toInt()}'),
                  visualDensity: VisualDensity.compact,
                  label: Text(fee == 0
                      ? l10n.phoneOrderFreeDelivery
                      : AppCurrency.of(fee)),
                  selected: state.deliveryFee == fee,
                  onSelected: (_) => onFee(fee),
                ),
            ],
          ),
        ],
        const SizedBox(height: 8),
        summaryRow(
          'عدد المنتجات',
          '${state.itemCount}',
          valueKey: const Key('phone-order-items-count'),
        ),
        amount(l10n.phoneOrderItemsTotal, state.itemsTotal),
        amount(l10n.deliveryFee, state.deliveryFee),
      ],
    );

    final feeAndTotals = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 10),
        feeHeader,
        AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: _feesExpanded
              ? feeDetails
              : const SizedBox(width: double.infinity),
        ),
        const Divider(height: 10),
        amount('الإجمالي (سلة العميل)', state.total, strong: true),
      ],
    );

    final collapsedDetails = ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.55,
      ),
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (state.lines.isEmpty)
                linesList(shrinkWrap: true)
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(
                      maxHeight: _CartPanel.maxLinesHeight),
                  child: linesList(shrinkWrap: true),
                ),
              feeAndTotals,
            ],
          ),
        ),
      ),
    );

    final needsCustomer =
        state.customer == null && state.lines.isNotEmpty && !state.submitting;
    final confirm = Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (needsCustomer)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                'اختر عميلاً أولاً',
                key: const Key('phone-order-need-customer-hint'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 12.5,
                  color: Colors.orange.shade800,
                ),
              ),
            ),
          SizedBox(
            height: 48,
            width: double.infinity,
            child: FilledButton.icon(
              key: const Key('phone-order-confirm'),
              // Pending `+` cache: muted but tappable → explains the block.
              onPressed: hasStaged && !state.submitting && !state.isReadOnly
                  ? onConfirm
                  : (state.canSubmit ? onConfirm : null),
              style: FilledButton.styleFrom(
                backgroundColor: hasStaged
                    ? AppColors.success.withValues(alpha: 0.4)
                    : AppColors.success,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: state.submitting
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(
                          strokeWidth: 2.5, color: Colors.white),
                    )
                  : const Icon(Icons.check_circle_rounded),
              label: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(
                    l10n.phoneOrderConfirm,
                    style: const TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w900),
                  ),
                  if (hasStaged) ...[
                    const SizedBox(width: 8),
                    Container(
                      key: const Key('phone-order-confirm-pending'),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.orange.shade700,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        'معلّق: ${staged.length}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w900,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ]),
              ),
            ),
          ),
        ],
      ),
    );

    final titleRow = Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 8, 8),
      child: Row(children: [
        Badge(
          isLabelVisible: state.itemCount > 0,
          label: Text('${state.itemCount}'),
          child: Icon(Icons.shopping_cart_rounded, color: palette.accent),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            widget.title ?? l10n.phoneOrderCartTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
          ),
        ),
        Text(
          AppCurrency.of(state.total),
          key: const Key('phone-order-total'),
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w900,
            color: palette.accent,
          ),
        ),
        if (!widget.alwaysOpen)
          Icon(
            widget.open
                ? Icons.keyboard_arrow_down_rounded
                : Icons.keyboard_arrow_up_rounded,
            semanticLabel:
                widget.open ? l10n.phoneOrderHideCart : l10n.phoneOrderShowCart,
          ),
      ]),
    );

    if (widget.alwaysOpen) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          titleRow,
          const Divider(height: 1),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
              // Fee chips collapse so cart lines keep room; grand total stays.
              child: LayoutBuilder(
                builder: (context, constraints) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: linesList(shrinkWrap: false)),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: constraints.maxHeight * 0.7,
                      ),
                      child: SingleChildScrollView(child: feeAndTotals),
                    ),
                  ],
                ),
              ),
            ),
          ),
          confirm,
        ],
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.card,
        border: Border(top: BorderSide(color: palette.border)),
        boxShadow: const [
          BoxShadow(
              color: Color(0x14000000), blurRadius: 8, offset: Offset(0, -2)),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: const Key('phone-order-cart-toggle'),
            onTap: widget.onToggle,
            child: titleRow,
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
            alignment: Alignment.topCenter,
            child: !expanded
                ? const SizedBox(width: double.infinity)
                : collapsedDetails,
          ),
          confirm,
        ],
      ),
    );
  }
}

class _CartLine extends StatelessWidget {
  const _CartLine({
    required this.index,
    required this.line,
    required this.onAdd,
    required this.onRemove,
    required this.onDelete,
    required this.onEdit,
    this.selected = false,
    this.onSelect,
  });

  final int index;
  final PhoneOrderLine line;
  final VoidCallback onAdd;
  final VoidCallback onRemove;
  final VoidCallback onDelete;
  final VoidCallback onEdit;
  final bool selected;
  final VoidCallback? onSelect;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final id = line.product.id;
    final weightLabel = line.weightInGrams == null
        ? null
        : WeightOptions.compactLabel(line.weightInGrams!);
    final qtyBadge = weightLabel != null ? weightLabel : '${line.quantity} ×';
    final qtyBetween = weightLabel == null ? '${line.quantity}' : '×1';
    final imageUrl =
        line.product.hasValidImageUrl ? line.product.imageUrl : null;

    return Material(
      color: selected
          ? palette.accent.withValues(alpha: 0.12)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        key: Key('phone-order-cart-line-$id'),
        onTap: () {
          onSelect?.call();
          onEdit();
        },
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
          child: Row(
            children: [
              Container(
                key: Key('phone-order-cart-index-$id'),
                width: 26,
                height: 26,
                alignment: Alignment.center,
                margin: const EdgeInsetsDirectional.only(end: 6),
                decoration: BoxDecoration(
                  color: palette.accent.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: palette.accent.withValues(alpha: 0.35),
                  ),
                ),
                child: Text(
                  '$index',
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 12,
                    color: palette.accent,
                  ),
                ),
              ),
              SizedBox.square(
                dimension: 48,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: ColoredBox(
                    color: Colors.white,
                    child: DraggableProductImage(
                      imageUrl: imageUrl,
                      iconSize: 22,
                      fit: BoxFit.contain,
                      padding: const EdgeInsets.all(3),
                      onTap: onEdit,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            line.product.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                              color: Color(0xFF0F172A),
                              height: 1.3,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          key: Key('phone-order-cart-qty-badge-$id'),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: palette.accent.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            qtyBadge,
                            style: TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 12.5,
                              color: palette.accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                    Text(
                      '${AppCurrency.of(line.product.effectivePrice)} / ${line.product.displayUnit}',
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    if (line.product.hasActiveOffer)
                      ProductOfferBadge(product: line.product),
                    if (line.trimmedNotes case final note?)
                      Text(
                        'ملاحظة: $note',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: Colors.amber.shade900,
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                key: Key('phone-order-dec-$id'),
                visualDensity: VisualDensity.compact,
                onPressed: onRemove,
                icon: const Icon(Icons.remove_circle_outline),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 28),
                child: Text(
                  qtyBetween,
                  key: Key('phone-order-qty-$id'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontWeight: FontWeight.w900, fontSize: 13),
                ),
              ),
              IconButton(
                key: Key('phone-order-inc-$id'),
                visualDensity: VisualDensity.compact,
                onPressed: onAdd,
                icon: const Icon(Icons.add_circle_outline),
              ),
              IconButton(
                key: Key('phone-order-delete-$id'),
                tooltip: 'حذف الصنف',
                visualDensity: VisualDensity.compact,
                onPressed: onDelete,
                icon: Icon(Icons.delete_outline, color: Colors.red.shade600),
              ),
              SizedBox(
                width: 72,
                child: Text(
                  AppCurrency.of(line.total),
                  textAlign: TextAlign.end,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                    color: Color(0xFF0F172A),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
