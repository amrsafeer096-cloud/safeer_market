import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/audio/app_sound_service.dart';
import '../../../../core/backend/hub_backend.dart';
import '../../../../core/backend/hub_status_pill.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_palette.dart';
import '../../../../core/constants/app_currency.dart';
import '../../../../core/network/live_query.dart';
import '../../../../core/network/postgrest_helpers.dart';
import '../../../../core/network/realtime_session.dart';
import '../../../../core/notifications/order_push_dispatcher.dart';
import '../../../../core/notifications/system_alerts_service.dart';
import '../../../../core/providers/settings_providers.dart';
import '../../../../core/routing/app_routes.dart';
import '../../../../core/utils/keyboard_layout_converter.dart';
import '../../../../core/utils/weighted_item.dart';
import '../../../../core/widgets/resizable_columns.dart';
import '../../../../core/widgets/top_countdown_notification.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../../core/widgets/barcode_scan_icon.dart';
import '../../../catalog/presentation/screens/product_image_viewer.dart';
import '../../../home/domain/entities/product.dart';
import '../../../home/presentation/widgets/product_thumb.dart';
import '../../data/order_action_log_service.dart';
import '../../data/order_prep_checklist_store.dart';
import '../../domain/admin_permissions.dart';
import '../../domain/business_day.dart';
import '../../domain/daily_order_number.dart';
import '../widgets/admin_status_chip.dart';
import '../widgets/admin_product_image_upload.dart';
import '../widgets/admin_product_metrics.dart';
import '../../../search/presentation/providers/barcode_scanner_provider.dart';
import '../widgets/draggable_product_image.dart';
import '../../domain/entities/admin_order.dart';
import '../../domain/entities/order_status.dart';
import '../../domain/order_hold_switch.dart';
import '../../domain/order_prep_timer.dart';
import '../../domain/prep_time.dart';
import '../widgets/preparer_zoom.dart';
import '../../domain/preparer_queue_rules.dart';
import '../../data/preparer_queue_service.dart';
import '../widgets/preparer_queue_widgets.dart';
import '../../../../services/preparer_switch_notifications.dart';
import '../widgets/voice_notification_controls.dart';
import '../../domain/staff_session.dart';
import '../../../profile/presentation/providers/profile_providers.dart';
import '../../../profile/domain/entities/user_role.dart';
import '../providers/admin_providers.dart';
import '../providers/order_alternatives_providers.dart';
import '../providers/staff_session_providers.dart';
import '../providers/system_admin_providers.dart';
import '../../../support/domain/entities/support_chat.dart';
import '../../../support/presentation/providers/support_providers.dart';
import '../providers/phone_order_providers.dart';
import '../widgets/order_alternatives_panel.dart';
import '../widgets/order_audit_widgets.dart';
import '../widgets/customer_order_rating_card.dart';
import '../widgets/order_detail_panels.dart';
import '../widgets/order_source_badge.dart';
import '../widgets/order_status_widgets.dart';
import '../widgets/phone_order_column.dart';
import '../widgets/customer_order_share_sheet.dart';
import '../widgets/order_invoice_actions.dart';
import '../widgets/order_activity_log_card.dart';
import '../widgets/preparer_my_orders_view.dart';
import '../../data/preparer_orders_service.dart';
import '../widgets/prep_receipt_sheet.dart';
import '../widgets/order_customer_header_drawer.dart';
import '../widgets/order_item_category_list.dart';
import '../../data/promo_program_service.dart';
import '../widgets/magazine_program_sources.dart';
import '../widgets/promotional_magazine_generator.dart';
import 'shelf_labels_screen.dart';
import '../widgets/item_promo_program_dialog.dart';
import '../widgets/promo_program_type_dialog.dart';
import '../widgets/send_alternatives_sheet.dart';
import '../widgets/add_order_item_sheet.dart';
import '../../../catalog/domain/main_categories.dart';
import '../../../orders/domain/order_editability.dart';
import '../../../orders/presentation/widgets/edit_order_sheet.dart';
import '../../domain/product_search_filter.dart';
import 'admin_order_search_view.dart';
import 'admin_reports_view.dart';
import 'admin_system_view.dart';
import 'staff_login_screen.dart';

export '../widgets/order_detail_panels.dart' show DashboardStatusBadge;
import 'admin_magazines_view.dart';
import 'admin_notifications_view.dart';
import 'admin_pending_subscriptions_view.dart';
import 'admin_support_view.dart';

// ==========================================
// 1. المزودات (Providers)
// ==========================================

/// Sidebar entries, as values of [adminMenuProvider].
abstract final class AdminMenu {
  static const receiveOrders = 0;
  static const orderStatus = 1;
  static const products = 2;
  static const staff = 3;
  static const reports = 4;
  static const magazines = 5;
  static const support = 6;
  static const notifications = 7;
  static const pendingSubscriptions = 8;
  static const search = 9;
  static const promotions = 10;

  /// The five main sections, shown as tabs under the AppBar. Everything
  /// else lives in the side menu ([secondary]).
  static const tabs = [receiveOrders, orderStatus, search, reports, staff];

  /// Secondary sections, reachable from the side menu / drawer.
  static const secondary = [
    products,
    promotions,
    magazines,
    support,
    notifications,
    pendingSubscriptions,
  ];
}

final localAdminModeProvider = StateProvider<bool>((ref) => false);
final adminMenuProvider = StateProvider<int>((ref) => AdminMenu.receiveOrders);

/// Wide screens: whether the navigation sidebar is open (the AppBar's ☰).
final adminSidebarVisibleProvider = StateProvider<bool>((ref) => true);
final orderStatusFilterProvider = StateProvider<String?>((ref) => null);
final selectedOrderIdProvider = StateProvider<String?>((ref) => null);
final orderPrepChecklistProvider = StateProvider<Set<String>>((ref) => {});
final orderLocalItemEditProvider = StateProvider<String?>((ref) => null);

Future<void> restoreOrderPrepChecklist(WidgetRef ref, String orderId) async {
  final saved = await OrderPrepChecklistStore.load(orderId);
  if (ref.read(selectedOrderIdProvider) != orderId) return;
  ref.read(orderPrepChecklistProvider.notifier).state = saved;
}

final orderSeenItemIdsProvider =
    StateProvider.family<Set<String>?, String>((ref, orderId) => null);

bool _canSendSubstitutes(StaffSession? staff) {
  if (staff == null) return false;
  if (staff.isAdmin) return true;
  return staffAllows(staff, AdminPermission.sendAlternatives) ||
      staffAllowsKey(staff, 'can_send_substitutes');
}

bool _canAddOrderItem(StaffSession? staff, Map<String, dynamic> order) {
  if (staff == null) return false;
  final status = '${order['status'] ?? ''}';
  if (status == 'cancelled' ||
      status == 'delivered' ||
      order['prep_completed_at'] != null) {
    return false;
  }
  if (!orderAllowsLiveEdit(
    status: status,
    prepCompletedAt: order['prep_completed_at'],
  )) {
    return false;
  }
  if (staff.isAdmin) return true;
  return staffAllowsKey(staff, 'can_add_order_items');
}

/// «حالة الطلب» inline quick search (phone / street / customer).
final orderQuickSearchOpenProvider = StateProvider<bool>((ref) => false);
final orderQuickSearchQueryProvider = StateProvider<String>((ref) => '');

final adminProductSearchProvider = StateProvider<String>((ref) => '');
final adminProductFilterProvider = StateProvider<int>((ref) => 0);

/// Live admin/taker orders: HTTP `.select()` first, Realtime in the background.
/// WebSocket / token failures never become a dead error screen — the last
/// loaded list stays visible while we refetch and resubscribe.
///
/// Never loads the full `orders` table — only active pipeline statuses plus
/// recent rows (default 48h), capped by [LiveOrdersNotifier.pageLimit].
final liveOrdersProvider = AsyncNotifierProvider.autoDispose<LiveOrdersNotifier,
    List<Map<String, dynamic>>>(LiveOrdersNotifier.new);

class LiveOrdersNotifier
    extends AutoDisposeAsyncNotifier<List<Map<String, dynamic>>> {
  LiveQuery<List<Map<String, dynamic>>>? _live;
  Timer? _businessDayTimer;

  /// Business-day start (local 06:00) used for the last successful fetch.
  DateTime? _scopedDayStart;

  /// Safety cap so a huge active backlog cannot freeze the dashboard.
  var _limit = 200;

  var _hitLimit = false;

  /// True when the last fetch filled the page (more rows may exist today).
  bool get canLoadMore => _hitLimit && _limit < 500;

  int get pageLimit => _limit;

  /// Kept for older call sites; always reflects hours since business-day start.
  int get recentHours {
    final start = _scopedDayStart ?? BusinessDay.start();
    return DateTime.now().difference(start).inHours.clamp(0, 24 * 2);
  }

  Future<List<Map<String, dynamic>>> _fetchScoped(SupabaseClient client) async {
    final dayStart = BusinessDay.start();
    _scopedDayStart = dayStart;
    final cutoff = dayStart.toUtc().toIso8601String();
    final hub = HubApi.instance;
    if (hub.usable) {
      try {
        final list = await hub.list('/api/orders', query: {
          'since': cutoff,
          'limit': '$_limit',
        });
        _hitLimit = list.length >= _limit;
        if (_hitLimit) {
          // Keep older open orders visible so the preparer queue is complete.
          final all = await hub.list('/api/orders', query: {
            'since': cutoff,
            'limit': '1000',
          });
          _mergeOpenOrders(list, all);
        }
        fillMissingDailyOrderNumbers(list);
        return list;
      } catch (error) {
        debugPrint('hub orders fetch failed, using cloud: $error');
      }
    }
    final rows = await client
        .from('orders')
        // `order_items(count)`: the item lines set each order's allowed prep
        // time (see calculateAllowedPrepMinutes).
        .select('*, order_items(count)')
        .gte('created_at', cutoff)
        .order('created_at', ascending: false)
        .limit(_limit);
    final list = List<Map<String, dynamic>>.from(rows);
    _hitLimit = list.length >= _limit;
    if (_hitLimit) {
      final open = await client
          .from('orders')
          .select('*, order_items(count)')
          .gte('created_at', cutoff)
          .inFilter('status', openPrepStatuses)
          .order('created_at', ascending: false)
          .limit(1000);
      _mergeOpenOrders(list, open);
    }
    fillMissingDailyOrderNumbers(list);
    return list;
  }

  void _mergeOpenOrders(
    List<Map<String, dynamic>> list,
    Iterable<Map<String, dynamic>> extra,
  ) {
    final seen = {for (final o in list) '${o['id']}'};
    for (final o in extra) {
      final status = OrderStatus.normalize('${o['status'] ?? ''}');
      final open = status == OrderStatus.pending.value ||
          status == OrderStatus.preparing.value;
      if (open && seen.add('${o['id']}')) list.add(o);
    }
  }

  void _scheduleBusinessDayRollover() {
    _businessDayTimer?.cancel();
    final delay = BusinessDay.nextReset().difference(DateTime.now());
    // Guard against zero/negative (clock skew) — recheck in a minute.
    final wait = delay.isNegative || delay.inSeconds < 1
        ? const Duration(minutes: 1)
        : delay + const Duration(seconds: 2);
    _businessDayTimer = Timer(wait, () async {
      final previous = _scopedDayStart;
      final next = BusinessDay.start();
      if (previous == null || next.isAfter(previous)) {
        _limit = 200;
        await refresh();
      }
      _scheduleBusinessDayRollover();
    });
  }

  @override
  Future<List<Map<String, dynamic>>> build() async {
    final client = Supabase.instance.client;

    final live = LiveQuery<List<Map<String, dynamic>>>(
      fetch: () => _fetchScoped(client),
      onReconnect: () => ensureRealtimeAuth(client),
      disconnectedPollInterval: const Duration(seconds: 20),
      subscribe: (onData, onError) {
        if (HubApi.instance.usable) {
          // LAN hub: cheap local poll instead of a cloud WebSocket.
          var busy = false;
          final timer = Timer.periodic(const Duration(seconds: 2), (_) async {
            if (busy) return;
            busy = true;
            try {
              onData(await _fetchScoped(client));
            } catch (error) {
              debugPrint('hub live poll failed: $error');
            } finally {
              busy = false;
            }
          });
          return timer.cancel;
        }
        // Channel ticks only — never use `.stream()` (it dumps the whole table).
        late final RealtimeChannel channel;
        Future<void> push() async {
          try {
            // Rollover while the tab stays open past 06:00.
            final expected = BusinessDay.start();
            if (_scopedDayStart != null && expected.isAfter(_scopedDayStart!)) {
              _limit = 200;
            }
            onData(await _fetchScoped(client));
          } catch (error) {
            onError(error);
          }
        }

        channel = client
            .channel(
                'admin-live-orders-${DateTime.now().microsecondsSinceEpoch}')
            .onPostgresChanges(
              event: PostgresChangeEvent.all,
              schema: 'public',
              table: 'orders',
              callback: (_) => unawaited(push()),
            )
            .subscribe((status, [error]) {
          if (status == RealtimeSubscribeStatus.subscribed) {
            unawaited(push());
          } else if (status == RealtimeSubscribeStatus.channelError ||
              status == RealtimeSubscribeStatus.timedOut) {
            onError(RealtimeSubscribeException(status, error));
          }
        });

        return () {
          unawaited(client.removeChannel(channel));
        };
      },
    );
    _live = live;
    ref.onDispose(() {
      _businessDayTimer?.cancel();
      live.dispose();
    });

    live.addListener(() {
      if (!live.hasValue) return;
      // Always AsyncData once we have rows — never AsyncError for sockets.
      state = AsyncData(live.value ?? const []);
    });

    _scheduleBusinessDayRollover();
    await live.start();
    if (live.hasValue) return live.value ?? const [];
    // First HTTP load failed and Realtime has not delivered yet.
    throw live.fatalError ?? StateError('Could not load orders');
  }

  Future<void> refresh() => _live?.refresh() ?? Future.value();

  /// Raise the page size within today's business day, then refetch.
  Future<void> loadMore() async {
    if (!canLoadMore) return;
    _limit = (_limit + 100).clamp(200, 500);
    await refresh();
  }
}

/// Test / preview override: a fixed orders list with no Realtime socket.
class FixedLiveOrdersNotifier extends LiveOrdersNotifier {
  FixedLiveOrdersNotifier(this.orders);

  final List<Map<String, dynamic>> orders;

  @override
  Future<List<Map<String, dynamic>>> build() async => orders;
}

/// Names and phones by user id, for ids joined with ','.
final orderCustomersProvider = FutureProvider.autoDispose
    .family<Map<String, OrderCustomer>, String>((ref, idsKey) async {
  if (idsKey.isEmpty) return const {};
  return ref
      .watch(adminOrdersRepositoryProvider)
      .fetchCustomers(idsKey.split(','));
});

/// The customer of every live order, from `profiles` (the orders stream
/// can't embed it). Read again only when the set of customers changes, not
/// on every status update.
final liveOrderCustomersProvider =
    Provider.autoDispose<Map<String, OrderCustomer>>((ref) {
  final orders = ref.watch(liveOrdersProvider).valueOrNull ?? const [];
  final ids = {
    for (final order in orders)
      if (order['user_id'] != null) order['user_id'].toString(),
  }.toList()
    ..sort();
  return ref.watch(orderCustomersProvider(ids.join(','))).valueOrNull ??
      const {};
});

/// The order's own customer name and phone (phone orders store them), else
/// the customer's profile.
({String? name, String? phone}) orderCustomerOf(
  WidgetRef ref,
  Map<String, dynamic> order,
) {
  String? text(Object? value) {
    final text = value?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }

  final profile =
      ref.watch(liveOrderCustomersProvider)[order['user_id']?.toString()];
  return (
    name: text(order['customer_name']) ?? profile?.fullName,
    phone: text(order['customer_phone']) ?? profile?.phone,
  );
}

/// Preparer must not see items / counts until they tap «بدء التجهيز».
/// Admin and Reception are never locked.
bool preparerItemsLocked({
  required StaffSession? staff,
  required Map<String, dynamic> order,
}) {
  if (staff == null || !staff.isPreparer || staff.isAdmin) return false;
  final status = OrderStatus.normalize('${order['status'] ?? ''}');
  return status == OrderStatus.pending.value;
}

/// Reason picker with quick chips. Returns null on cancel, empty string if
/// confirmed with no text (caller may store null).
Future<String?> _pickReasonDialog(
  BuildContext context, {
  required String title,
  required List<String> chips,
  required String confirmLabel,
}) async {
  var selected = chips.isNotEmpty ? chips.first : '';
  final custom = TextEditingController();
  final result = await showDialog<String>(
    context: context,
    builder: (ctx) {
      return StatefulBuilder(
        builder: (ctx, setLocal) {
          return AlertDialog(
            title: Text(title),
            content: SizedBox(
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final chip in chips)
                        ChoiceChip(
                          label:
                              Text(chip, style: const TextStyle(fontSize: 12)),
                          selected: selected == chip,
                          onSelected: (_) => setLocal(() {
                            selected = chip;
                            if (chip != switchReasonChips.last) {
                              custom.clear();
                            }
                          }),
                        ),
                    ],
                  ),
                  if (selected == switchReasonChips.last) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: custom,
                      decoration: const InputDecoration(
                        labelText: 'سبب آخر',
                        border: OutlineInputBorder(),
                      ),
                      maxLines: 2,
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: () {
                  final text = selected == switchReasonChips.last
                      ? custom.text.trim()
                      : selected.trim();
                  Navigator.pop(ctx, text);
                },
                child: Text(confirmLabel),
              ),
            ],
          );
        },
      );
    },
  );
  custom.dispose();
  return result;
}

final activeStaffProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
  final res = await Supabase.instance.client
      .from('staff')
      .select('id, name, role, phone')
      .order('created_at');
  return List<Map<String, dynamic>>.from(res);
});

/// Extra Product Management filters (drive server-side offer fetches).
final adminProductOffersOnlyProvider = StateProvider<bool>((ref) => false);
final adminProductStockScopeProvider = StateProvider<ProductSearchFilterMode>(
    (ref) => ProductSearchFilterMode.allItems);
final adminProductPacksProvider = StateProvider<Set<String>>((ref) => {});
final adminProductCategoryIdProvider = StateProvider<String?>((ref) => null);

/// Selected promotion program IDs for Product Management filter.
final adminProductPromoProgramIdsProvider =
    StateProvider<Set<String>>((ref) => {});

final adminPromoProgramsFilterProvider =
    FutureProvider<List<PromoProgramFilterOption>>((ref) async {
  return PromoProgramService().listProgramsForMagazineFilter();
});

/// Product rows for the selected promotion programs (by barcode).
final adminPromoFilteredProductsProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
  final ids = ref.watch(adminProductPromoProgramIdsProvider);
  if (ids.isEmpty) return const [];
  final programs = await ref.watch(adminPromoProgramsFilterProvider.future);
  final barcodes = <String>{};
  for (final program in programs) {
    if (ids.contains(program.id)) barcodes.addAll(program.barcodes);
  }
  return fetchProductsByBarcodes(barcodes);
});

const _adminProductColumnsWithOffers =
    'id, barcode, pos_item_ean, last_cost, name, price, discount_price, image_url, is_active, '
    'stock_quantity, unit, category, is_weight_based, pieces, '
    'offer_start_date, offer_end_date';
const _adminProductColumnsPlain =
    'id, barcode, pos_item_ean, last_cost, name, price, discount_price, image_url, is_active, '
    'stock_quantity, unit, category, is_weight_based, pieces';

/// Arabic/Persian digits to ASCII, without whitespace or direction marks.
String normalizeAdminBarcode(String raw) => latinDigits(raw).replaceAll(
    RegExp(r'[\s\u200B-\u200F\u202A-\u202E\u2066-\u2069\uFEFF]'), '');

/// Exact barcode of the last camera scan. Cleared when the user types.
final adminScannedBarcodeProvider = StateProvider<String?>((ref) => null);

typedef AdminBarcodeLookup = Future<List<Map<String, dynamic>>> Function(
    String barcode);

final adminBarcodeLookupProvider = Provider<AdminBarcodeLookup>((ref) {
  return (barcode) async {
    final code = barcode.replaceAll(RegExp(r'["\\]'), '');
    if (code.isEmpty) return const [];
    Future<List<Map<String, dynamic>>> run(String columns) async {
      final rows = await Supabase.instance.client
          .from('products')
          .select(columns)
          .or('barcode.eq."$code",pos_item_ean.eq."$code"')
          .order('id');
      return List<Map<String, dynamic>>.from(rows);
    }

    List<Map<String, dynamic>> rows;
    try {
      rows = await run(_adminProductColumnsWithOffers);
    } on PostgrestException catch (error) {
      final msg = error.message.toLowerCase();
      if (!msg.contains('offer_start_date') &&
          !msg.contains('offer_end_date')) {
        rethrow;
      }
      rows = await run(_adminProductColumnsPlain);
    }
    final exact = [
      for (final row in rows)
        if ('${row['barcode'] ?? ''}'.trim() == barcode ||
            '${row['pos_item_ean'] ?? ''}'.trim() == barcode)
          row,
    ];
    exact.sort((a, b) {
      final ap = '${a['barcode'] ?? ''}'.trim() == barcode ? 0 : 1;
      final bp = '${b['barcode'] ?? ''}'.trim() == barcode ? 0 : 1;
      return ap.compareTo(bp);
    });
    return exact;
  };
});

bool _rowLooksLikeOffer(Map<String, dynamic> row) {
  final price = double.tryParse('${row['price']}') ?? 0;
  final discount = double.tryParse('${row['discount_price'] ?? ''}');
  if (discount == null || discount <= 0 || discount >= price) return false;
  final now = DateTime.now();
  final start = DateTime.tryParse('${row['offer_start_date'] ?? ''}');
  final end = DateTime.tryParse('${row['offer_end_date'] ?? ''}');
  if (start != null && now.isBefore(start)) return false;
  if (end != null && now.isAfter(end)) return false;
  return true;
}

List<String>? _categorySpellingsFor(String? categoryId) {
  if (categoryId == null) return null;
  final cat = MainCategories.byId(categoryId);
  if (cat == null) return null;
  return MainCategories.querySpellingsFor(cat.subCategories);
}

/// Pages through PostgREST for every matching product row.
Future<List<Map<String, dynamic>>> _pageAdminProducts({
  required String columns,
  required PostgrestFilterBuilder Function(PostgrestFilterBuilder) applyFilters,
  bool offersOnly = false,
}) async {
  final out = <Map<String, dynamic>>[];
  for (var start = 0;; start += postgrestMaxRows) {
    var request = applyFilters(
      Supabase.instance.client.from('products').select(columns),
    );
    if (offersOnly) {
      request =
          request.not('discount_price', 'is', null).gt('discount_price', 0);
    }
    final response =
        await request.order('id').range(start, start + postgrestMaxRows - 1);
    final page = List<Map<String, dynamic>>.from(response);
    out.addAll(page);
    if (page.length < postgrestMaxRows) break;
  }
  return out;
}

/// [value] inside a PostgREST `or=` filter: LIKE wildcards escaped, and the
/// commas / brackets that split the filter list dropped.
String _orSafe(String value) => value
    .replaceAll(r'\', r'\\')
    .replaceAll('%', r'\%')
    .replaceAll('_', r'\_')
    .replaceAll(RegExp(r'[,()]'), '');

PostgrestFilterBuilder _applyAdminProductFilters(
  PostgrestFilterBuilder request, {
  required String? namePart,
  required int isActiveFilter,
  required ProductSearchFilterMode stockScope,
  required String? categoryId,
  required Set<String> packs,
}) {
  if (namePart != null && namePart.isNotEmpty) {
    final code = productCodeQuery(namePart);
    request = code != null
        ? request.or(
            'barcode.ilike.%$code%,pos_item_ean.ilike.%$code%,'
            'name.ilike.%$code%',
          )
        : switch (keyboardLayoutAlternate(namePart)) {
            final alt? => request.or(
                'name.ilike.*${_orSafe(namePart)}*,'
                'name.ilike.*${_orSafe(alt)}*',
              ),
            null => request.ilike('name', '%$namePart%'),
          };
  }
  if (isActiveFilter == 1) request = request.eq('is_active', true);
  if (isActiveFilter == 2) request = request.eq('is_active', false);
  if (stockScope == ProductSearchFilterMode.inStock) {
    request = request.inStock();
  } else if (stockScope == ProductSearchFilterMode.outOfStock) {
    request = request.outOfStock();
  }
  final spellings = _categorySpellingsFor(categoryId);
  if (spellings != null && spellings.isNotEmpty) {
    request = request.inFilter('category', spellings);
  }
  // Unit chips: push what PostgREST can express; client still refines.
  if (packs.length == 1 && packs.contains('weight')) {
    request = request.eq('is_weight_based', true);
  } else if (packs.length == 1 && packs.contains('box')) {
    request = request.gt('pieces', 1);
  } else if (packs.length == 1 && packs.contains('piece')) {
    request = request.eq('is_weight_based', false).lte('pieces', 1);
  }
  return request;
}

final adminProductsProvider =
    FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final query = ref.watch(adminProductSearchProvider);
  final scanned = ref.watch(adminScannedBarcodeProvider);
  if (scanned != null && scanned.isNotEmpty && scanned == query) {
    final rows = await ref.watch(adminBarcodeLookupProvider)(scanned);
    // Scan clears filters. Any filter the user selects afterwards still applies.
    final active = ref.watch(adminProductFilterProvider);
    final offers = ref.watch(adminProductOffersOnlyProvider);
    final stock = ref.watch(adminProductStockScopeProvider);
    final spellings =
        _categorySpellingsFor(ref.watch(adminProductCategoryIdProvider));
    return [
      for (final row in rows)
        if ((active != 1 || row['is_active'] != false) &&
            (active != 2 || row['is_active'] == false) &&
            (!offers || _rowLooksLikeOffer(row)) &&
            (stock != ProductSearchFilterMode.inStock ||
                (double.tryParse('${row['stock_quantity']}') ?? 0) > 0) &&
            (stock != ProductSearchFilterMode.outOfStock ||
                (double.tryParse('${row['stock_quantity']}') ?? 0) <= 0) &&
            (spellings == null ||
                spellings.isEmpty ||
                spellings.contains('${row['category'] ?? ''}')))
          row,
    ];
  }
  final filter = ref.watch(adminProductFilterProvider);
  final offersOnly = ref.watch(adminProductOffersOnlyProvider);
  final stockScope = ref.watch(adminProductStockScopeProvider);
  final categoryId = ref.watch(adminProductCategoryIdProvider);
  final packs = ref.watch(adminProductPacksProvider);

  // تقسيم كلمة البحث لكي نبحث بمرونة تامة عن أي كلمات مقطعة
  final words =
      query.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  final firstPart = words.isNotEmpty ? words.first : '';

  PostgrestFilterBuilder applyCommon(PostgrestFilterBuilder request) {
    return _applyAdminProductFilters(
      request,
      namePart: firstPart,
      isActiveFilter: filter,
      stockScope: stockScope,
      categoryId: categoryId,
      packs: packs,
    );
  }

  Future<List<Map<String, dynamic>>> fetch(String columns) async {
    // Any active filter must page the full matching set — never cap at 500/1000
    // then filter category client-side (that dropped ~200 sweets offers to ~14).
    final mustPageAll = offersOnly ||
        stockScope != ProductSearchFilterMode.allItems ||
        categoryId != null ||
        packs.isNotEmpty ||
        firstPart.isNotEmpty;
    if (mustPageAll) {
      final rows = await _pageAdminProducts(
        columns: columns,
        applyFilters: applyCommon,
        offersOnly: offersOnly,
      );
      if (!offersOnly) return rows;
      return [
        for (final row in rows)
          if (_rowLooksLikeOffer(row)) row
      ];
    }

    final request = applyCommon(
      Supabase.instance.client.from('products').select(columns),
    );
    final response = await request.order('name').limit(500);
    return List<Map<String, dynamic>>.from(response);
  }

  List<Map<String, dynamic>> allProducts;
  try {
    allProducts = await fetch(_adminProductColumnsWithOffers);
  } on PostgrestException catch (error) {
    final msg = error.message.toLowerCase();
    if (!msg.contains('offer_start_date') && !msg.contains('offer_end_date')) {
      rethrow;
    }
    allProducts = await fetch(_adminProductColumnsPlain);
  }

  final code = productCodeQuery(query);
  if (code != null) {
    // Exact barcode / item code first, then partial matches.
    int rank(Map<String, dynamic> row) =>
        '${row['barcode'] ?? ''}'.trim() == code ||
                '${row['pos_item_ean'] ?? ''}'.trim() == code
            ? 0
            : 1;
    return [...allProducts]..sort((a, b) => rank(a).compareTo(rank(b)));
  }

  if (words.length <= 1) return allProducts;

  // فلترة ذكية: كل الكلمات المقطعة موجودة بغض النظر عن الترتيب
  return allProducts.where((product) {
    final name = product['name'] as String? ?? '';
    return words.every((word) => arabicSearchContains(name, word));
  }).toList();
});

/// Products belonging to promotion programs (by barcode), read-only.
Future<List<Map<String, dynamic>>> fetchProductsByBarcodes(
  Set<String> barcodes,
) async {
  if (barcodes.isEmpty) return const [];
  final list = barcodes.toList();
  final out = <Map<String, dynamic>>[];
  const chunk = 80;
  for (var i = 0; i < list.length; i += chunk) {
    final slice = list.sublist(i, (i + chunk).clamp(0, list.length));
    Future<List<Map<String, dynamic>>> run(String columns) async {
      final rows = await Supabase.instance.client
          .from('products')
          .select(columns)
          .inFilter('barcode', slice)
          .order('name')
          .limit(500);
      return List<Map<String, dynamic>>.from(rows);
    }

    try {
      out.addAll(await run(_adminProductColumnsWithOffers));
    } on PostgrestException catch (error) {
      final msg = error.message.toLowerCase();
      if (!msg.contains('offer_start_date') &&
          !msg.contains('offer_end_date')) {
        rethrow;
      }
      out.addAll(await run(_adminProductColumnsPlain));
    }
  }
  // De-dupe by id.
  final seen = <String>{};
  return [
    for (final row in out)
      if (seen.add('${row['id']}')) row,
  ];
}

/// All active offers across the catalog (for magazine when nothing is selected).
Future<List<Map<String, dynamic>>> fetchAllAdminOfferRows({
  int? isActiveFilter,
  ProductSearchFilterMode stockScope = ProductSearchFilterMode.allItems,
  String? nameContains,
  String? categoryId,
  Set<String> packs = const {},
}) async {
  PostgrestFilterBuilder apply(PostgrestFilterBuilder request) {
    return _applyAdminProductFilters(
      request,
      namePart: nameContains?.trim(),
      isActiveFilter: isActiveFilter ?? 0,
      stockScope: stockScope,
      categoryId: categoryId,
      packs: packs,
    );
  }

  Future<List<Map<String, dynamic>>> run(String columns) async {
    final rows = await _pageAdminProducts(
      columns: columns,
      applyFilters: apply,
      offersOnly: true,
    );
    return [
      for (final row in rows)
        if (_rowLooksLikeOffer(row)) row
    ];
  }

  try {
    return await run(_adminProductColumnsWithOffers);
  } on PostgrestException catch (error) {
    final msg = error.message.toLowerCase();
    if (!msg.contains('offer_start_date') && !msg.contains('offer_end_date')) {
      rethrow;
    }
    return run(_adminProductColumnsPlain);
  }
}

// ==========================================
// 2. الشاشة المركزية الموحدة (متجاوبة مع الموبايل)
// ==========================================
class UnifiedDashboardScreen extends ConsumerStatefulWidget {
  const UnifiedDashboardScreen({super.key});
  @override
  ConsumerState<UnifiedDashboardScreen> createState() =>
      _UnifiedDashboardScreenState();
}

class _UnifiedDashboardScreenState
    extends ConsumerState<UnifiedDashboardScreen> {
  int _pendingCount = 0;

  /// Orders placed on this device via «تلقي الطلبات»; they must not ring
  /// the local alarm (other devices still hear them).
  final Set<String> _locallyPlacedOrderIds = {};

  /// Recurring «تنبيه الأوردر المعلق» every 3 minutes for admin/reception.
  Timer? _holdReminderTimer;
  bool _holdReminderDialogOpen = false;

  @override
  void initState() {
    super.initState();
    // Capture Esc at the platform level so GoRouter / the previous
    // «المزيد» route never see it while this dashboard is mounted.
    HardwareKeyboard.instance.addHandler(_onHardwareEscape);
    unawaited(PreparerSwitchNotifications.instance.load());
    _selectedOrderNotifier = ref.read(selectedOrderIdProvider.notifier);
  }

  late final StateController<String?> _selectedOrderNotifier;

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardwareEscape);
    _holdReminderTimer?.cancel();
    unawaited(AppSoundService.instance.stopLoop());
    // Always reopen on the orders list — never restore a stale detail view.
    // Clear after this element finishes unmounting so listeners are not
    // marked dirty while they are already defunct.
    final selectedOrder = _selectedOrderNotifier;
    scheduleMicrotask(() {
      if (selectedOrder.mounted) selectedOrder.state = null;
    });
    super.dispose();
  }

  void _showAlarmSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        duration: const Duration(seconds: 2),
        content: Text(message),
      ));
  }

  /// Short confirmation chime. Failures never block UI.
  Future<void> _playConfirmationChime() async {
    AppSoundService.instance.unlock();
    AppSoundService.instance.playNewOrderChime();
  }

  Future<void> _startAlarmLoop() async {
    AppSoundService.instance.unlock();
    await AppSoundService.instance.playNewOrderLoop();
  }

  /// Bell tap: always toggles mute + updates UI; audio is best-effort.
  void _onBellPressed() {
    final muted = ref.read(adminOrderAlarmMutedProvider);
    AppSoundService.instance.unlock();

    final nextMuted = !muted;
    ref.read(adminOrderAlarmMutedProvider.notifier).state = nextMuted;

    if (nextMuted) {
      unawaited(AppSoundService.instance.stopLoop());
      _showAlarmSnack('تم كتم صوت التنبيهات');
    } else {
      // Kick playback inside this user gesture (needed on mobile web).
      unawaited(_playConfirmationChime());
      _showAlarmSnack('تم تفعيل صوت التنبيهات');
    }
  }

  /// Always consumes Esc while the admin dashboard is alive.
  bool _onHardwareEscape(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    if (event.logicalKey != LogicalKeyboardKey.escape) return false;
    if (!mounted) return false;
    if (TopCountdownNotification.claimsKey(event)) return true;
    _handleEscape();
    return true;
  }

  /// Shared back path for system/gesture back, AppBar ←, and Esc.
  ///
  /// Order: drawer → overlays → clear selected order → in-dashboard steps →
  /// only then optionally exit `/admin` (when [allowExit] is true).
  /// Esc never leaves the route (`allowExit: false`).
  void _handleEscape({bool allowExit = false}) {
    if (!mounted) return;

    // Close the mobile drawer if open.
    final scaffold = Scaffold.maybeOf(context);
    if (scaffold?.isDrawerOpen ?? false) {
      scaffold!.closeDrawer();
      return;
    }

    // Pop dialogs / sheets / menus (lightbox, notes, …) first.
    final rootNav = Navigator.of(context, rootNavigator: true);
    var closedOverlay = false;
    rootNav.popUntil((route) {
      if (route is PopupRoute) {
        closedOverlay = true;
        return false;
      }
      return true;
    });
    if (closedOverlay) return;

    final activeMenu = ref.read(adminMenuProvider);
    final selectedId = ref.read(selectedOrderIdProvider);

    // Any open order detail → back to the orders list. Do NOT require
    // activeMenu == orderStatus: the body may render details via the
    // switch fallback while the menu provider still holds another value.
    if (selectedId != null) {
      ref.read(selectedOrderIdProvider.notifier).state = null;
      return;
    }

    // Dismiss product search popup on تلقي الطلبات.
    if (activeMenu == AdminMenu.receiveOrders &&
        ref.read(phoneOrderSearchOpenProvider)) {
      ref.read(phoneOrderDismissSearchProvider.notifier).state++;
      FocusManager.instance.primaryFocus?.unfocus();
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();

    // Locked customer with empty cart → customer lookup.
    if (activeMenu == AdminMenu.receiveOrders) {
      final order = ref.read(phoneOrderControllerProvider);
      if (order.customer != null && order.lines.isEmpty) {
        ref.read(phoneOrderControllerProvider.notifier).clear();
        return;
      }
    }

    if (allowExit && context.mounted && context.canPop()) {
      context.pop();
    }
  }

  void _handleAlarms(List<Map<String, dynamic>> orders) {
    // Drop ignored ids that are no longer pending so the set stays small.
    final pendingIds = {
      for (final order in orders)
        if (order['status'] == 'pending') '${order['id']}',
    };
    _locallyPlacedOrderIds.removeWhere((id) => !pendingIds.contains(id));

    final muted = ref.read(adminOrderAlarmMutedProvider);
    final placingPhoneOrder = ref.read(phoneOrderControllerProvider).submitting;
    final currentPending =
        pendingIds.where((id) => !_locallyPlacedOrderIds.contains(id)).length;

    // While this device is placing a phone order, skip the ring (the new
    // row often lands in the live feed before we know its id) but keep
    // _pendingCount so a real concurrent order still rings afterwards.
    if (placingPhoneOrder) return;

    if (!muted && currentPending > _pendingCount) {
      unawaited(_startAlarmLoop());
    } else if (muted || currentPending == 0) {
      unawaited(AppSoundService.instance.stopLoop());
    }
    _pendingCount = currentPending;
  }

  List<Map<String, dynamic>> _activeHeldOrders(
    List<Map<String, dynamic>> orders,
  ) {
    return [
      for (final o in orders)
        if (orderIsOnHold(o) &&
            o['prep_completed_at'] == null &&
            OrderStatus.normalize('${o['status'] ?? ''}') !=
                OrderStatus.cancelled.value &&
            OrderStatus.normalize('${o['status'] ?? ''}') !=
                OrderStatus.delivered.value)
          o,
    ];
  }

  void _showOrderActionAlert(OrderActionLog log, StaffSession me) {
    if (!mounted) return;
    if (log.actionType != OrderActionType.changePreparer &&
        log.actionType != OrderActionType.switchOrder) {
      return;
    }
    if (log.actorRole != 'preparer' || log.actorStaffId == me.id) return;
    final shortId =
        log.orderId.length >= 6 ? log.orderId.substring(0, 6) : log.orderId;
    final detail = log.actionType == OrderActionType.changePreparer
        ? 'غيّر المحضر (${log.previousValue ?? '—'} ← ${log.newValue ?? '—'})'
        : 'بدّل الأوردر${log.reason == null ? '' : ' — ${log.reason}'}';
    void banner() => unawaited(TopCountdownNotification.show(
          context,
          key: const Key('order-action-alert'),
          tone: TopNotificationTone.info,
          title: log.actionType == OrderActionType.changePreparer
              ? 'تم تغيير المحضّر للأوردر'
              : 'تم تبديل الأوردر',
          message: '${log.actorName} $detail • #$shortId',
          actionLabel: 'عرض',
          onAction: () {
            if (!mounted) return;
            ref.read(adminMenuProvider.notifier).state = AdminMenu.orderStatus;
            ref.read(selectedOrderIdProvider.notifier).state = log.orderId;
          },
        ));
    if (log.actionType == OrderActionType.switchOrder) {
      PreparerSwitchNotifications.instance.dispatch(
        sound: AppSoundService.instance.playBeep,
        banner: banner,
      );
      return;
    }
    AppSoundService.instance.playBeep();
    banner();
  }

  void _syncHoldReminderTimer(List<Map<String, dynamic>> orders) {
    final held = _activeHeldOrders(orders);
    if (held.isEmpty) {
      _holdReminderTimer?.cancel();
      _holdReminderTimer = null;
      return;
    }
    if (_holdReminderTimer != null) return;
    _holdReminderTimer = Timer.periodic(const Duration(minutes: 3), (_) {
      if (!mounted) return;
      final latest = ref.read(liveOrdersProvider).valueOrNull ?? const [];
      final stillHeld = _activeHeldOrders(latest);
      if (stillHeld.isEmpty) {
        _holdReminderTimer?.cancel();
        _holdReminderTimer = null;
        return;
      }
      unawaited(_showHoldReminderDialog(stillHeld));
    });
  }

  Future<void> _showHoldReminderDialog(
    List<Map<String, dynamic>> held,
  ) async {
    if (!mounted || _holdReminderDialogOpen || held.isEmpty) return;
    // The periodic timer keeps running, so re-enabling resumes next cycle.
    if (!PreparerSwitchNotifications.instance.enabled) return;
    _holdReminderDialogOpen = true;
    try {
      AppSoundService.instance.unlock();
      AppSoundService.instance.playBeep();
      final now = DateTime.now();
      const detailStyle = TextStyle(fontSize: 13, color: Color(0xFF1F2937));
      await TopCountdownNotification.show(
        context,
        key: const Key('hold-reminder-dialog'),
        dismissKey: const Key('hold-reminder-ack'),
        tone: TopNotificationTone.warning,
        title: 'تنبيه: يوجد أوردر معلق!',
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final o in held)
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: Colors.amber.shade50,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.amber.shade300),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'رقم الأوردر: ${_shortOrderId(o)}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w900,
                              color: Color(0xFF111827),
                            ),
                          ),
                        ),
                        Text(
                          'معلق منذ ${formatHoldDurationLabel(orderHoldSeconds(o, now))}',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            color: Colors.orange.shade900,
                          ),
                        ),
                      ],
                    ),
                    Text(
                      'العميل: ${orderCustomerOf(ref, o).name ?? '—'}'
                      '  •  المحضّر: ${o['preparer_name'] ?? '—'}',
                      style: detailStyle,
                    ),
                    Text(
                      'سبب التعليق: ${orderHoldReason(o) ?? '—'}',
                      style: detailStyle,
                    ),
                  ],
                ),
              ),
          ],
        ),
      );
    } finally {
      _holdReminderDialogOpen = false;
      // Ack restarts the 3-minute cycle while holds remain.
      _holdReminderTimer?.cancel();
      _holdReminderTimer = null;
      final latest = ref.read(liveOrdersProvider).valueOrNull ?? const [];
      _syncHoldReminderTimer(latest);
    }
  }

  static String _shortOrderId(Map<String, dynamic> order) {
    final raw =
        '${order['fujitsu_order_id'] ?? order['pos_receipt_number'] ?? order['id']}';
    return raw.length > 8 ? raw.substring(0, 8) : raw;
  }

  /// Unread count per open support chat when last seen; null until the
  /// first list arrives, which only sets the badges.
  Map<String, int>? _seenUnread;

  /// A customer's new support message: a toast that opens their chat,
  /// unless it is already open.
  void _handleSupportChats(List<SupportChat> chats) {
    if (!mounted) return;
    final previous = _seenUnread;
    _seenUnread = {for (final chat in chats) chat.id: chat.unreadAdminCount};
    if (previous == null) return;
    final viewing = ref.read(adminMenuProvider) == AdminMenu.support
        ? ref.read(selectedSupportChatIdProvider)
        : null;
    final chat = chats
        .where((chat) =>
            chat.id != viewing &&
            chat.unreadAdminCount > (previous[chat.id] ?? 0))
        .firstOrNull;
    if (chat == null) return;
    final l10n = AppLocalizations.of(context)!;
    final preview = l10n.supportNewMessageToast(
      chat.customerName ?? l10n.adminNoName,
      chat.lastMessage ?? '',
    );
    // OS / browser banner when the dashboard tab is in the background.
    unawaited(ref.read(systemAlertsServiceProvider).present(
          id: 'admin-support-${chat.id}-${chat.unreadAdminCount}',
          title: 'سفير ماركت',
          body: preview,
          route: AppRoutes.adminOrders,
        ));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        key: const Key('support-toast'),
        behavior: SnackBarBehavior.floating,
        backgroundColor: Colors.blue.shade900,
        duration: const Duration(seconds: 8),
        content: Row(children: [
          const Icon(Icons.forum_rounded, color: Colors.white),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              preview,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ]),
        action: SnackBarAction(
          label: l10n.supportOpenChat,
          textColor: Colors.amberAccent,
          onPressed: () => _openSupportCenter(chatId: chat.id),
        ),
      ));
  }

  void _openSupportCenter({String? chatId}) {
    ref.read(selectedOrderIdProvider.notifier).state = null;
    ref.read(adminMenuProvider.notifier).state = AdminMenu.support;
    if (chatId != null) {
      ref.read(selectedSupportChatIdProvider.notifier).state = chatId;
    }
  }

  /// Wide enough for the receive-orders customer/products | cart split.
  static const receiveOrdersSplitMinWidth = 900.0;

  /// A phone order just placed: mute its local alarm, then open it.
  void _selectPlacedOrder(String orderId) {
    _locallyPlacedOrderIds.add(orderId);
    ref.read(selectedOrderIdProvider.notifier).state = orderId;
    unawaited(restoreOrderPrepChecklist(ref, orderId));
    ref.read(adminMenuProvider.notifier).state = AdminMenu.orderStatus;
  }

  void _showPinDialog() {
    final pinCtrl = TextEditingController();
    final l10n = AppLocalizations.of(context)!;
    final palette = context.palette;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(children: [
          Icon(Icons.admin_panel_settings, color: palette.accent),
          const SizedBox(width: 8),
          Text(l10n.adminSupervisorPermissions)
        ]),
        content: TextField(
          controller: pinCtrl,
          obscureText: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
              hintText: l10n.adminEnterPinHint,
              border: const OutlineInputBorder()),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: Text(l10n.cancel)),
          FilledButton(
            onPressed: () {
              if (pinCtrl.text == '1234') {
                ref.read(localAdminModeProvider.notifier).state = true;
                Navigator.pop(ctx);
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text(l10n.adminSupervisorModeEnabled),
                    backgroundColor: AppColors.success));
              } else {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text(l10n.adminInvalidPin),
                    backgroundColor: AppColors.secondary));
              }
            },
            child: Text(l10n.adminActivate),
          ),
        ],
      ),
    );
  }

  /// Staff id whose landing section was already chosen this shift.
  String? _landedStaffId;

  @override
  Widget build(BuildContext context) {
    final staffSession = ref.watch(staffSessionProvider);
    if (staffSession == null) {
      _landedStaffId = null;
      return const StaffLoginScreen();
    }

    final l10n = AppLocalizations.of(context)!;
    final isAdmin = ref.watch(localAdminModeProvider);
    final activeMenu = ref.watch(adminMenuProvider);
    final liveOrdersAsync = ref.watch(liveOrdersProvider);
    final userRole = ref.watch(userRoleProvider).value;
    final selectedId = ref.watch(selectedOrderIdProvider);

    final bool isSuperAdmin = userRole == UserRole.admin;
    // Staff session drives tabs; profile admin / PIN still unlocks sidebar tools.
    final bool showAdminFeatures =
        isAdmin || isSuperAdmin || staffSession.isAdmin || staffSession.isTaker;
    // Preparers share the same order-status workspace + new-order alarm bell.
    final bool showOrderAlarms = showAdminFeatures || staffSession.isPreparer;
    // Same blue management chrome for takers/admins and preparers.
    final bool useManagementChrome =
        showAdminFeatures || staffSession.isPreparer;
    final palette = context.palette;

    // Every section the staff member's own flags unlock, in landing order
    // (see staffAllowedMenusProvider). Nothing here depends on `admin` or
    // «فتح إدارة النظام» except the «إدارة النظام» tab itself.
    final allowed = ref.watch(staffAllowedMenusProvider);
    final permissionsPending =
        !staffSession.isAdmin && !staffSession.permissionsLoaded;
    final sidebarMenus = [
      for (final menu in allowed)
        if (AdminMenu.secondary.contains(menu)) menu,
    ];
    final bool showSystemSidebar = sidebarMenus.isNotEmpty;
    final hasTopTabs = allowed.any(AdminMenu.tabs.contains);

    // Land on the first enabled section once per shift, as soon as its
    // permissions are known.
    if (!permissionsPending && _landedStaffId != staffSession.id) {
      _landedStaffId = staffSession.id;
      if (allowed.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final menus = ref.read(staffAllowedMenusProvider);
          if (menus.isEmpty) return;
          ref.read(adminMenuProvider.notifier).state = menus.first;
          ref.read(selectedOrderIdProvider.notifier).state = null;
        });
      }
    } else if (allowed.isNotEmpty && !allowed.contains(activeMenu)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final menus = ref.read(staffAllowedMenusProvider);
        if (menus.isEmpty) return;
        if (!menus.contains(ref.read(adminMenuProvider))) {
          ref.read(adminMenuProvider.notifier).state = menus.first;
        }
      });
    }

    var supportUnread = 0;
    if (showAdminFeatures) {
      supportUnread = ref.watch(supportUnreadTotalProvider);
      // Keep the chats stream alive on every menu, mark customer messages
      // delivered (✓✓) as soon as the dashboard is online, and toast new ones.
      watchAdminSupportDelivered(ref);
      final chats = ref.watch(openSupportChatsProvider).valueOrNull;
      if (chats != null) {
        WidgetsBinding.instance
            .addPostFrameCallback((_) => _handleSupportChats(chats));
      }
    } else {
      _seenUnread = null;
    }

    if (showOrderAlarms) {
      ref.listen(liveOrdersProvider, (previous, next) {
        next.whenData(_handleAlarms);
      });
    }

    // Admin / Reception: 3-minute recurring reminder while any order is held.
    if (staffSession.isAdmin || staffSession.isTaker) {
      ref.listen(liveOrdersProvider, (previous, next) {
        next.whenData(_syncHoldReminderTimer);
      });
      liveOrdersAsync.whenData(_syncHoldReminderTimer);
    } else {
      _holdReminderTimer?.cancel();
      _holdReminderTimer = null;
    }

    // Managers: alert when a preparer changes the preparer / switches.
    if (staffSession.isAdmin) {
      ref.listen(orderActionAlertsProvider, (previous, next) {
        next.whenData((log) => _showOrderActionAlert(log, staffSession));
      });
    }

    // Top-level route PopScope (exact `/admin/orders` page child). canPop is
    // always false so Android back hits onPopInvoked and clears selected
    // order before ever leaving the dashboard.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _handleEscape(allowExit: true);
      },
      child: LayoutBuilder(builder: (context, constraints) {
        final bool isDesktop = constraints.maxWidth >= 850;
        final sidebarVisible = ref.watch(adminSidebarVisibleProvider);
        final splitReceiveOrders =
            constraints.maxWidth >= receiveOrdersSplitMinWidth;

        // At the start edge (the right, in Arabic): ☰ first, then back.
        // AppBar ← uses the same step-back path as the system back button.
        final showDashboardBack = selectedId != null ||
            (GoRouter.maybeOf(context)?.canPop() ?? false);
        final leading = <Widget>[
          if (showSystemSidebar)
            Builder(
              builder: (c) => IconButton(
                key: const Key('admin-menu-toggle'),
                tooltip: l10n.adminToggleMenu,
                icon: const Icon(Icons.menu),
                onPressed: () => isDesktop
                    ? ref.read(adminSidebarVisibleProvider.notifier).state =
                        !sidebarVisible
                    : Scaffold.of(c).openDrawer(),
              ),
            ),
          if (showDashboardBack)
            BackButton(
              key: const Key('admin-dashboard-back'),
              onPressed: () => _handleEscape(allowExit: true),
            ),
        ];

        Widget orderStatusBody() {
          // Never show RealtimeSubscribeException / WebSocket failures: keep
          // the last HTTP snapshot on screen (or a spinner on first load).
          final orders =
              liveOrdersAsync.valueOrNull ?? const <Map<String, dynamic>>[];
          final waitingFirstLoad =
              liveOrdersAsync.isLoading && liveOrdersAsync.valueOrNull == null;
          if (waitingFirstLoad) {
            return const Center(child: CircularProgressIndicator());
          }
          // Only a true first-load HTTP failure has no list yet.
          if (liveOrdersAsync.valueOrNull == null && liveOrdersAsync.hasError) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(l10n.adminErrorWithDetails('${liveOrdersAsync.error}')),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () =>
                        ref.read(liveOrdersProvider.notifier).refresh(),
                    child: Text(l10n.retry),
                  ),
                ],
              ),
            );
          }
          final opened = ref.watch(myOrdersOpenedProvider);
          final detailOrders = opened != null &&
                  '${opened['id']}' == selectedId &&
                  !orders.any((o) => '${o['id']}' == selectedId)
              ? [...orders, opened]
              : orders;
          if (isDesktop) {
            return ResizableColumns(
              layoutId: 'admin-order-status',
              columns: [
                ResizableColumn(
                  flex: 3,
                  minWidth: 240,
                  child: _OrdersList(
                    orders: orders,
                    userRole: userRole,
                    deliveryOnly: staffSession.deliveryOrdersOnly,
                  ),
                ),
                ResizableColumn(
                  flex: 7,
                  minWidth: 360,
                  child: _OrderDetailsView(
                      orders: detailOrders,
                      userRole: userRole,
                      showAdminFeatures: showAdminFeatures,
                      isDesktop: true),
                ),
              ],
            );
          }
          if (selectedId == null) {
            return _OrdersList(
              orders: orders,
              userRole: userRole,
              deliveryOnly: staffSession.deliveryOrdersOnly,
            );
          }
          return _OrderDetailsView(
              orders: detailOrders,
              userRole: userRole,
              showAdminFeatures: showAdminFeatures,
              isDesktop: false);
        }

        final canReceive =
            allowed.contains(AdminMenu.receiveOrders) && showAdminFeatures;
        final canStatus = allowed.contains(AdminMenu.orderStatus);
        final canSearch = allowed.contains(AdminMenu.search);
        final canReports = allowed.contains(AdminMenu.reports);
        final canSystem = allowed.contains(AdminMenu.staff);
        bool can(int menu) => allowed.contains(menu);

        // Never fall through to the orders list: a section that is not granted
        // shows a spinner (redirecting / loading) or the no-permissions state.
        final Widget lockedBody = permissionsPending
            ? const Center(child: CircularProgressIndicator())
            : allowed.isEmpty
                ? const _NoPermissionsView()
                : const Center(child: CircularProgressIndicator());

        final Widget menuBody = switch (activeMenu) {
          AdminMenu.receiveOrders when canReceive => PhoneOrderColumn(
              key: const Key('admin-receive-orders'),
              splitLayout: splitReceiveOrders,
              onPlaced: _selectPlacedOrder,
              onOpenPendingAlternatives: () {
                final pending =
                    ref.read(pendingAlternativeOrderIdsProvider).valueOrNull ??
                        const <String>{};
                final live = ref.read(liveOrdersProvider).valueOrNull ??
                    const <Map<String, dynamic>>[];
                String? firstId;
                for (final order in live) {
                  final id = '${order['id']}';
                  if (pending.contains(id)) {
                    firstId = id;
                    break;
                  }
                }
                firstId ??= pending.isEmpty ? null : pending.first;
                ref.read(pendingSubstituteOnlyProvider.notifier).state = true;
                ref.read(focusPendingAlternativesProvider.notifier).state =
                    true;
                ref.read(orderStatusFilterProvider.notifier).state = null;
                ref.read(selectedOrderIdProvider.notifier).state = firstId;
                ref.read(adminMenuProvider.notifier).state =
                    AdminMenu.orderStatus;
              },
            ),
          AdminMenu.orderStatus when canStatus => orderStatusBody(),
          AdminMenu.products when can(AdminMenu.products) =>
            const _ProductsGridView(),
          AdminMenu.promotions when can(AdminMenu.promotions) =>
            const _PromoProgramsView(),
          AdminMenu.staff when canSystem => const AdminSystemView(),
          AdminMenu.search when canSearch => const AdminOrderSearchView(),
          AdminMenu.reports when canReports => const AdminReportsView(),
          AdminMenu.magazines when can(AdminMenu.magazines) =>
            const AdminMagazinesView(),
          AdminMenu.support when can(AdminMenu.support) =>
            const AdminSupportView(),
          AdminMenu.notifications when can(AdminMenu.notifications) =>
            const AdminNotificationsView(),
          AdminMenu.pendingSubscriptions
              when can(AdminMenu.pendingSubscriptions) =>
            const AdminPendingSubscriptionsView(),
          _ => lockedBody,
        };

        return Focus(
          // Do NOT autofocus / steal keys from TextFields (تلقي الطلبات search).
          // Esc is already handled by HardwareKeyboard above; this only
          // catches bubbling Esc and ignores every other key.
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (node, event) {
            if (event is KeyDownEvent &&
                event.logicalKey == LogicalKeyboardKey.escape) {
              _handleEscape();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: Scaffold(
            resizeToAvoidBottomInset: true,
            backgroundColor:
                palette.isDark ? palette.background : const Color(0xFFF4F6F8),
            drawer: (!isDesktop && showSystemSidebar)
                ? const Drawer(
                    child: SafeArea(child: _SidebarMenu(isDesktop: false)))
                : null,
            appBar: AppBar(
              titleSpacing: MediaQuery.sizeOf(context).width < 768 ? 4 : null,
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    useManagementChrome
                        ? l10n.adminAppBarTitleManagement(l10n.appTitle)
                        : l10n.adminAppBarTitleWorkspace(l10n.appTitle),
                    maxLines: MediaQuery.sizeOf(context).width < 768 ? 1 : null,
                    overflow: MediaQuery.sizeOf(context).width < 768
                        ? TextOverflow.ellipsis
                        : null,
                    style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize:
                            MediaQuery.sizeOf(context).width < 768 ? 15 : 18),
                  ),
                  const SizedBox(height: 3),
                  _AdminHeaderBadges(
                    mobile: MediaQuery.sizeOf(context).width < 768,
                    staff: Container(
                      key: const Key('active-staff-badge'),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Text(
                        staffSession.activeBadgeLabel,
                        maxLines:
                            MediaQuery.sizeOf(context).width < 768 ? 1 : null,
                        overflow: MediaQuery.sizeOf(context).width < 768
                            ? TextOverflow.ellipsis
                            : null,
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          height: 1.2,
                        ),
                      ),
                    ),
                    status: HubStatusPill(
                      onSynced: () => unawaited(
                        ref.read(liveOrdersProvider.notifier).refresh(),
                      ),
                    ),
                  ),
                ],
              ),
              backgroundColor: useManagementChrome
                  ? Colors.blue.shade900
                  : AppColors.primaryDark,
              foregroundColor: Colors.white,
              elevation: 0,
              automaticallyImplyLeading: false,
              bottom: hasTopTabs ? _AdminTopTabs(allowedMenus: allowed) : null,
              leadingWidth: MediaQuery.sizeOf(context).width < 768
                  ? leading.length * 40.0
                  : leading.length * 48.0 + 8,
              leading: leading.isEmpty
                  ? null
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: MediaQuery.sizeOf(context).width < 768
                          ? [
                              for (final item in leading)
                                SizedBox(width: 40, child: item),
                            ]
                          : leading),
              actions: _responsiveAdminActions([
                // «−  100%  +» for the open order page (hidden when none is).
                if (staffSession.isPreparer) const PreparerZoomBar(),
                if (staffSession.isPreparer)
                  const Padding(
                    padding: EdgeInsetsDirectional.only(end: 4),
                    child: _PreparerScoreBadge(),
                  ),
                if (showOrderAlarms) const VoiceNotificationButton(),
                if (showOrderAlarms) ...[
                  Builder(builder: (context) {
                    final muted = ref.watch(adminOrderAlarmMutedProvider);
                    return IconButton(
                      key: const Key('admin-alarm-mute'),
                      tooltip: muted
                          ? 'تشغيل منبّه الطلبات (اضغط مطولاً لإعدادات التنبيهات)'
                          : 'كتم منبّه الطلبات (اضغط مطولاً لإعدادات التنبيهات)',
                      icon: Badge(
                        isLabelVisible: muted,
                        backgroundColor: Colors.orange.shade700,
                        smallSize: 10,
                        child: Icon(
                          muted
                              ? Icons.notifications_off_rounded
                              : Icons.notifications_active_rounded,
                        ),
                      ),
                      onPressed: _onBellPressed,
                      onLongPress: () => unawaited(
                          showPreparerSwitchNotificationMenu(context)),
                    );
                  }),
                  if (allowed.contains(AdminMenu.support))
                    IconButton(
                      key: const Key('support-inbox'),
                      tooltip: l10n.supportCenterTitle,
                      onPressed: _openSupportCenter,
                      icon: Badge(
                        isLabelVisible: supportUnread > 0,
                        backgroundColor: Colors.red,
                        label: Text(
                          unreadLabel(supportUnread),
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 11,
                          ),
                        ),
                        child: const Icon(Icons.forum_rounded),
                      ),
                    ),
                ],
                IconButton(
                  key: const Key('staff-switch'),
                  tooltip: 'تبديل الموظف',
                  icon: const Icon(Icons.switch_account_rounded),
                  onPressed: () async {
                    await ref.read(staffSessionProvider.notifier).switchStaff();
                    ref.read(adminMenuProvider.notifier).state =
                        AdminMenu.orderStatus;
                    ref.read(localAdminModeProvider.notifier).state = false;
                  },
                ),
                IconButton(
                  key: const Key('staff-logout'),
                  tooltip: 'تسجيل خروج',
                  icon: const Icon(Icons.logout_rounded),
                  onPressed: () async {
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('تسجيل الخروج'),
                        content: const Text(
                          'سيتم إنهاء جلسة الموظف وتسجيل الخروج من حساب التطبيق بالكامل.',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('إلغاء'),
                          ),
                          FilledButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('تسجيل خروج'),
                          ),
                        ],
                      ),
                    );
                    if (confirmed != true) return;
                    await ref
                        .read(staffSessionProvider.notifier)
                        .logoutDevice();
                    ref.read(adminMenuProvider.notifier).state =
                        AdminMenu.orderStatus;
                    ref.read(localAdminModeProvider.notifier).state = false;
                    if (context.mounted) context.go('/home');
                  },
                ),
                if (!isSuperAdmin && staffSession.isAdmin)
                  IconButton(
                    tooltip: isAdmin
                        ? l10n.adminCloseManagement
                        : l10n.adminEnableManagement,
                    icon: Icon(
                        isAdmin ? Icons.lock_open_rounded : Icons.lock_rounded),
                    onPressed: () {
                      if (isAdmin) {
                        ref.read(localAdminModeProvider.notifier).state = false;
                        ref.read(adminMenuProvider.notifier).state =
                            AdminMenu.receiveOrders;
                      } else {
                        _showPinDialog();
                      }
                    },
                  ),
                IconButton(
                    tooltip: l10n.adminExitToStore,
                    icon: const Icon(Icons.exit_to_app_rounded),
                    onPressed: () => context.go('/home')),
                const SizedBox(width: 8),
              ], MediaQuery.sizeOf(context).width < 768),
            ),
            body: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (_) {
                if (kIsWeb) AppSoundService.instance.unlock();
              },
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (isDesktop && showSystemSidebar)
                    AnimatedContainer(
                      key: const Key('admin-sidebar'),
                      duration: const Duration(milliseconds: 250),
                      curve: Curves.easeInOutCubic,
                      width: sidebarVisible ? _SidebarMenu.width : 0,
                      clipBehavior: Clip.hardEdge,
                      decoration: const BoxDecoration(),
                      child: const OverflowBox(
                        alignment: AlignmentDirectional.centerStart,
                        minWidth: _SidebarMenu.width,
                        maxWidth: _SidebarMenu.width,
                        child: _SidebarMenu(isDesktop: true),
                      ),
                    ),
                  Expanded(
                    child: Column(
                      children: [
                        const VoiceUnlockBanner(),
                        const OrderVoiceListener(),
                        Expanded(child: menuBody),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }),
    );
  }
}

class _AdminHeaderBadges extends StatelessWidget {
  const _AdminHeaderBadges({
    required this.mobile,
    required this.staff,
    required this.status,
  });

  final bool mobile;
  final Widget staff;
  final Widget status;

  @override
  Widget build(BuildContext context) {
    if (mobile) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: staff),
          const SizedBox(width: 6),
          status,
        ],
      );
    }
    return Wrap(
      spacing: 6,
      runSpacing: 3,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [staff, status],
    );
  }
}

List<Widget> _responsiveAdminActions(List<Widget> actions, bool mobile) {
  if (!mobile) return actions;
  final visible = <Widget>[];
  final overflow = <IconButton>[];
  for (final action in actions) {
    if (action is IconButton && action.key != const Key('support-inbox')) {
      overflow.add(action);
    } else if (action is SizedBox &&
        action.child == null &&
        action.width == 8) {
      continue;
    } else {
      visible.add(action);
    }
  }
  return [
    for (final action in visible)
      if (action is PreparerZoomBar || action is Padding)
        action
      else
        IconButtonTheme(
          data: IconButtonThemeData(
            style: IconButton.styleFrom(
              minimumSize: const Size(38, 40),
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              foregroundColor: Colors.white,
            ),
          ),
          child: SizedBox(width: 38, child: action),
        ),
    if (overflow.isNotEmpty)
      SizedBox(
        width: 38,
        child: PopupMenuButton<int>(
          key: const Key('admin-appbar-more'),
          tooltip: 'المزيد',
          padding: EdgeInsets.zero,
          icon: const Icon(Icons.more_vert_rounded, color: Colors.white),
          onSelected: (index) => overflow[index].onPressed?.call(),
          itemBuilder: (_) => [
            for (var i = 0; i < overflow.length; i++)
              PopupMenuItem<int>(
                key: overflow[i].key,
                value: i,
                child: Row(
                  children: [
                    overflow[i].icon,
                    const SizedBox(width: 12),
                    Flexible(child: Text(overflow[i].tooltip ?? '')),
                  ],
                ),
              ),
          ],
        ),
      ),
    const SizedBox(width: 4),
  ];
}

// ==========================================
// 3. القائمة الجانبية (Sidebar)
// ==========================================
class _SidebarMenu extends ConsumerWidget {
  static const width = 220.0;

  final bool isDesktop;
  const _SidebarMenu({required this.isDesktop});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final activeMenu = ref.watch(adminMenuProvider);
    final palette = context.palette;
    final supportUnread = ref.watch(supportUnreadTotalProvider);
    // Only the secondary sections live here; the five main ones are the
    // tabs under the AppBar ([_AdminTopTabs]). Each entry follows the active
    // staff member's own flag — never the device's Auth profile.
    final allowed = ref.watch(staffAllowedMenusProvider);
    bool can(int menu) => allowed.contains(menu);

    final entries = <({int menu, String label, IconData icon})>[
      if (can(AdminMenu.products))
        (
          menu: AdminMenu.products,
          label: l10n.adminMenuProducts,
          icon: Icons.inventory_2
        ),
      if (can(AdminMenu.promotions))
        (
          menu: AdminMenu.promotions,
          label: 'برامج الترويج',
          icon: Icons.local_offer_rounded
        ),
      if (can(AdminMenu.magazines))
        (
          menu: AdminMenu.magazines,
          label: l10n.magazines,
          icon: Icons.menu_book_rounded
        ),
      if (can(AdminMenu.support))
        (
          menu: AdminMenu.support,
          label: l10n.supportCenterTitle,
          icon: Icons.forum_rounded
        ),
      if (can(AdminMenu.notifications))
        (
          menu: AdminMenu.notifications,
          label: l10n.adminSendNotifications,
          icon: Icons.campaign_rounded
        ),
      if (can(AdminMenu.pendingSubscriptions))
        (
          menu: AdminMenu.pendingSubscriptions,
          label: l10n.adminMenuPendingSubscriptions,
          icon: Icons.workspace_premium_rounded
        ),
    ];

    // Material, not a coloured Container: the tiles paint their selected
    // colour and ripple on it.
    return SizedBox(
      width: isDesktop ? width : double.infinity,
      child: Material(
        color: palette.card,
        child: ListView(
          children: [
            for (final entry in entries) ...[
              ListTile(
                key: Key('admin-menu-${entry.menu}'),
                leading: entry.menu == AdminMenu.support
                    ? Badge(
                        key: const Key('support-menu-badge'),
                        isLabelVisible: supportUnread > 0,
                        backgroundColor: Colors.red,
                        label: Text(
                          unreadLabel(supportUnread),
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 11,
                          ),
                        ),
                        child: Icon(entry.icon,
                            color: activeMenu == entry.menu
                                ? palette.accent
                                : palette.muted),
                      )
                    : Icon(entry.icon,
                        color: activeMenu == entry.menu
                            ? palette.accent
                            : palette.muted),
                title: Text(entry.label,
                    style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: activeMenu == entry.menu
                            ? palette.accent
                            : palette.muted)),
                selected: activeMenu == entry.menu,
                selectedTileColor: palette.accent.withValues(alpha: 0.1),
                onTap: () {
                  ref.read(adminMenuProvider.notifier).state = entry.menu;
                  ref.read(selectedOrderIdProvider.notifier).state =
                      null; // تفريغ التحديد
                  if (!isDesktop) {
                    Navigator.pop(context); // قفل الـ Drawer في الموبايل
                  }
                },
              ),
              if (entry.menu == AdminMenu.promotions)
                ListTile(
                  key: const Key('admin-menu-shelf-labels'),
                  leading: Icon(Icons.sell_outlined, color: palette.muted),
                  title: Text('ملصقات الرفوف',
                      style: TextStyle(
                          fontWeight: FontWeight.bold, color: palette.muted)),
                  onTap: () {
                    if (!isDesktop) Navigator.pop(context);
                    openShelfLabels(context);
                  },
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// «برامج الترويج» for staff with `can_manage_promotions`, reachable without
/// «إدارة المنتجات» — the item dialog has its own product search.
class _PromoProgramsView extends StatelessWidget {
  const _PromoProgramsView();

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      key: const Key('admin-promo-programs'),
      color: palette.isDark ? palette.background : const Color(0xFFF4F6F8),
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'برامج الترويج',
            style: TextStyle(fontSize: 24, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 6),
          Text(
            'إنشاء عروض أسعار مؤقتة تُرسل إلى فوجيتسو.',
            style: TextStyle(color: palette.muted),
          ),
          const SizedBox(height: 20),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              FilledButton.icon(
                key: const Key('promo-programs-create'),
                onPressed: () => showPromoProgramTypeDialog(context),
                icon: const Icon(Icons.local_offer_rounded),
                label: const Text('إنشاء برنامج ترويج'),
              ),
              FilledButton.tonalIcon(
                key: const Key('promo-programs-item'),
                onPressed: () => showItemPromoProgramDialog(context),
                icon: const Icon(Icons.qr_code_2_rounded),
                label: const Text('ترويج صنف'),
              ),
              FilledButton.tonalIcon(
                key: const Key('promo-programs-shelf-labels'),
                onPressed: () => openShelfLabels(context),
                icon: const Icon(Icons.sell_outlined),
                label: const Text('ملصقات الرفوف'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Non-admin staff with no enabled section: never fall back to orders.
class _NoPermissionsView extends StatelessWidget {
  const _NoPermissionsView();

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Center(
      key: const Key('admin-no-permissions'),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock_outline_rounded, size: 56, color: palette.muted),
            const SizedBox(height: 12),
            const Text(
              'لا توجد صلاحيات مفعّلة لهذا الحساب — يرجى مراجعة المدير',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
            ),
          ],
        ),
      ),
    );
  }
}

// ==========================================
// 3b. شريط التبويبات العلوي (الأقسام الخمسة الرئيسية)
// ==========================================
class _AdminTopTabs extends ConsumerWidget implements PreferredSizeWidget {
  const _AdminTopTabs({required this.allowedMenus});

  final List<int> allowedMenus;

  static const height = 46.0;

  @override
  Size get preferredSize => const Size.fromHeight(height);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final palette = context.palette;
    final active = ref.watch(adminMenuProvider);
    final allTabs = <({int menu, String label, IconData icon})>[
      (
        menu: AdminMenu.receiveOrders,
        label: l10n.adminMenuReceiveOrders,
        icon: Icons.headset_mic
      ),
      (
        menu: AdminMenu.orderStatus,
        label: l10n.adminMenuOrderStatus,
        icon: Icons.shopping_bag
      ),
      (menu: AdminMenu.search, label: 'بحث', icon: Icons.search_rounded),
      (
        menu: AdminMenu.reports,
        label: l10n.adminMenuReports,
        icon: Icons.pie_chart_rounded
      ),
      (
        menu: AdminMenu.staff,
        label: 'إدارة النظام',
        icon: Icons.settings_rounded
      ),
    ];
    final tabs = [
      for (final tab in allTabs)
        if (allowedMenus.contains(tab.menu)) tab,
    ];

    return Container(
      key: const Key('admin-top-tabs'),
      height: height,
      decoration: BoxDecoration(
        color: palette.card,
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: constraints.maxWidth),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (final tab in tabs)
                  _AdminTab(
                    key: Key('admin-tab-${tab.menu}'),
                    label: tab.label,
                    icon: tab.icon,
                    selected: active == tab.menu,
                    onTap: () {
                      ref.read(adminMenuProvider.notifier).state = tab.menu;
                      ref.read(selectedOrderIdProvider.notifier).state = null;
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AdminTab extends StatelessWidget {
  const _AdminTab({
    super.key,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final color = selected ? palette.accent : palette.muted;
    return InkWell(
      onTap: onTap,
      child: Container(
        height: _AdminTopTabs.height - 1,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: selected ? palette.accent : Colors.transparent,
              width: 3,
            ),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontWeight: selected ? FontWeight.w900 : FontWeight.w700,
                fontSize: 14,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PendingSubstituteFilterChip extends ConsumerWidget {
  const _PendingSubstituteFilterChip();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = (ref.watch(pendingAlternativeOrderIdsProvider).valueOrNull ??
            const <String>{})
        .length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: InputChip(
          key: const Key('pending-substitute-filter-chip'),
          label: Text('فلتر: طلبات بها بدائل ($count)'),
          onDeleted: () {
            ref.read(pendingSubstituteOnlyProvider.notifier).state = false;
          },
          deleteIcon: const Icon(Icons.close, size: 16),
        ),
      ),
    );
  }
}

// ==========================================
// 4. قائمة الطلبات (Orders List)
// ==========================================
class _OrdersList extends ConsumerWidget {
  final List<Map<String, dynamic>> orders;
  final UserRole? userRole;
  final bool deliveryOnly;
  const _OrdersList({
    required this.orders,
    required this.userRole,
    this.deliveryOnly = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final selectedId = ref.watch(selectedOrderIdProvider);
    final statusFilter = ref.watch(orderStatusFilterProvider);
    final palette = context.palette;

    var roleOrders = orders;
    if (deliveryOnly || userRole == UserRole.driver) {
      roleOrders = orders.where((o) {
        final status = OrderStatus.normalize('${o['status'] ?? ''}');
        return status == OrderStatus.readyForDelivery.value ||
            status == OrderStatus.outForDelivery.value;
      }).toList();
    }

    final defs = orderFilterDefs(
      all: l10n.all,
      fresh: l10n.statusNew,
      delayed: l10n.adminStatusDelayedShort,
      preparing: l10n.adminStatusPreparingShort,
      forDriver: l10n.adminStatusReadyForDriverShort,
      delivery: l10n.adminStatusDeliveryShort,
      completed: l10n.adminStatusCompletedShort,
      cancelled: l10n.adminStatusCancelledShort,
      active: 'نشط',
    );

    final staff = ref.watch(staffSessionProvider);
    final isPreparer = staff?.isPreparer == true;
    final myOrdersOpen = isPreparer && ref.watch(myOrdersOpenProvider);
    final myOrdersToggle = !isPreparer
        ? null
        : Container(
            color: palette.card,
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
            child: SegmentedButton<bool>(
              key: const Key('my-orders-toggle'),
              showSelectedIcon: false,
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              segments: const [
                ButtonSegment(
                  value: false,
                  icon: Icon(Icons.list_alt_rounded, size: 18),
                  label: Text('كل الطلبات'),
                ),
                ButtonSegment(
                  value: true,
                  icon: Icon(Icons.person_pin_rounded, size: 18),
                  label: Text('طلباتي', key: Key('my-orders-tab')),
                ),
              ],
              selected: {myOrdersOpen},
              onSelectionChanged: (v) =>
                  ref.read(myOrdersOpenProvider.notifier).state = v.first,
            ),
          );
    if (myOrdersOpen) {
      final customers = ref.watch(liveOrderCustomersProvider);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          myOrdersToggle!,
          Expanded(
            child: PreparerMyOrdersView(
              key: ValueKey('my-orders-${staff!.id}'),
              staff: staff,
              liveOrders: orders,
              selectedId: selectedId,
              customerNameOf: (o) {
                final own = '${o['customer_name'] ?? ''}'.trim();
                if (own.isNotEmpty) return own;
                return customers['${o['user_id']}']?.fullName;
              },
              onOpen: (o) {
                final id = '${o['id']}';
                ref.read(myOrdersOpenedProvider.notifier).state = o;
                ref.read(selectedOrderIdProvider.notifier).state = id;
                unawaited(restoreOrderPrepChecklist(ref, id));
              },
            ),
          ),
        ],
      );
    }
    final switchedMine = staff?.isPreparer == true
        ? [
            for (final o in roleOrders)
              if (orderIsSwitched(o) &&
                  o['prep_completed_at'] == null &&
                  (o['preparer_name']?.toString().trim() == staff!.name))
                o,
          ]
        : const <Map<String, dynamic>>[];

    // One clock for the whole list: the countdowns, the late filter and the
    // tab counts all read the same `now`, so they never disagree.
    // Preparers: ignore item-based «متأخر» on locked «جديد» so size cannot
    // be inferred from the delayed tab before «بدء التجهيز».
    bool matchesFilter(Map<String, dynamic> o, String? filter, DateTime now) {
      if (filter == delayedOrderFilter &&
          preparerItemsLocked(staff: staff, order: o)) {
        return false;
      }
      return orderMatchesFilter(o, filter, now: now);
    }

    final canQuickSearch = staffAllows(staff, AdminPermission.searchOrders);
    final searchOpen =
        canQuickSearch && ref.watch(orderQuickSearchOpenProvider);
    final searchQuery =
        searchOpen ? ref.watch(orderQuickSearchQueryProvider).trim() : '';
    final searching = searchQuery.isNotEmpty;

    return LiveClock(
      // Any open order keeps its «د X» elapsed badge ticking.
      active: roleOrders.any((o) => orderClosedAt(o) == null),
      builder: (context, now) {
        final counts = {
          for (final def in defs)
            def.filter: roleOrders
                .where((o) => matchesFilter(o, def.filter, now))
                .length,
        };
        // Quick search spans every visible order, ignoring the status chip.
        final substituteOnly = ref.watch(pendingSubstituteOnlyProvider);
        final pendingIds =
            ref.watch(pendingAlternativeOrderIdsProvider).valueOrNull ??
                const <String>{};
        final visibleOrders = searching
            ? [
                for (final o in roleOrders)
                  if (orderMatchesQuickSearch(
                    o,
                    searchQuery,
                    customerName: orderCustomerOf(ref, o).name,
                    customerPhone: orderCustomerOf(ref, o).phone,
                  ))
                    o,
              ]
            : [
                for (final o in roleOrders)
                  if (substituteOnly
                      ? pendingIds.contains('${o['id']}')
                      : matchesFilter(o, statusFilter, now))
                    o,
              ];
        if (searching) {
          final daily = parseDailyOrderQuery(searchQuery);
          if (daily != null) {
            visibleOrders.sort((a, b) {
              final aHit = storedDailyOrderNumber(a) == daily ? 0 : 1;
              final bHit = storedDailyOrderNumber(b) == daily ? 0 : 1;
              return aHit.compareTo(bHit);
            });
          }
        }

        final queueHead = oldestWaitingOrder(roleOrders, now);
        final queueHeadId = queueHead == null ? null : '${queueHead['id']}';
        final workload = staff != null && staff.isPreparer
            ? PreparerQueue(roleOrders, preparerName: staff.name, now: now)
                .workloadBlock
            : null;

        return Column(
          children: [
            if (myOrdersToggle != null)
              SizedBox(width: double.infinity, child: myOrdersToggle),
            Container(
              width: double.infinity,
              color: palette.card,
              padding: const EdgeInsets.all(10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: OrderFilterTabs(
                      defs: defs,
                      counts: counts,
                      selected: searching ? '__search__' : statusFilter,
                      onSelected: (filter) {
                        ref.read(orderQuickSearchOpenProvider.notifier).state =
                            false;
                        ref.read(orderQuickSearchQueryProvider.notifier).state =
                            '';
                        ref.read(orderStatusFilterProvider.notifier).state =
                            filter;
                      },
                    ),
                  ),
                  if (canQuickSearch)
                    IconButton(
                      key: const Key('orders-quick-search-toggle'),
                      tooltip: 'بحث سريع',
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        searchOpen
                            ? Icons.search_off_rounded
                            : Icons.search_rounded,
                        color: searchOpen ? palette.accent : palette.muted,
                      ),
                      onPressed: () {
                        final open = !searchOpen;
                        ref.read(orderQuickSearchOpenProvider.notifier).state =
                            open;
                        if (!open) {
                          ref
                              .read(orderQuickSearchQueryProvider.notifier)
                              .state = '';
                        }
                      },
                    ),
                ],
              ),
            ),
            if (searchOpen)
              _OrderQuickSearchBar(
                resultCount: searching ? visibleOrders.length : null,
              ),
            if (ref.watch(pendingSubstituteOnlyProvider))
              const _PendingSubstituteFilterChip(),
            if (workload != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                child: PreparerBlockBanner(
                  key: const Key('preparer-queue-banner'),
                  block: workload,
                  onTap: workload.order == null
                      ? null
                      : () {
                          final id = '${workload.order!['id']}';
                          ref.read(selectedOrderIdProvider.notifier).state = id;
                          unawaited(restoreOrderPrepChecklist(ref, id));
                        },
                ),
              ),
            if (switchedMine.isNotEmpty)
              Material(
                color: Colors.deepOrange.shade50,
                child: InkWell(
                  key: const Key('switched-orders-banner'),
                  onTap: () {
                    ref.read(selectedOrderIdProvider.notifier).state =
                        '${switchedMine.first['id']}';
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                    child: Row(
                      children: [
                        Icon(Icons.swap_horiz_rounded,
                            color: Colors.deepOrange.shade800),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'أوردرات مبدّلة / بانتظار استكمال (${switchedMine.length}) — اضغط للرجوع واستكمال الأوردر',
                            style: TextStyle(
                              fontWeight: FontWeight.w900,
                              color: Colors.deepOrange.shade900,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        TextButton(
                          key: const Key('resume-switched-from-banner'),
                          onPressed: () async {
                            final order = switchedMine.first;
                            final orderId = '${order['id']}';
                            final patch = <String, dynamic>{
                              'is_switched': false,
                              'switch_reason': null,
                            };
                            if (orderIsOnHold(order)) {
                              patch['total_hold_seconds'] =
                                  orderHoldSeconds(order, now);
                              patch['is_on_hold'] = false;
                              patch['hold_started_at'] = null;
                            }
                            try {
                              await updateOrderRow(
                                  Supabase.instance.client, orderId, patch);
                              unawaited(logOrderAction(
                                Supabase.instance.client,
                                orderId: orderId,
                                actionType: OrderActionType.resumeOrder,
                                staff: staff,
                                previousValue: 'مبدّل',
                                newValue: 'استكمال',
                              ));
                              ref.read(selectedOrderIdProvider.notifier).state =
                                  orderId;
                            } catch (_) {}
                          },
                          child: const Text('استكمال الأوردر'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            const Divider(height: 1),
            Expanded(
              child: visibleOrders.isEmpty
                  ? Center(
                      child: Text(
                          searching
                              ? 'لا توجد طلبات مطابقة لبحثك'
                              : l10n.adminNoOrders,
                          key: searching
                              ? const Key('orders-quick-search-empty')
                              : null,
                          style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: palette.muted)))
                  : ListView.builder(
                      padding: const EdgeInsets.all(12),
                      itemCount: visibleOrders.length +
                          (!searching &&
                                  ref
                                      .read(liveOrdersProvider.notifier)
                                      .canLoadMore
                              ? 1
                              : 0),
                      itemBuilder: (context, index) {
                        if (index >= visibleOrders.length) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Center(
                              child: TextButton.icon(
                                onPressed: () => ref
                                    .read(liveOrdersProvider.notifier)
                                    .loadMore(),
                                icon: const Icon(Icons.expand_more, size: 18),
                                label: const Text('تحميل المزيد'),
                              ),
                            ),
                          );
                        }
                        final order = visibleOrders[index];
                        return _OrderCard(
                          order: order,
                          now: now,
                          isSelected: order['id'] == selectedId,
                          queueHead: queueHead,
                          isQueueHead: '${order['id']}' == queueHeadId,
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

class _OrderQuickSearchBar extends ConsumerStatefulWidget {
  const _OrderQuickSearchBar({required this.resultCount});

  /// Null while the query is empty.
  final int? resultCount;

  @override
  ConsumerState<_OrderQuickSearchBar> createState() =>
      _OrderQuickSearchBarState();
}

class _OrderQuickSearchBarState extends ConsumerState<_OrderQuickSearchBar> {
  late final TextEditingController _controller = TextEditingController(
    text: ref.read(orderQuickSearchQueryProvider),
  );

  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  /// Filters the in-memory list once typing pauses (~200ms) so every
  /// keystroke does not rebuild the whole orders column.
  void _onChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 200), () {
      if (!mounted) return;
      ref.read(orderQuickSearchQueryProvider.notifier).state = value;
    });
  }

  void _close() {
    _debounce?.cancel();
    _controller.clear();
    ref.read(orderQuickSearchQueryProvider.notifier).state = '';
    ref.read(orderQuickSearchOpenProvider.notifier).state = false;
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final count = widget.resultCount;
    return Container(
      color: palette.card,
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              key: const Key('orders-quick-search-field'),
              controller: _controller,
              autofocus: true,
              textInputAction: TextInputAction.search,
              onChanged: _onChanged,
              decoration: InputDecoration(
                isDense: true,
                hintText:
                    'ابحث برقم الطلب، كود العميل، الاسم، الهاتف، أو الشارع...',
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                suffixIcon: IconButton(
                  key: const Key('orders-quick-search-clear'),
                  tooltip: 'إغلاق البحث',
                  icon: const Icon(Icons.close_rounded, size: 20),
                  onPressed: _close,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              ),
            ),
          ),
          if (count != null) ...[
            const SizedBox(width: 8),
            Container(
              key: const Key('orders-quick-search-count'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: palette.accent.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                'نتائج: $count',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 12,
                  color: palette.accent,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _OrderCard extends ConsumerWidget {
  const _OrderCard({
    required this.order,
    required this.now,
    required this.isSelected,
    this.queueHead,
    this.isQueueHead = false,
  });

  final Map<String, dynamic> order;
  final DateTime now;
  final bool isSelected;
  final Map<String, dynamic>? queueHead;
  final bool isQueueHead;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = context.palette;
    final staff = ref.watch(staffSessionProvider);
    final itemsLocked = preparerItemsLocked(staff: staff, order: order);
    final customerName = orderCustomerOf(ref, order).name;
    final id = order['id'].toString();
    final daily = storedDailyOrderNumber(order);
    final displayId =
        daily != null ? '$daily' : (id.length >= 6 ? id.substring(0, 6) : id);
    // Hide item-count-based countdown on locked «جديد» cards so preparers
    // cannot infer order size from the allowed prep window.
    final status = OrderStatus.normalize('${order['status'] ?? ''}');
    final prepStillOpen = status == OrderStatus.pending.value ||
        (status == OrderStatus.preparing.value &&
            order['prep_completed_at'] == null);
    // Countdown only while the order is new or still being prepared.
    // After prep closes, show the order creation time instead.
    final countdown =
        (itemsLocked || !prepStillOpen) ? null : orderPrepCountdown(order, now);
    final createdStamp =
        prepStillOpen ? null : adminOrderCreatedStamp(order['created_at']);
    final preparerName = order['preparer_name']?.toString().trim();
    final driverName = order['driver_name']?.toString().trim();

    final Widget total = itemsLocked
        ? Row(
            key: const Key('card-total-hidden'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.lock_outline_rounded, size: 14, color: palette.muted),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  'الإجمالي مخفي',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.muted,
                    fontWeight: FontWeight.w700,
                    fontSize: 12.5,
                  ),
                ),
              ),
            ],
          )
        : Text(
            AppCurrency.of(
                double.tryParse(order['total_amount'].toString()) ?? 0),
            style:
                TextStyle(color: palette.accent, fontWeight: FontWeight.bold),
          );
    final paymentBadge = order['payment_method'] != null &&
            '${order['payment_method']}'.isNotEmpty
        ? PaymentMethodBadge(method: '${order['payment_method']}')
        : null;

    return InkWell(
      onTap: () {
        final nextId = order['id'].toString();
        ref.read(selectedOrderIdProvider.notifier).state = nextId;
        unawaited(restoreOrderPrepChecklist(ref, nextId));
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        decoration: BoxDecoration(
          color: isSelected
              ? (palette.isDark
                  ? Colors.blue.withValues(alpha: 0.15)
                  : Colors.blue.shade50)
              : palette.card,
          border: Border.all(
              color: isSelected ? Colors.blue : palette.border,
              width: isSelected ? 2 : 1),
          borderRadius: BorderRadius.circular(12),
        ),
        // The pastel prep fill sits behind the text, inside the border, so
        // the selected highlight stays on top. Done / cancelled orders have
        // no countdown and keep the plain card.
        child: ClipRRect(
          borderRadius: BorderRadius.circular(isSelected ? 10 : 11),
          child: Stack(
            children: [
              if (countdown != null)
                Positioned.fill(child: PrepCardFill(countdown: countdown)),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(daily != null ? 'طلب #$displayId' : '#$displayId',
                            style: const TextStyle(
                                fontWeight: FontWeight.w900, fontSize: 16)),
                        if (daily != null)
                          Padding(
                            padding: const EdgeInsetsDirectional.only(start: 6),
                            child: Text(
                              'ID: ${id.length > 6 ? id.substring(0, 6) : id}',
                              style: TextStyle(
                                fontSize: 11,
                                color: palette.muted,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        const Spacer(),
                        if (orderElapsed(order, now) case final elapsed?)
                          OrderElapsedMinutesBadge(
                            minutes: elapsed.inMinutes,
                            frozen: orderClosedAt(order) != null,
                          ),
                        const Spacer(),
                        DashboardStatusBadge(
                            status: '${order['status'] ?? ''}'),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(children: [
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 6),
                        child: OrderSourceBadge(
                          orderSource: order['order_source']?.toString(),
                          compact: true,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          [
                            if ((customerName ?? '').isNotEmpty) customerName,
                            if (orderCustomerCode(order) != null)
                              'كود: ${orderCustomerCode(order)}',
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: palette.muted),
                        ),
                      ),
                    ]),
                    if ((preparerName != null && preparerName.isNotEmpty) ||
                        (driverName != null && driverName.isNotEmpty))
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            if (preparerName != null && preparerName.isNotEmpty)
                              _StaffIconChip(
                                icon: Icons.inventory_2_outlined,
                                iconSize: 14,
                                name: preparerName,
                              ),
                            if (driverName != null && driverName.isNotEmpty)
                              _StaffIconChip(
                                icon: Icons.two_wheeler_rounded,
                                iconSize: 15,
                                name: driverName,
                              ),
                          ],
                        ),
                      ),
                    if (orderIsSwitched(order))
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Container(
                          key: const Key('card-switched-badge'),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.deepOrange.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Row(
                            children: [
                              Icon(Icons.swap_horiz_rounded,
                                  size: 14, color: Colors.deepOrange),
                              SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  'المحضر بدّل الأوردر — العداد شغال عليه',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w900,
                                    color: Colors.deepOrange,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (orderIsOnHold(order))
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Container(
                          key: const Key('card-hold-badge'),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.amber.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.pause_circle_filled_rounded,
                                  size: 14, color: Color(0xFFF57F17)),
                              SizedBox(width: 4),
                              Text(
                                'موقوف مؤقتاً (معلق)',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w900,
                                  color: Color(0xFFF57F17),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    Builder(builder: (_) {
                      final pendingIds = ref
                              .watch(pendingAlternativeOrderIdsProvider)
                              .valueOrNull ??
                          const {};
                      if (!pendingIds.contains(id)) {
                        return const SizedBox.shrink();
                      }
                      return Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.deepOrange.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.swap_horiz_rounded,
                                  size: 14, color: Colors.deepOrange),
                              SizedBox(width: 4),
                              Text(
                                'بدائل بانتظار الرد',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.deepOrange,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }),
                    if (staff?.isAdmin == true || staff?.isTaker == true)
                      OrderAuditCardChip(order: order),
                    if (status == OrderStatus.pending.value)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              OrderWaitingBadge(
                                createdAt: order['created_at'],
                                now: now,
                              ),
                              if (isQueueHead)
                                FifoPriorityBadge(
                                    key: Key('fifo-priority-$id')),
                            ],
                          ),
                        ),
                      ),
                    if (itemsLocked &&
                        queueHead != null &&
                        !isQueueHead &&
                        isWaitingForPreparer(order, now))
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: InkWell(
                          key: Key('fifo-locked-$id'),
                          onTap: () => showPreparerBlockSnack(
                            context,
                            PreparerBlock(
                              PreparerBlockReason.fifo,
                              fifoClaimMessage(queueHead!),
                              order: queueHead,
                            ),
                          ),
                          child: Text(
                            fifoLockedLabel(queueHead!),
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              color: Colors.blueGrey.shade700,
                            ),
                          ),
                        ),
                      ),
                    const SizedBox(height: 8),
                    // Bottom row: total · countdown (centered) · payment.
                    // Locked preparer «جديد» cards: no item-count pill / timer.
                    if (itemsLocked)
                      Row(
                        children: [
                          Expanded(child: total),
                          Container(
                            key: const Key('card-items-locked-pill'),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.blueGrey.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.lock_outline_rounded,
                                    size: 14, color: Colors.blueGrey),
                                SizedBox(width: 4),
                                Text(
                                  'أصناف مخفية',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w900,
                                    color: Colors.blueGrey,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (paymentBadge != null) ...[
                            const SizedBox(width: 8),
                            paymentBadge,
                          ],
                        ],
                      )
                    else if (countdown == null && createdStamp == null)
                      Row(
                        children: [
                          Expanded(child: total),
                          if (paymentBadge != null) paymentBadge,
                        ],
                      )
                    else
                      Row(
                        children: [
                          Expanded(
                            child: Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: AlignmentDirectional.centerStart,
                                child: total,
                              ),
                            ),
                          ),
                          if (createdStamp != null)
                            Text(
                              createdStamp,
                              key: const Key('order-created-stamp'),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: palette.muted,
                              ),
                            )
                          else if (orderIsOnHold(order))
                            Container(
                              key: const Key('prep-timer-held'),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                color: Colors.amber.shade100,
                                borderRadius: BorderRadius.circular(8),
                                border:
                                    Border.all(color: Colors.amber.shade400),
                              ),
                              child: Text(
                                'موقوف مؤقتاً (معلق)',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.amber.shade900,
                                ),
                              ),
                            )
                          else if (countdown != null)
                            PrepCountdownLabel(countdown: countdown)
                          else
                            const SizedBox.shrink(),
                          Expanded(
                            child: Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: paymentBadge == null
                                  ? const SizedBox.shrink()
                                  : FittedBox(
                                      fit: BoxFit.scaleDown,
                                      alignment: AlignmentDirectional.centerEnd,
                                      child: paymentBadge,
                                    ),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ==========================================
// 5. عرض تفاصيل الطلب (بطاقة مضغوطة بالوسط + إجراءات لأعلى)
// ==========================================
class _OrderDetailsView extends ConsumerWidget {
  final List<Map<String, dynamic>> orders;
  final UserRole? userRole;
  final bool showAdminFeatures;
  final bool isDesktop;

  const _OrderDetailsView(
      {required this.orders,
      required this.userRole,
      required this.showAdminFeatures,
      required this.isDesktop});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final selectedId = ref.watch(selectedOrderIdProvider);
    final palette = context.palette;
    if (selectedId == null) {
      return Center(
          child: Text(l10n.adminSelectOrderFromList,
              style: TextStyle(color: palette.muted)));
    }

    final order =
        orders.firstWhere((o) => o['id'] == selectedId, orElse: () => {});
    if (order.isEmpty) return const SizedBox();

    var customer = orderCustomerOf(ref, order);
    final mine = ref.watch(myOrdersOpenedProvider);
    final fromMine = mine != null && '${mine['id']}' == selectedId;
    if (fromMine && customer.name == null && order['user_id'] != null) {
      final uid = '${order['user_id']}';
      final profile =
          ref.watch(myOrdersCustomersProvider(uid)).valueOrNull?[uid];
      if (profile != null) {
        customer =
            (name: profile.fullName, phone: customer.phone ?? profile.phone);
      }
    }
    final status = OrderStatus.normalize('${order['status'] ?? ''}');
    final staff = ref.watch(staffSessionProvider);
    final itemsLocked = preparerItemsLocked(staff: staff, order: order);
    final canCheck = !itemsLocked &&
        status == OrderStatus.preparing.value &&
        order['prep_completed_at'] == null &&
        userRole != UserRole.driver;

    final orderId = '${order['id']}';
    final readOnly =
        staff?.isPreparer == true && fromMine && myOrderIsClosed(order);
    final isPhoneOrder = order['order_source'] == 'phone';
    final customerUserId = order['user_id']?.toString();
    final customerPhone = customer.phone;
    final queueOrders = ref.watch(liveOrdersProvider).valueOrNull ?? orders;
    final queueHead = status == OrderStatus.pending.value
        ? oldestWaitingOrder(queueOrders, DateTime.now())
        : null;

    // وسط: المنتجات المطلوبة للتجهيز.
    // Preparers cannot peek at items on «جديد» until «بدء التجهيز».
    final productsPanel = OrderPanel(
      key: const Key('order-products-panel'),
      title: 'المنتجات المطلوبة للتجهيز',
      icon: Icons.shopping_basket_outlined,
      child: itemsLocked
          ? LiveClock(
              active: true,
              builder: (context, now) => _PreparerItemsLockedCard(
                onStartPrep: () => _onStartPreparing(context, ref, orderId),
                block: PreparerQueue(queueOrders,
                        preparerName: staff!.name, now: now)
                    .claimBlock(orderId),
              ),
            )
          : Consumer(builder: (context, ref, child) {
              final itemsAsync = ref.watch(adminOrderItemsProvider(orderId));
              return itemsAsync.when(
                loading: () => const Center(
                    child: Padding(
                        padding: EdgeInsets.all(24),
                        child: CircularProgressIndicator())),
                error: (e, _) => Text(l10n.failedToLoadProducts),
                data: (items) {
                  if (items.isEmpty) return Text(l10n.adminNoItemsInOrder);
                  final prepNote = order['admin_note']?.toString().trim();
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (orderRunsPrepClock(order))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Row(
                            key: const Key('order-allowed-prep'),
                            children: [
                              Icon(Icons.timer_outlined,
                                  size: 16, color: palette.muted),
                              const SizedBox(width: 6),
                              Text(
                                allowedPrepLabel(
                                    orderAllowedPrepMinutes(order)),
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  color: palette.muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (prepNote != null && prepNote.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: orderAdminNoteBanner(prepNote),
                        ),
                      OrderAlternativesPanel(
                        orderId: orderId,
                        forStaff: true,
                        staffDecision: true,
                        customerPhone: customerPhone,
                        onResolved: () => unawaited(
                          ref.read(liveOrdersProvider.notifier).refresh(),
                        ),
                      ),
                      if (canCheck)
                        _CheckableProductsList(
                          items: items,
                          orderId: orderId,
                          notifyCustomer: !isPhoneOrder,
                          customerUserId: customerUserId,
                        )
                      else
                        OrderItemCategoryList(
                          items: items,
                          checkedIds: {
                            for (final item in items)
                              if (item.isPrepared) item.id,
                          },
                          itemBuilder: (item) => OrderProductTile(item: item),
                        ),
                      if (!readOnly && _canAddOrderItem(staff, order))
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: OutlinedButton.icon(
                            key: const Key('add-order-item-button'),
                            onPressed: () async {
                              final added = await showAddOrderItemSheet(
                                context,
                                orderId: orderId,
                              );
                              if (!added) return;
                              ref
                                  .read(orderLocalItemEditProvider.notifier)
                                  .state = orderId;
                              ref.invalidate(adminOrderItemsProvider(orderId));
                              unawaited(
                                ref.read(liveOrdersProvider.notifier).refresh(),
                              );
                            },
                            icon: const Icon(Icons.add_rounded),
                            label: const Text('+ إضافة صنف'),
                          ),
                        ),
                      OrderActivityLogCard(
                        orderId: orderId,
                        stamp: [
                          order['items_updated_at'],
                          order['total_amount'],
                          items.length,
                        ].join('|'),
                      ),
                    ],
                  );
                },
              );
            }),
    );

    // يسار: الإجراءات المتاحة — يُرفع للأعلى بمحاذاة عمود الوسط.
    final actionsPanel = OrderPanel(
      key: const Key('order-actions-panel'),
      title: l10n.adminAvailableActions,
      icon: Icons.bolt_rounded,
      child: _buildActionButtons(context, ref, order),
    );

    final isManager = staff?.isAdmin == true || staff?.isTaker == true;
    // Only this badge ticks; the rest of the page does not rebuild.
    final waitingHeader = status == OrderStatus.pending.value
        ? Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  LiveClock(
                    active: true,
                    builder: (context, now) => OrderWaitingBadge(
                      createdAt: order['created_at'],
                      now: now,
                      large: true,
                    ),
                  ),
                  if (queueHead != null && '${queueHead['id']}' == orderId)
                    const FifoPriorityBadge(
                        key: Key('fifo-priority-header'), large: true),
                ],
              ),
            ),
          )
        : null;
    final readOnlyBanner = readOnly
        ? const Padding(
            padding: EdgeInsets.only(bottom: 10),
            child: _StatusBanner(
              key: Key('my-order-readonly'),
              color: Colors.blueGrey,
              icon: Icons.visibility_outlined,
              text: 'عرض فقط — هذا الطلب منتهي',
            ),
          )
        : null;
    final auditBadges = isManager ? OrderAuditBadges(order: order) : null;
    final historyPanel =
        isManager ? OrderActionHistoryPanel(order: order) : null;

    // [extraBottom] is the room a zoomed-in preparer page needs under its
    // last row (0 at 100 % and for every other role).
    Widget page(double extraBottom, [ScrollPhysics? physics]) =>
        SingleChildScrollView(
          key: const Key('order-details-scroll'),
          physics: physics,
          padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + extraBottom),
          child: LayoutBuilder(builder: (context, constraints) {
            final sideBySide = constraints.maxWidth >= 640;
            final infoCard = OrderInfoCard(
              order: order,
              customerName: customer.name,
              customerPhone: customer.phone,
              // Dense card lives only in the middle column on desktop.
              compact: sideBySide,
              hideTotal: itemsLocked,
            );
            final middleColumn = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (readOnlyBanner != null) readOnlyBanner,
                if (waitingHeader != null) waitingHeader,
                if (auditBadges != null) auditBadges,
                OrderCustomerHeaderDrawer(
                  key: ValueKey('customer-header-$orderId'),
                  initiallyExpanded: staff?.isPreparer != true,
                  customerName: customer.name,
                  paymentMethod: order['payment_method']?.toString(),
                  infoCard: infoCard,
                  orderId: orderId,
                  customerCode: orderCustomerCode(order),
                ),
                productsPanel,
                CustomerOrderRatingCard(orderId: orderId),
                if (historyPanel != null) historyPanel,
              ],
            );

            if (sideBySide) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 3, child: middleColumn),
                  const SizedBox(width: 16),
                  Expanded(flex: 2, child: actionsPanel),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (readOnlyBanner != null) readOnlyBanner,
                if (waitingHeader != null) waitingHeader,
                if (auditBadges != null) auditBadges,
                OrderCustomerHeaderDrawer(
                  key: ValueKey('customer-header-$orderId'),
                  initiallyExpanded: staff?.isPreparer != true,
                  customerName: customer.name,
                  paymentMethod: order['payment_method']?.toString(),
                  infoCard: infoCard,
                  orderId: orderId,
                  customerCode: orderCustomerCode(order),
                ),
                productsPanel,
                const SizedBox(height: 12),
                CustomerOrderRatingCard(orderId: orderId),
                const SizedBox(height: 16),
                actionsPanel,
                if (historyPanel != null) historyPanel,
              ],
            );
          }),
        );

    // The preparer's whole order page zooms together (image, name, barcode,
    // unit, quantity): pinch, or the header's − / 100% / + buttons. A new
    // key per order disposes the zoom and starts the next order at 100 %.
    final Widget details;
    if (ref.watch(staffSessionProvider)?.isPreparer == true) {
      details = PreparerZoomable(
        key: ValueKey('preparer-zoom-$orderId'),
        builder: (context, extraBottom, physics) => page(extraBottom, physics),
      );
    } else {
      details = page(0);
    }
    if (isDesktop || !ref.watch(pendingSubstituteOnlyProvider)) {
      return details;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _PendingSubstituteFilterChip(),
        Expanded(child: details),
      ],
    );
  }

  /// The workflow: start prep → finish prep → assign a driver and start
  /// delivery («للطيار») → the driver accepts («توصيل») → delivered.
  Widget _buildActionButtons(
      BuildContext context, WidgetRef ref, Map<String, dynamic> order) {
    final l10n = AppLocalizations.of(context)!;
    final status = OrderStatus.normalize('${order['status'] ?? ''}');
    final isDriver = userRole == UserRole.driver;
    final prepDone = order['prep_completed_at'] != null;
    final driverName = order['driver_name']?.toString().trim();
    final hasDriver = driverName != null && driverName.isNotEmpty;

    Widget gap() => const SizedBox(height: 16);

    final orderId = '${order['id']}';
    final preparerName = order['preparer_name']?.toString().trim();
    final hasPreparer = preparerName != null && preparerName.isNotEmpty;
    final staff = ref.watch(staffSessionProvider);
    // Preparers / drivers never see «تعديل الطلب» — only print / finish prep.
    final blockedStaffRole =
        staff?.isPreparer == true || staff?.isDriver == true || isDriver;
    final isStaffAdmin = staff?.isAdmin == true;
    final isStaffTaker = staff?.isTaker == true;
    final isStaffPreparer = staff?.isPreparer == true;
    final isStaffDriver = staff?.isDriver == true;
    final itemsLocked = preparerItemsLocked(staff: staff, order: order);
    // Super-admin / staff admin always; cashiers need «تعديل الطلبات».
    final hasEditPermission = ref.watch(isRealAdminProvider) ||
        isStaffAdmin ||
        ref.watch(adminCanProvider(AdminPermission.editOrders));
    final canEdit = !blockedStaffRole &&
        orderAllowsLiveEdit(
          status: status,
          prepCompletedAt: order['prep_completed_at'],
        ) &&
        (isStaffAdmin || isStaffTaker || hasEditPermission);
    final canStartPrep = isStaffPreparer ||
        isStaffAdmin ||
        ref.watch(adminCanProvider(AdminPermission.startPrep));
    // Cashier-only auto-complete: only staff admins may force-finish.
    // Preparers / takers / anyone else never get a finish button.
    final canForceFinishPrep = isStaffAdmin;
    final canAssignDriver = isStaffAdmin ||
        ref.watch(adminCanProvider(AdminPermission.assignDriver));
    // Admin / order taker may cancel until delivered (or already cancelled).
    final canCancelOrder = !blockedStaffRole &&
        status != OrderStatus.delivered.value &&
        status != OrderStatus.cancelled.value &&
        (isStaffAdmin ||
            isStaffTaker ||
            ref.watch(isRealAdminProvider) ||
            ref.watch(adminCanProvider(AdminPermission.cancelOrder)));
    // Default deny. The shared device Auth role is not a grant.
    // «تغيير المحضر» and «تبديل الأوردر» are independent grants.
    final canChangePreparer =
        staffAllows(staff, AdminPermission.changePreparer);
    final canSwitchOrder = staffAllows(staff, AdminPermission.switchOrder);
    final canHoldOrder = staffAllows(staff, AdminPermission.holdOrder);
    final canReassignPreparer = hasPreparer &&
        status == OrderStatus.preparing.value &&
        !prepDone &&
        canChangePreparer;
    final beingEdited = order['is_being_edited'] == true;

    // Preparer-only: re-evaluated every second so an order turning overdue
    // locks the button without a reload.
    Widget preparerGated({
      required Key key,
      required String title,
      required PreparerBlock? Function(PreparerQueue queue) check,
      required Widget child,
    }) {
      if (staff == null || !staff.isPreparer) return child;
      final queueOrders = ref.watch(liveOrdersProvider).valueOrNull ?? orders;
      return LiveClock(
        active: true,
        builder: (context, now) {
          final block = check(
              PreparerQueue(queueOrders, preparerName: staff.name, now: now));
          if (block == null) return child;
          final locked =
              PreparerLockedButton(key: key, title: title, block: block);
          if (block.reason != PreparerBlockReason.overdue) return locked;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PreparerBlockBanner(
                block: block,
                onTap: () {
                  final id = '${block.order!['id']}';
                  ref.read(selectedOrderIdProvider.notifier).state = id;
                  unawaited(restoreOrderPrepChecklist(ref, id));
                },
              ),
              const SizedBox(height: 8),
              locked,
            ],
          );
        },
      );
    }

    final deliveryFee = switch (order['delivery_fee']) {
      final num n => n.toDouble(),
      final String t => double.tryParse(t) ?? 0,
      _ => 0.0,
    };

    // Share / print / system invoice stay hidden while a preparer's items
    // are locked on «جديد» (before «بدء التجهيز»).
    final showOrderDocs = !isDriver && !isStaffDriver && !itemsLocked;
    final primaryTiles = <Widget>[
      if (showOrderDocs)
        _ActionTile(
          key: const Key('action-share-customer-order'),
          title: 'مشاركة طلب العميل',
          subtitle: 'PNG / PDF',
          icon: Icons.share_rounded,
          color: const Color(0xFF1D4ED8),
          onTap: () => showCustomerOrderShareSheet(context, orderId: orderId),
        ),
      if (showOrderDocs)
        Builder(builder: (context) {
          final isAdminLike = isStaffAdmin || ref.watch(isRealAdminProvider);
          final checkedIds = ref.watch(orderPrepChecklistProvider);
          final itemsAsync = ref.watch(adminOrderItemsProvider(orderId));
          final prepItems = itemsAsync.valueOrNull ?? const <AdminOrderItem>[];
          final totalItems = prepItems.length;
          final preparedCount = prepItems
              .where((i) => i.isPrepared || checkedIds.contains(i.id))
              .length;
          final allItemsPrepared =
              prepDone || (totalItems > 0 && preparedCount == totalItems);
          final lockPrint = isStaffPreparer && !allItemsPrepared;
          // Non-admin staff still need a preparer before printing.
          if (!hasPreparer && !isAdminLike) {
            return const _ActionTile(
              key: Key('prep-receipt-need-preparer'),
              title: 'طباعة إيصال التحضير',
              subtitle: 'اختر المحضر أولاً',
              icon: Icons.receipt_long_rounded,
              color: Color(0xFF334155),
              enabled: false,
            );
          }
          return _ActionTile(
            key: const Key('action-print-prep-receipt'),
            title: 'طباعة إيصال التحضير',
            subtitle: lockPrint ? 'أكمل تجهيز الأصناف أولاً' : 'QR للكاشير',
            icon: Icons.receipt_long_rounded,
            color: const Color(0xFF334155),
            enabled: !lockPrint,
            onTap: () => showPrepReceiptSheet(context, orderId: orderId),
          );
        }),
      if (canEdit)
        _ActionTile(
          key: const Key('action-edit-order'),
          title: 'تعديل الطلب',
          subtitle: beingEdited ? 'جاري التعديل الآن' : 'أصناف / كميات / دفع',
          icon: Icons.edit_note_rounded,
          color: const Color(0xFF0F766E),
          active: beingEdited,
          onTap: () async {
            final saved = await showEditOrderSheet(
              context,
              orderId: orderId,
              startedBy: isStaffAdmin || ref.read(isRealAdminProvider)
                  ? 'admin'
                  : 'taker',
              deliveryFee: deliveryFee,
              allowPaymentChange: true,
            );
            ref.invalidate(adminOrderItemsProvider(orderId));
            // New payment method / total show on the card and panel now.
            if (saved) {
              unawaited(ref.read(liveOrdersProvider.notifier).refresh());
            }
            if (saved && context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  backgroundColor: AppColors.success,
                  content: Text('تم حفظ تعديلات الطلب'),
                ),
              );
            }
          },
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Admin may print anytime (even before a preparer). Preparers must
        // finish checking every item first. Non-admin staff still need a preparer.
        // While items are locked for a preparer on «جديد», hide share / print /
        // invoice compare so they cannot peek via PNG/PDF/receipt.
        if (showOrderDocs)
          OrderInvoiceActions(
            key: ValueKey('order-invoice-$orderId'),
            order: order,
            onLinked: (linked) {
              final mine = ref.read(myOrdersOpenedProvider);
              if (mine != null && '${mine['id']}' == orderId) {
                ref.read(myOrdersOpenedProvider.notifier).state = {
                  ...mine,
                  ...linked,
                };
              }
              unawaited(ref.read(liveOrdersProvider.notifier).refresh());
            },
          ),
        if (primaryTiles.isNotEmpty) ...[
          _ActionTileGrid(children: primaryTiles),
          gap(),
        ],
        if (status == OrderStatus.pending.value &&
            !isDriver &&
            !isStaffDriver &&
            canStartPrep) ...[
          preparerGated(
            key: const Key('action-start-prep-locked'),
            title: l10n.startPreparing,
            check: (q) => q.claimBlock(orderId),
            child: _ActionCard(
              key: const Key('action-start-prep'),
              title: l10n.startPreparing,
              desc: l10n.adminOrderAwaitingPreparer,
              icon: Icons.play_circle_fill,
              color: Colors.orange,
              onTap: () => _onStartPreparing(context, ref, orderId),
            ),
          ),
          gap(),
        ],
        if (canCancelOrder) ...[
          OutlinedButton.icon(
            key: const Key('action-cancel-order'),
            onPressed: () => _onCancelOrder(context, ref, order),
            icon: const Icon(Icons.cancel_outlined),
            label: Text(l10n.cancelOrder),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.red.shade700,
              side: BorderSide(color: Colors.red.shade400, width: 1.4),
              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
              textStyle:
                  const TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
            ),
          ),
          gap(),
        ],
        if (status == OrderStatus.preparing.value) ...[
          Text(l10n.adminPreparerName('${order['preparer_name']}'),
              style: const TextStyle(
                  fontWeight: FontWeight.bold, color: Colors.orange)),
          if (orderIsSwitched(order)) ...[
            const SizedBox(height: 8),
            _StatusBanner(
              key: const Key('switched-order-banner'),
              color: Colors.deepOrange,
              icon: Icons.swap_horiz_rounded,
              text: orderSwitchReason(order) == null
                  ? 'المحضر بدّل الأوردر — العداد شغال عليه'
                  : 'مبدّل: ${orderSwitchReason(order)} — العداد شغال',
            ),
          ],
          if (orderIsOnHold(order)) ...[
            const SizedBox(height: 8),
            const _StatusBanner(
              key: Key('held-order-banner'),
              color: Colors.amber,
              icon: Icons.pause_circle_filled_rounded,
              text: 'موقوف مؤقتاً (معلق) — لا يُحتسب على نسبة الانتظام',
            ),
          ],
          if (canReassignPreparer) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              key: const Key('action-reassign-preparer'),
              onPressed: () => _showReassignPreparerDialog(
                context,
                ref,
                orderId,
                currentPreparer: preparerName,
              ),
              icon: const Icon(Icons.swap_horiz_rounded, size: 20),
              label: const Text('تغيير المحضر'),
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.orange.shade800,
                side: BorderSide(color: Colors.orange.shade300),
                padding:
                    const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
                textStyle:
                    const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
              ),
            ),
          ],
          // Preparer: switch away / resume. Admin+Reception: official hold.
          if (!prepDone && !isDriver && !isStaffDriver) ...[
            if (canSwitchOrder &&
                isStaffPreparer &&
                hasPreparer &&
                preparerName == staff?.name) ...[
              const SizedBox(height: 8),
              if (orderIsSwitched(order))
                _ActionCard(
                  key: const Key('action-resume-order'),
                  title: 'استكمال الأوردر',
                  desc: 'الرجوع واستكمال الأوردر المبدّل',
                  icon: Icons.play_circle_fill_rounded,
                  color: const Color(0xFF2E7D32),
                  onTap: () => _resumeSwitchedOrder(context, ref, order),
                )
              else
                preparerGated(
                  key: const Key('action-switch-order-locked'),
                  title: 'تبديل الأوردر',
                  check: (q) => q.pauseBlock(orderId),
                  child: _ActionCard(
                    key: const Key('action-switch-order'),
                    title: 'تبديل الأوردر',
                    desc: 'فتح طلب آخر والعداد يظل شغال على هذا الأوردر',
                    icon: Icons.swap_horiz_rounded,
                    color: const Color(0xFFE65100),
                    onTap: () => _switchOrder(context, ref, order),
                  ),
                ),
            ],
            if (canHoldOrder) ...[
              const SizedBox(height: 8),
              if (orderIsOnHold(order))
                _ActionCard(
                  key: const Key('action-release-hold'),
                  title: 'فك التعليق',
                  desc: 'استئناف العداد واحتساب زمن التعليق في الاستثناء',
                  icon: Icons.play_arrow_rounded,
                  color: const Color(0xFF1565C0),
                  onTap: () => _releaseOrderHold(context, ref, order),
                )
              else
                preparerGated(
                  key: const Key('action-hold-order-locked'),
                  title: 'تعليق الأوردر',
                  check: (q) => q.pauseBlock(orderId),
                  child: _ActionCard(
                    key: const Key('action-hold-order'),
                    title: 'تعليق الأوردر',
                    desc: 'إيقاف العداد مؤقتاً بدون خصم من نسبة الانتظام',
                    icon: Icons.pause_circle_filled_rounded,
                    color: const Color(0xFFF9A825),
                    onTap: () => _putOrderOnHold(context, ref, order),
                  ),
                ),
            ],
          ],
          gap(),
          if (prepDone)
            const _StatusBanner(
              key: Key('prep-done-banner'),
              color: Colors.green,
              icon: Icons.check_circle,
              text: 'تم إتمام تجهيز الطلب',
            )
          else if (!isDriver && !isStaffDriver) ...[
            // Non-admins: waiting banner only (no finish action).
            // Staff admins: optional force-complete override.
            if (canForceFinishPrep)
              _AdminForceFinishPrepButton(order: order)
            else
              const _AwaitingCashierBanner(),
          ],
          if (showAdminFeatures && canAssignDriver) ...[
            gap(),
            _AdminDriverAssigner(
              key: ValueKey('assign-${order['id']}'),
              order: order,
              enabled: prepDone,
              startDelivery: true,
            ),
          ] else if (prepDone && !isStaffDriver) ...[
            gap(),
            _StatusBanner(
              color: Colors.red,
              icon: Icons.hourglass_top_rounded,
              text: l10n.adminAwaitingDriverAssignment,
            ),
          ],
        ],
        if (status == OrderStatus.readyForDelivery.value) ...[
          if (!hasDriver) ...[
            if (showAdminFeatures && canAssignDriver)
              _AdminDriverAssigner(
                key: ValueKey('assign-${order['id']}'),
                order: order,
                enabled: true,
                startDelivery: false,
              )
            else if (isStaffDriver || isDriver)
              _ActionCard(
                key: const Key('action-driver-accept'),
                title: l10n.adminPickUpAndStartRoute,
                desc: staff?.name ?? '',
                icon: Icons.motorcycle_rounded,
                color: Colors.blue,
                onTap: () => _onDriverAccept(context, ref, order),
              )
            else
              _StatusBanner(
                color: Colors.red,
                icon: Icons.hourglass_top_rounded,
                text: l10n.adminAwaitingDriverAssignment,
              ),
          ] else ...[
            _StatusBanner(
              key: const Key('assigned-driver-banner'),
              color: Colors.purple,
              icon: Icons.motorcycle_rounded,
              text: 'تم إسناد الأوردر للطيار: $driverName',
            ),
            gap(),
            if (isDriver || isStaffDriver || showAdminFeatures)
              _ActionCard(
                key: const Key('action-driver-accept'),
                title: l10n.adminPickUpAndStartRoute,
                desc: l10n.adminDriverName('$driverName'),
                icon: Icons.motorcycle_rounded,
                color: Colors.blue,
                onTap: () => _onDriverAccept(context, ref, order),
              )
            else
              _StatusBanner(
                color: Colors.green,
                icon: Icons.check_circle,
                text: l10n.adminOrderReadyAwaitingDriver,
              ),
          ],
        ],
        if (status == OrderStatus.outForDelivery.value) ...[
          if (isDriver || isStaffDriver || showAdminFeatures)
            _ActionCard(
              title: l10n.adminMarkDelivered,
              desc: l10n.adminCloseOrderPermanently,
              icon: Icons.done_all,
              color: AppColors.success,
              onTap: () async {
                final id = order['id'].toString();
                final previous =
                    (order['status'] ?? 'out_for_delivery').toString();
                await updateOrderRow(
                    Supabase.instance.client, id, <String, dynamic>{
                  'status': OrderStatus.delivered.value,
                });
                dispatchOrderPush(
                  Supabase.instance.client,
                  orderId: id,
                  trigger: 'status',
                  previousStatus: previous,
                );
                if (!isDesktop && context.mounted) {
                  ref.read(selectedOrderIdProvider.notifier).state =
                      null; // يرجع للستة
                }
              },
            )
          else
            _StatusBanner(
              color: Colors.blue,
              icon: Icons.motorcycle,
              text: l10n.adminOrderWithDriverOnTheWay,
            ),
        ],
        if (status == OrderStatus.delivered.value)
          _StatusBanner(
            color: Colors.green,
            icon: Icons.done_all,
            text: l10n.adminOrderDeliveredAndClosed,
          ),
        if (status == OrderStatus.cancelled.value)
          _StatusBanner(
            color: Colors.red,
            icon: Icons.cancel_outlined,
            text: l10n.orderStatusCancelled,
          ),
      ],
    );
  }

  Future<void> _onStartPreparing(
    BuildContext context,
    WidgetRef ref,
    String orderId,
  ) async {
    final staff = ref.read(staffSessionProvider);
    // Admins keep the manual picker; logged-in preparers self-assign.
    if (staff?.isPreparer == true && staff?.isAdmin != true) {
      await _autoStartAsPreparer(context, ref, orderId, staff!);
      return;
    }
    _showPreparerDialog(context, ref, orderId);
  }

  Future<void> _autoStartAsPreparer(
    BuildContext context,
    WidgetRef ref,
    String orderId,
    StaffSession staff,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final live = ref.read(liveOrdersProvider.notifier);
    final queue = ref.read(preparerQueueServiceProvider);
    try {
      OrderVoiceSelfActions.mark(orderId);
      await queue.claim(orderId, staff);
      unawaited(live.refresh());
      dispatchOrderPush(
        Supabase.instance.client,
        orderId: orderId,
        trigger: 'status',
        previousStatus: OrderStatus.pending.value,
      );
      AppSoundService.instance.playAcceptOrder();
    } on PreparerQueueRejected catch (error) {
      unawaited(live.refresh());
      _showQueueRejection(messenger, error);
    } on PostgrestException catch (error) {
      messenger.showSnackBar(SnackBar(
        content: Text(error.message),
        backgroundColor: AppColors.secondary,
      ));
    } catch (error) {
      messenger.showSnackBar(SnackBar(
        content: Text('تعذّر استلام الطلب: $error'),
        backgroundColor: AppColors.secondary,
      ));
    }
  }

  void _showQueueRejection(
    ScaffoldMessengerState messenger,
    PreparerQueueRejected error,
  ) {
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text(error.message),
      backgroundColor: Colors.red.shade700,
    ));
  }

  Future<void> _switchOrder(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> order,
  ) async {
    final reason = await _pickReasonDialog(
      context,
      title: 'تبديل الأوردر',
      chips: switchReasonChips,
      confirmLabel: 'تبديل الأوردر',
    );
    if (reason == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final overlay = TopCountdownNotification.overlayOf(context);
    final staff = ref.read(staffSessionProvider);
    final client = Supabase.instance.client;
    final live = ref.read(liveOrdersProvider.notifier);
    try {
      OrderVoiceSelfActions.mark('${order['id']}');
      if (staff != null && staff.isPreparer) {
        await ref
            .read(preparerQueueServiceProvider)
            .switchOrder('${order['id']}', staff, reason);
      } else {
        await updateOrderRow(client, '${order['id']}', <String, dynamic>{
          'is_switched': true,
          'switch_reason': reason.isEmpty ? null : reason,
          'last_switched_by': staff?.name,
          'last_switched_at': DateTime.now().toUtc().toIso8601String(),
        });
      }
      unawaited(live.refresh());
      unawaited(logOrderAction(
        client,
        orderId: '${order['id']}',
        actionType: OrderActionType.switchOrder,
        staff: staff,
        previousValue: order['preparer_name']?.toString(),
        reason: reason,
      ));
      ref.read(selectedOrderIdProvider.notifier).state = null;
      PreparerSwitchNotifications.instance.dispatch(
        banner: () => unawaited(TopCountdownNotification.show(
          null,
          overlay: overlay,
          tone: TopNotificationTone.info,
          title: 'تم تبديل الأوردر',
          message:
              'العداد يظل شغال عليه، ويمكنك بدء طلب آخر ثم الرجوع لاستكماله',
        )),
      );
    } on PreparerQueueRejected catch (error) {
      unawaited(live.refresh());
      _showQueueRejection(messenger, error);
    } on PostgrestException catch (error) {
      messenger.showSnackBar(SnackBar(
        content: Text(error.message),
        backgroundColor: AppColors.secondary,
      ));
    }
  }

  Future<void> _resumeSwitchedOrder(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> order,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final orderId = '${order['id']}';
    try {
      final patch = <String, dynamic>{
        'is_switched': false,
        'switch_reason': null,
      };
      if (orderIsOnHold(order)) {
        final holdSecs = orderHoldSeconds(order);
        patch['total_hold_seconds'] = holdSecs;
        patch['is_on_hold'] = false;
        patch['hold_started_at'] = null;
      }
      await updateOrderRow(Supabase.instance.client, orderId, patch);
      unawaited(logOrderAction(
        Supabase.instance.client,
        orderId: orderId,
        actionType: OrderActionType.resumeOrder,
        staff: ref.read(staffSessionProvider),
        previousValue: 'مبدّل',
        newValue: 'استكمال',
      ));
      ref.read(selectedOrderIdProvider.notifier).state = orderId;
      messenger.showSnackBar(const SnackBar(
        content: Text('تم استكمال الأوردر'),
        backgroundColor: AppColors.success,
      ));
    } on PostgrestException catch (error) {
      messenger.showSnackBar(SnackBar(
        content: Text(error.message),
        backgroundColor: AppColors.secondary,
      ));
    }
  }

  Future<void> _putOrderOnHold(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> order,
  ) async {
    final reason = await _pickReasonDialog(
      context,
      title: 'تعليق الأوردر',
      chips: holdReasonChips,
      confirmLabel: 'تعليق الأوردر',
    );
    if (reason == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final staff = ref.read(staffSessionProvider);
    final live = ref.read(liveOrdersProvider.notifier);
    try {
      OrderVoiceSelfActions.mark('${order['id']}');
      if (staff != null && staff.isPreparer) {
        await ref
            .read(preparerQueueServiceProvider)
            .hold('${order['id']}', staff, reason);
      } else {
        await updateOrderRow(
            Supabase.instance.client, '${order['id']}', <String, dynamic>{
          'is_on_hold': true,
          'hold_reason': reason.isEmpty ? null : reason,
          'hold_started_at': DateTime.now().toUtc().toIso8601String(),
        });
      }
      unawaited(logOrderAction(
        Supabase.instance.client,
        orderId: '${order['id']}',
        actionType: OrderActionType.holdOrder,
        staff: ref.read(staffSessionProvider),
        reason: reason,
      ));
      PreparerSwitchNotifications.instance.dispatch(
        banner: () => messenger.showSnackBar(const SnackBar(
          content: Text(
              'تم تعليق الأوردر — العداد موقوف ولن يُحتسب على نسبة الانتظام'),
          backgroundColor: AppColors.success,
        )),
      );
    } on PreparerQueueRejected catch (error) {
      unawaited(live.refresh());
      _showQueueRejection(messenger, error);
    } on PostgrestException catch (error) {
      messenger.showSnackBar(SnackBar(
        content: Text(error.message),
        backgroundColor: AppColors.secondary,
      ));
    }
  }

  Future<void> _releaseOrderHold(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> order,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await updateOrderRow(
          Supabase.instance.client, '${order['id']}', <String, dynamic>{
        'total_hold_seconds': orderHoldSeconds(order),
        'is_on_hold': false,
        'hold_started_at': null,
      });
      unawaited(logOrderAction(
        Supabase.instance.client,
        orderId: '${order['id']}',
        actionType: OrderActionType.resumeOrder,
        staff: ref.read(staffSessionProvider),
        previousValue: 'معلق',
        newValue: 'فك التعليق',
      ));
      messenger.showSnackBar(const SnackBar(
        content: Text('تم فك التعليق — استؤنف العداد'),
        backgroundColor: AppColors.success,
      ));
    } on PostgrestException catch (error) {
      messenger.showSnackBar(SnackBar(
        content: Text(error.message),
        backgroundColor: AppColors.secondary,
      ));
    }
  }

  Future<void> _onDriverAccept(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> order,
  ) async {
    final staff = ref.read(staffSessionProvider);
    final messenger = ScaffoldMessenger.of(context);
    final orderId = order['id'].toString();
    final previous = (order['status'] ?? 'ready_for_delivery').toString();
    final existingDriver = order['driver_name']?.toString().trim();
    final isAdminActor =
        staff?.isAdmin == true || ref.read(isRealAdminProvider);

    // Logged-in drivers self-assign; admins keep the assigned name as-is.
    final assignName = (!isAdminActor && staff?.isDriver == true)
        ? staff!.name
        : (existingDriver != null && existingDriver.isNotEmpty
            ? existingDriver
            : staff?.name);

    if (assignName == null || assignName.isEmpty) {
      messenger.showSnackBar(const SnackBar(
        content: Text('لم يتم تحديد الطيار'),
        backgroundColor: AppColors.secondary,
      ));
      return;
    }

    if (!isAdminActor && staff?.isDriver == true) {
      try {
        final busy = await Supabase.instance.client
            .from('orders')
            .select('id')
            .eq('status', OrderStatus.outForDelivery.value)
            .eq('driver_name', assignName)
            .limit(1);
        if ((busy as List).isNotEmpty) {
          messenger.showSnackBar(const SnackBar(
            content: Text(
              'لديك طلب قيد التوصيل حالياً، يرجى إتمام توصيله أولاً قبل استلام طلب جديد',
            ),
            backgroundColor: AppColors.secondary,
          ));
          return;
        }
      } on PostgrestException catch (error) {
        messenger.showSnackBar(SnackBar(
          content: Text(error.message),
          backgroundColor: AppColors.secondary,
        ));
        return;
      }
    }

    try {
      final driverPatch = <String, dynamic>{
        'status': OrderStatus.outForDelivery.value,
        'driver_name': assignName,
        'picked_up_at': DateTime.now().toUtc().toIso8601String(),
      };
      // Prefer the active staff's linked Auth profile so RLS + driver filters
      // never stick to a previous email user on the shared device.
      if (!isAdminActor &&
          staff?.isDriver == true &&
          staff?.profileId != null &&
          staff!.profileId!.isNotEmpty) {
        driverPatch['driver_id'] = staff.profileId;
      }
      await updateOrderRow(Supabase.instance.client, orderId, driverPatch);
      dispatchOrderPush(
        Supabase.instance.client,
        orderId: orderId,
        trigger: 'status',
        previousStatus: previous,
      );
      if (context.mounted) navigateToOrder(context, ref, order);
    } on PostgrestException catch (error) {
      messenger.showSnackBar(SnackBar(
        content: Text(error.message),
        backgroundColor: AppColors.secondary,
      ));
    }
  }

  Future<void> _onCancelOrder(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> order,
  ) async {
    final l10n = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    final reasonController = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('admin-cancel-order-dialog'),
        title: Text(
          l10n.cancelOrderConfirmTitle,
          style: const TextStyle(fontWeight: FontWeight.w900),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'سيتم إلغاء الطلب وتحرير المحضر إن وُجد. يمكنك كتابة سبب اختياري:',
              style: TextStyle(color: context.palette.muted, height: 1.4),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('admin-cancel-reason'),
              controller: reasonController,
              maxLength: 200,
              maxLines: 2,
              decoration: const InputDecoration(
                labelText: 'سبب الإلغاء (اختياري)',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            key: const Key('admin-cancel-order-dismiss'),
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.cancelOrderDismiss),
          ),
          FilledButton(
            key: const Key('admin-cancel-order-confirm'),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.cancelOrderConfirm),
          ),
        ],
      ),
    );
    final reason = reasonController.text.trim();
    reasonController.dispose();
    if (confirmed != true) return;

    final orderId = '${order['id']}';
    final previous = (order['status'] ?? 'pending').toString();
    try {
      // Clear preparer_name so the previous preparer is free immediately.
      final patch = <String, dynamic>{
        'status': OrderStatus.cancelled.value,
        'preparer_name': null,
      };
      if (reason.isNotEmpty) {
        patch['cancellation_reason'] = reason;
      }
      OrderVoiceSelfActions.mark(orderId);
      await updateOrderRow(Supabase.instance.client, orderId, patch);
      dispatchOrderPush(
        Supabase.instance.client,
        orderId: orderId,
        trigger: 'status',
        previousStatus: previous,
      );
      messenger.showSnackBar(const SnackBar(
        backgroundColor: AppColors.success,
        content: Text('تم إلغاء الطلب'),
      ));
    } on PostgrestException catch (error) {
      messenger.showSnackBar(SnackBar(
        content: Text(error.message),
        backgroundColor: AppColors.secondary,
      ));
    }
  }

  void _showReassignPreparerDialog(
    BuildContext context,
    WidgetRef ref,
    String orderId, {
    required String currentPreparer,
  }) {
    final preparersFuture = () async {
      try {
        final rows = await Supabase.instance.client
            .from('staff')
            .select('name, is_active, fujitsu_picker_no')
            .eq('role', 'preparer')
            .order('name');
        return List<Map<String, dynamic>>.from(rows as List);
      } on PostgrestException {
        final rows = await Supabase.instance.client
            .from('staff')
            .select('name, is_active')
            .eq('role', 'preparer')
            .order('name');
        return List<Map<String, dynamic>>.from(rows as List);
      }
    }();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const Key('reassign-preparer-dialog'),
        title: const Text(
          'تغيير المحضر',
          style: TextStyle(fontWeight: FontWeight.w900),
        ),
        content: SizedBox(
          width: 360,
          child: FutureBuilder<List<Map<String, dynamic>>>(
            future: preparersFuture,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const SizedBox(
                  height: 100,
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              final preparers = [
                for (final p in snapshot.data ?? const <Map<String, dynamic>>[])
                  if (p['is_active'] != false) p,
              ];
              if (preparers.isEmpty) {
                return Text(AppLocalizations.of(context)!.adminNoPreparers);
              }
              return ListView(
                shrinkWrap: true,
                children: [
                  for (final p in preparers)
                    ListTile(
                      key: Key('reassign-preparer-${p['name']}'),
                      selected: '${p['name']}' == currentPreparer,
                      title: Text(
                        '${p['name']}',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      subtitle: p['fujitsu_picker_no'] != null
                          ? Text('Fujitsu #${p['fujitsu_picker_no']}')
                          : null,
                      trailing: '${p['name']}' == currentPreparer
                          ? const Icon(Icons.check_circle, color: Colors.orange)
                          : const Icon(Icons.touch_app, color: Colors.orange),
                      onTap: '${p['name']}' == currentPreparer
                          ? null
                          : () async {
                              final staff = ref.read(staffSessionProvider);
                              Navigator.pop(ctx);
                              await _reassignPreparer(
                                context,
                                queue: ref.read(preparerQueueServiceProvider),
                                orderId: orderId,
                                previousPreparerName: currentPreparer,
                                newPreparerName: '${p['name']}',
                                staff: staff,
                              );
                            },
                    ),
                ],
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(AppLocalizations.of(context)!.cancel),
          ),
        ],
      ),
    );
  }

  Future<void> _reassignPreparer(
    BuildContext context, {
    required PreparerQueueService queue,
    required String orderId,
    required String previousPreparerName,
    required String newPreparerName,
    required StaffSession? staff,
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    final overlay = TopCountdownNotification.overlayOf(context);
    final client = Supabase.instance.client;
    final previous = previousPreparerName.trim().isEmpty
        ? null
        : previousPreparerName.trim();
    try {
      OrderVoiceSelfActions.mark(orderId);
      final patch = <String, dynamic>{
        'preparer_name': newPreparerName,
        'last_preparer_changed_by': staff?.name,
        'last_preparer_changed_at': DateTime.now().toUtc().toIso8601String(),
        'last_preparer_from': previous,
      };
      if (staff != null && staff.isPreparer) {
        await queue.reassign(orderId, staff, patch);
      } else {
        await updateOrderRow(client, orderId, patch);
      }
      unawaited(logOrderAction(
        client,
        orderId: orderId,
        actionType: OrderActionType.changePreparer,
        staff: staff,
        previousValue: previous,
        newValue: newPreparerName,
      ));
      // Status stays «preparing» — Fujitsu sync picks up the picker change.
      unawaited(TopCountdownNotification.show(
        null,
        overlay: overlay,
        tone: TopNotificationTone.info,
        title: 'تم تغيير المحضّر',
        message: previous == null
            ? 'المحضّر الحالي: $newPreparerName'
            : 'من $previous إلى $newPreparerName',
      ));
    } on PreparerQueueRejected catch (error) {
      _showQueueRejection(messenger, error);
    } on PostgrestException catch (error) {
      messenger.showSnackBar(SnackBar(
        content: Text(error.message),
        backgroundColor: AppColors.secondary,
      ));
    }
  }

  void _showPreparerDialog(
    BuildContext context,
    WidgetRef ref,
    String orderId,
  ) {
    final l10n = AppLocalizations.of(context)!;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.adminWhoAreYouPickName,
            style: const TextStyle(fontWeight: FontWeight.w900)),
        content: FutureBuilder<List<Map<String, dynamic>>>(
            future: Supabase.instance.client
                .from('staff')
                .select('id, name, profile_id, is_active')
                .eq('role', 'preparer')
                .order('name'),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const SizedBox(
                    height: 100,
                    child: Center(child: CircularProgressIndicator()));
              }
              final preparers = [
                for (final p in snapshot.data ?? const <Map<String, dynamic>>[])
                  if (p['is_active'] != false) p,
              ];
              if (preparers.isEmpty) return Text(l10n.adminNoPreparers);
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: preparers
                    .map((p) => ListTile(
                          title: Text('${p['name']}',
                              style:
                                  const TextStyle(fontWeight: FontWeight.bold)),
                          trailing:
                              const Icon(Icons.touch_app, color: Colors.orange),
                          onTap: () async {
                            Navigator.pop(ctx);
                            final staff = ref.read(staffSessionProvider);
                            final patch = <String, dynamic>{
                              'status': OrderStatus.preparing.value,
                              'preparer_name': p['name'],
                              'prep_started_at':
                                  DateTime.now().toUtc().toIso8601String(),
                            };
                            final profileId = p['profile_id']?.toString();
                            if (profileId != null && profileId.isNotEmpty) {
                              patch['preparer_id'] = profileId;
                            }
                            // Keep taker on the receipt when missing.
                            Map<String, dynamic>? existing;
                            for (final o in orders) {
                              if ('${o['id']}' == orderId) {
                                existing = o;
                                break;
                              }
                            }
                            final taker =
                                existing?['taker_name']?.toString().trim();
                            if ((taker == null || taker.isEmpty) &&
                                staff != null) {
                              patch['taker_name'] = staff.name;
                            }
                            if (existing?['prep_started_at'] != null) {
                              patch.remove('prep_started_at');
                            }
                            await updateOrderRow(
                                Supabase.instance.client, orderId, patch);
                            dispatchOrderPush(
                              Supabase.instance.client,
                              orderId: orderId,
                              trigger: 'status',
                              previousStatus: OrderStatus.pending.value,
                            );
                            AppSoundService.instance.playAcceptOrder();
                          },
                        ))
                    .toList(),
              );
            }),
      ),
    );
  }
}

// ==========================================
// 6. مكونات فرعية (زرار الإنهاء، الكروت، التشيك بوكس)
// ==========================================

/// Live overall preparer KPI badge for the AppBar.
class _PreparerScoreBadge extends ConsumerWidget {
  const _PreparerScoreBadge();

  Color _colorFor(double score) {
    if (score >= 90) return const Color(0xFF2E7D32);
    if (score >= 75) return const Color(0xFFF9A825);
    return const Color(0xFFC62828);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name = ref.watch(staffSessionProvider)?.name.trim() ?? '';
    if (name.isEmpty) return const SizedBox.shrink();
    final scoreAsync = ref.watch(preparerOverallScoreProvider(name));
    final score = scoreAsync.valueOrNull;
    // An open preparer order also shows the zoom bar. On a phone the full
    // «تقييمك» label pushes that bar off the 360px AppBar.
    final compact = MediaQuery.sizeOf(context).width < 420;
    final label = score == null
        ? (compact ? '—' : 'تقييمك: —')
        : (compact
            ? '${score.toStringAsFixed(0)}%'
            : 'تقييمك: ${score.toStringAsFixed(1)}%');
    final fullLabel =
        score == null ? 'تقييمك: —' : 'تقييمك: ${score.toStringAsFixed(1)}%';
    if (score == null) {
      return Tooltip(
        message: fullLabel,
        child: Container(
          key: const Key('preparer-score-badge-empty'),
          margin: const EdgeInsets.symmetric(vertical: 10),
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 6 : 10,
            vertical: 6,
          ),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: compact ? 12 : 12.5,
            ),
          ),
        ),
      );
    }
    final color = _colorFor(score);
    return Tooltip(
      message: fullLabel,
      child: Container(
        key: const Key('preparer-score-badge'),
        margin: const EdgeInsets.symmetric(vertical: 10),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 6 : 10,
          vertical: 6,
        ),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.95),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withValues(alpha: 0.35)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: compact ? 12 : 12.5,
            color: Colors.white,
          ),
        ),
      ),
    );
  }
}

/// A coloured one-line status note in the actions panel.
class _StaffIconChip extends StatelessWidget {
  const _StaffIconChip({
    required this.icon,
    required this.name,
    this.iconSize = 14,
  });

  final IconData icon;
  final String name;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: iconSize, color: palette.muted),
        const SizedBox(width: 3),
        Text(
          name,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            color: palette.onSurface,
          ),
        ),
      ],
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    super.key,
    required this.color,
    required this.icon,
    required this.text,
  });

  final Color color;
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(children: [
        Icon(icon, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text,
              style: TextStyle(color: color, fontWeight: FontWeight.bold)),
        ),
      ]),
    );
  }
}

/// Placeholder while a preparer has not yet accepted a «جديد» order.
class _PreparerItemsLockedCard extends StatelessWidget {
  const _PreparerItemsLockedCard({required this.onStartPrep, this.block});

  final VoidCallback onStartPrep;
  final PreparerBlock? block;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('preparer-items-locked'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
      decoration: BoxDecoration(
        color: Colors.blueGrey.shade50,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.blueGrey.shade200, width: 1.4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Icon(Icons.lock_outline_rounded,
              size: 48, color: Colors.blueGrey.shade700),
          const SizedBox(height: 14),
          Text(
            'الأصناف مخفية حتى بدء التجهيز',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w900,
              color: Colors.blueGrey.shade900,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'اضغط على زر (بدء التجهيز) لاستلام الأوردر وعرض المنتجات المطلوبة',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              height: 1.4,
              color: Colors.blueGrey.shade700,
            ),
          ),
          const SizedBox(height: 20),
          if (block case final blocked?) ...[
            if (blocked.reason == PreparerBlockReason.overdue) ...[
              PreparerBlockBanner(block: blocked),
              const SizedBox(height: 8),
            ],
            PreparerLockedButton(
              key: const Key('preparer-locked-start-prep-blocked'),
              title: 'بدء التجهيز',
              block: blocked,
            ),
          ] else
            FilledButton.icon(
              key: const Key('preparer-locked-start-prep'),
              onPressed: onStartPrep,
              icon: const Icon(Icons.play_circle_fill_rounded),
              label: const Text(
                'بدء التجهيز',
                style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
              ),
              style: FilledButton.styleFrom(
                backgroundColor: Colors.orange.shade700,
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
              ),
            ),
        ],
      ),
    );
  }
}

/// Non-interactive banner: prep finishes only when the cashier rings Fujitsu.
class _AwaitingCashierBanner extends StatelessWidget {
  const _AwaitingCashierBanner();

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('prep-awaiting-cashier'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      decoration: BoxDecoration(
        color: Colors.blueGrey.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.blueGrey.shade200),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.point_of_sale_rounded, color: Colors.blueGrey.shade800),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'في انتظار ضرب الفاتورة على الكاشير — سيتم إتمام الطلب وحساب التقييم تلقائياً فور خروج الفاتورة',
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w900,
                color: Colors.blueGrey.shade900,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Admin-only override: force-complete via `complete_order_prep` RPC.
/// Never mounted for preparer / taker / non-admin staff.
class _AdminForceFinishPrepButton extends ConsumerWidget {
  final Map<String, dynamic> order;
  const _AdminForceFinishPrepButton({required this.order});

  Future<void> _forceComplete(
    BuildContext context,
    WidgetRef ref, {
    required bool allChecked,
  }) async {
    // Hard gate: staff role must be admin (ignore profile isRealAdmin).
    final staff = ref.read(staffSessionProvider);
    if (staff?.isAdmin != true) return;

    final l10n = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    if (!allChecked) {
      messenger.showSnackBar(SnackBar(
          content: Text(l10n.adminCheckAllItemsFirst),
          backgroundColor: AppColors.secondary));
      return;
    }
    try {
      await Supabase.instance.client.rpc(
        'complete_order_prep',
        params: {
          'p_order_id': order['id'],
          'p_set_ready': true,
        },
      );
      messenger.showSnackBar(SnackBar(
          content: Text(l10n.adminPreparationFinished),
          backgroundColor: AppColors.success));
    } on PostgrestException catch (error) {
      try {
        final done = DateTime.now().toUtc();
        final holdSecs = orderHoldSeconds(order, done);
        final net = orderNetPrepDuration(order, completedAt: done);
        await updateOrderRow(
            Supabase.instance.client, '${order['id']}', <String, dynamic>{
          'prep_completed_at': done.toIso8601String(),
          'status': OrderStatus.readyForDelivery.value,
          'is_switched': false,
          'switch_reason': null,
          'is_on_hold': false,
          'hold_started_at': null,
          'total_hold_seconds': holdSecs,
          if (net != null) 'prep_duration_seconds': net.inSeconds,
        });
        messenger.showSnackBar(SnackBar(
            content: Text(l10n.adminPreparationFinished),
            backgroundColor: AppColors.success));
      } on PostgrestException {
        messenger.showSnackBar(SnackBar(
            content: Text(error.message),
            backgroundColor: AppColors.secondary));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final staff = ref.watch(staffSessionProvider);
    // Never render a finish control unless the staff session is admin.
    if (staff?.isAdmin != true) {
      return const _AwaitingCashierBanner();
    }

    final checkedIds = ref.watch(orderPrepChecklistProvider);
    final itemsAsync = ref.watch(adminOrderItemsProvider(order['id']));
    final beingEdited = order['is_being_edited'] == true;

    ref.listen(liveOrdersProvider, (previous, next) {
      final prevList = previous?.valueOrNull;
      final nextList = next.valueOrNull;
      if (prevList == null || nextList == null) return;
      Map<String, dynamic>? prevOrder;
      Map<String, dynamic>? nextOrder;
      for (final row in prevList) {
        if ('${row['id']}' == '${order['id']}') {
          prevOrder = row;
          break;
        }
      }
      for (final row in nextList) {
        if ('${row['id']}' == '${order['id']}') {
          nextOrder = row;
          break;
        }
      }
      if (prevOrder == null || nextOrder == null) return;
      if (prevOrder['is_being_edited'] == true &&
          nextOrder['is_being_edited'] != true) {
        ref.invalidate(adminOrderItemsProvider('${order['id']}'));
      }
    });

    final prepItems = itemsAsync.valueOrNull ?? const <AdminOrderItem>[];
    final totalItems = prepItems.length;
    final preparedCount = prepItems
        .where((i) => i.isPrepared || checkedIds.contains(i.id))
        .length;
    final allChecked = totalItems > 0 && preparedCount == totalItems;
    final locked = beingEdited;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _AwaitingCashierBanner(),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          height: 52,
          child: OutlinedButton.icon(
            key: const Key('action-finish-prep-admin'),
            icon: Icon(
              locked ? Icons.lock_clock_rounded : Icons.admin_panel_settings,
            ),
            label: Text(
              locked
                  ? (order['editing_started_by']?.toString() == 'customer'
                      ? 'بانتظار تعديل العميل للطلب'
                      : 'بانتظار تعديل الطلب')
                  : 'إتمام يدوي (أدمن فقط)',
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w900),
            ),
            style: OutlinedButton.styleFrom(
              foregroundColor: locked
                  ? Colors.black87
                  : (allChecked ? AppColors.success : Colors.blueGrey),
              side: BorderSide(
                color: locked
                    ? const Color(0xFFFFA000)
                    : (allChecked ? AppColors.success : Colors.blueGrey),
              ),
            ),
            onPressed: locked
                ? null
                : () => _forceComplete(context, ref, allChecked: allChecked),
          ),
        ),
      ],
    );
  }
}

/// «إسناد الأوردر للطيار»: pick a driver, then «بدء التوصيل» assigns him and
/// moves the order to «للطيار». [enabled] is false until the prep is done.
/// With [startDelivery] false it only records the driver (orders already
/// marked ready by the warehouse).
class _AdminDriverAssigner extends ConsumerStatefulWidget {
  final Map<String, dynamic> order;
  final bool enabled;
  final bool startDelivery;
  const _AdminDriverAssigner({
    super.key,
    required this.order,
    required this.enabled,
    required this.startDelivery,
  });

  @override
  ConsumerState<_AdminDriverAssigner> createState() =>
      _AdminDriverAssignerState();
}

class _AdminDriverAssignerState extends ConsumerState<_AdminDriverAssigner> {
  String? selectedDriver;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    selectedDriver = widget.order['driver_name']?.toString();
  }

  Future<void> _submit() async {
    final l10n = AppLocalizations.of(context)!;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _saving = true);
    try {
      final orderId = widget.order['id'].toString();
      final previous = (widget.order['status'] ?? 'preparing').toString();
      await updateOrderRow(Supabase.instance.client, orderId, <String, dynamic>{
        'driver_name': selectedDriver,
        if (widget.startDelivery) 'status': OrderStatus.readyForDelivery.value,
      });
      if (widget.startDelivery) {
        dispatchOrderPush(
          Supabase.instance.client,
          orderId: orderId,
          trigger: 'status',
          previousStatus: previous,
        );
      }
      messenger.showSnackBar(SnackBar(
          content: Text(l10n.adminOrderAssignedToDriver),
          backgroundColor: AppColors.success));
    } on PostgrestException catch (error) {
      messenger.showSnackBar(SnackBar(
          content: Text(error.message), backgroundColor: AppColors.secondary));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final palette = context.palette;
    final staff = ref.watch(activeStaffProvider);
    final drivers = [
      for (final member in staff.valueOrNull ?? const [])
        if (member['role'] == 'driver') '${member['name']}',
    ];
    final value = drivers.contains(selectedDriver) ? selectedDriver : null;

    return Container(
      key: const Key('driver-assigner'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: palette.isDark
              ? Colors.blue.withValues(alpha: 0.15)
              : Colors.blue.shade50,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
              color: palette.isDark
                  ? Colors.blue.withValues(alpha: 0.3)
                  : Colors.blue.shade200)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('إسناد الأوردر للطيار',
              style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 16,
                  color: Colors.blue)),
          if (!widget.enabled) ...[
            const SizedBox(height: 4),
            Text('أتمم تجهيز الطلب أولاً',
                key: const Key('driver-assigner-locked'),
                style: TextStyle(fontSize: 12, color: palette.muted)),
          ],
          const SizedBox(height: 12),
          if (staff.isLoading)
            const LinearProgressIndicator()
          else
            DropdownButtonFormField<String>(
              key: const Key('driver-dropdown'),
              initialValue: value,
              isExpanded: true,
              decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  fillColor: palette.card,
                  filled: true),
              hint: Text(l10n.adminSelectDriver),
              items: [
                for (final name in drivers)
                  DropdownMenuItem(value: name, child: Text(name)),
              ],
              onChanged: widget.enabled
                  ? (val) => setState(() => selectedDriver = val)
                  : null,
            ),
          const SizedBox(height: 12),
          SizedBox(
            height: 48,
            child: FilledButton.icon(
              key: const Key('action-start-delivery'),
              style: FilledButton.styleFrom(backgroundColor: Colors.blue),
              onPressed:
                  widget.enabled && value != null && !_saving ? _submit : null,
              icon: Icon(widget.startDelivery
                  ? Icons.delivery_dining_rounded
                  : Icons.person_add_alt_1_rounded),
              label: Text(
                widget.startDelivery
                    ? 'بدء التوصيل'
                    : l10n.adminAssignToSelectedDriver,
                style: const TextStyle(fontWeight: FontWeight.w900),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CheckableProductsList extends ConsumerWidget {
  const _CheckableProductsList({
    required this.items,
    required this.orderId,
    required this.notifyCustomer,
    this.customerUserId,
  });

  final List<AdminOrderItem> items;
  final String orderId;
  final bool notifyCustomer;
  final String? customerUserId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final checkedItemIds = ref.watch(orderPrepChecklistProvider);
    final items = this.items;
    final palette = context.palette;
    final pendingAlts =
        ref.watch(pendingOrderAlternativesProvider(orderId)).valueOrNull ??
            const [];
    final pendingItemIds = {
      for (final a in pendingAlts) a.originalOrderItemId,
    };

    // Merge live `is_prepared` with the local checklist. Never drop a tick
    // just because the receiver refreshed the order.
    ref.listen<AsyncValue<List<AdminOrderItem>>>(
      adminOrderItemsProvider(orderId),
      (previous, next) {
        final list = next.valueOrNull;
        if (list == null) return;
        final alive = {for (final item in list) item.id};
        final current = ref.read(orderPrepChecklistProvider);
        final merged = <String>{
          for (final id in current)
            if (alive.contains(id)) id,
          for (final item in list)
            if (item.isPrepared) item.id,
        };
        if (setEquals(current, merged)) return;
        ref.read(orderPrepChecklistProvider.notifier).state = merged;
        unawaited(OrderPrepChecklistStore.save(orderId, merged));
      },
    );

    ref.listen<AsyncValue<List<AdminOrderItem>>>(
      adminOrderItemsProvider(orderId),
      (previous, next) {
        final before = previous?.valueOrNull;
        final after = next.valueOrNull;
        if (before == null || after == null) return;
        final staff = ref.read(staffSessionProvider);
        if (staff == null || !staff.isPreparer) return;
        final beforeIds = {for (final item in before) item.id};
        final afterIds = {for (final item in after) item.id};
        final added = afterIds.difference(beforeIds);
        final removed = beforeIds.difference(afterIds);
        if (added.isEmpty && removed.isEmpty) return;
        if (ref.read(orderLocalItemEditProvider) == orderId) {
          ref.read(orderLocalItemEditProvider.notifier).state = null;
          return;
        }
        final orders = ref.read(liveOrdersProvider).valueOrNull ?? const [];
        Map<String, dynamic>? order;
        for (final row in orders) {
          if ('${row['id']}' == orderId) order = row;
        }
        final updatedBy = '${order?['items_updated_by'] ?? ''}'.trim();
        final actor = updatedBy.isNotEmpty
            ? updatedBy
            : (order?['taker_name'] ?? 'المتلقي').toString();
        final message = added.isNotEmpty
            ? 'تم إضافة صنف جديد بواسطة $actor'
            : 'تم إلغاء/حذف صنف بواسطة $actor';
        unawaited(TopCountdownNotification.show(
          context,
          title: added.isNotEmpty ? 'صنف جديد' : 'صنف محذوف',
          message: message,
        ));
      },
    );

    final seen = ref.watch(orderSeenItemIdsProvider(orderId));
    if (seen == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ref.read(orderSeenItemIdsProvider(orderId).notifier).state = {
          for (final item in items) item.id,
        };
      });
    }

    return OrderItemCategoryList(
      items: items,
      checkedIds: {
        ...checkedItemIds,
        for (final item in items)
          if (item.isPrepared) item.id,
      },
      itemBuilder: (item) => _PrepItemCard(
        item: item,
        isNew: seen != null && !seen.contains(item.id),
        isChecked: checkedItemIds.contains(item.id) || item.isPrepared,
        hasPendingAlternatives: pendingItemIds.contains(item.id),
        insistOnOriginal: () {
          final at = ref.watch(originalItemRequiredProvider)[item.id];
          return at != null &&
              DateTime.now().difference(at) < const Duration(minutes: 10);
        }(),
        onToggle: (checked) async {
          // Optimistic local update, then persist for live Admin viewers.
          if (checked) {
            ref
                .read(orderPrepChecklistProvider.notifier)
                .update((state) => {...state, item.id});
          } else {
            ref
                .read(orderPrepChecklistProvider.notifier)
                .update((state) => {...state}..remove(item.id));
          }
          unawaited(OrderPrepChecklistStore.save(
            orderId,
            ref.read(orderPrepChecklistProvider),
          ));
          try {
            await ref
                .read(adminOrdersRepositoryProvider)
                .setItemPrepared(item.id, checked);
          } catch (error) {
            if (!context.mounted) return;
            // Revert optimistic flip on failure.
            if (checked) {
              ref
                  .read(orderPrepChecklistProvider.notifier)
                  .update((state) => {...state}..remove(item.id));
            } else {
              ref
                  .read(orderPrepChecklistProvider.notifier)
                  .update((state) => {...state, item.id});
            }
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text('$error'),
              backgroundColor: AppColors.secondary,
            ));
          }
        },
        onSendAlternatives: () async {
          final sent = await showSendAlternativesSheet(
            context,
            orderId: orderId,
            item: item,
            notifyCustomer: notifyCustomer,
            customerUserId: customerUserId,
          );
          if (!sent) return;
          ref.invalidate(orderAlternativesProvider(orderId));
          ref.invalidate(pendingOrderAlternativesProvider(orderId));
          ref.invalidate(pendingAlternativeOrderIdsProvider);
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(
                notifyCustomer
                    ? 'تم إرسال البدائل للعميل'
                    : 'تم إرسال البدائل للمتلقي',
              ),
              backgroundColor: AppColors.success,
            ));
          }
        },
        canSendAlternatives: _canSendSubstitutes(
          ref.watch(staffSessionProvider),
        ),
        palette: palette,
      ),
    );
  }
}

class _PrepItemCard extends StatelessWidget {
  const _PrepItemCard({
    required this.item,
    required this.isChecked,
    required this.hasPendingAlternatives,
    this.insistOnOriginal = false,
    required this.onToggle,
    required this.onSendAlternatives,
    required this.canSendAlternatives,
    required this.palette,
    this.isNew = false,
  });

  final AdminOrderItem item;
  final bool isNew;
  final bool isChecked;
  final bool hasPendingAlternatives;
  final bool insistOnOriginal;
  final ValueChanged<bool> onToggle;
  final VoidCallback onSendAlternatives;
  final bool canSendAlternatives;
  final AppPalette palette;

  void _copyBarcode(BuildContext context, String barcode) {
    Clipboard.setData(ClipboardData(text: barcode));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('تم نسخ الباركود'),
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: 1),
      ),
    );
  }

  // Dark text on solid amber: readable in sunlight and in dark mode.
  Widget _qtyBadge() => Container(
        key: Key('prep-item-qty-${item.id}'),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFFFFD54F),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFFB45309), width: 1.2),
        ),
        child: Text(
          item.quantityLabel,
          style: const TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 14,
            color: Color(0xFF1C1917),
          ),
        ),
      );

  /// Compact copyable barcode for the mobile metadata strip.
  Widget _barcodeChip(BuildContext context, String barcode) {
    return Material(
      color: palette.background.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        key: Key('prep-item-barcode-${item.id}'),
        onTap: () => _copyBarcode(context, barcode),
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              BarcodeIcon(size: 15, color: palette.muted),
              const SizedBox(width: 4),
              Text(
                barcode,
                textDirection: TextDirection.ltr,
                style: TextStyle(
                  fontSize: 13,
                  fontFamily: 'monospace',
                  fontFeatures: const [FontFeature.tabularFigures()],
                  fontWeight: FontWeight.w900,
                  color: palette.onSurface,
                ),
              ),
              const SizedBox(width: 4),
              Icon(Icons.copy_rounded, size: 14, color: palette.accent),
            ],
          ),
        ),
      ),
    );
  }

  Widget _productName({required double fontSize}) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isNew)
            Container(
              key: Key('prep-item-new-${item.id}'),
              margin: const EdgeInsets.only(bottom: 4),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: const Color(0xFFFEF3C7),
                borderRadius: BorderRadius.circular(999),
              ),
              child: const Text(
                'صنف جديد',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFF92400E),
                ),
              ),
            ),
          Text(
            item.productName,
            key: Key('prep-item-name-${item.id}'),
            softWrap: true,
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: FontWeight.w900,
              height: 1.3,
              decoration: isChecked ? TextDecoration.lineThrough : null,
              color: isChecked ? palette.muted : palette.onSurface,
            ),
          ),
        ],
      );

  Widget _stockBadge() {
    final stock = item.stockLabel;
    if (stock == null) return const SizedBox.shrink();
    final empty = (item.stockQuantity ?? 1) <= 0;
    return Container(
      key: Key('prep-item-stock-${item.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: empty ? const Color(0xFFFFF7ED) : const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: empty ? const Color(0xFFEA580C) : const Color(0xFFCBD5E1),
        ),
      ),
      child: Text(
        'المخزون: $stock',
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w800,
          color: empty ? const Color(0xFFC2410C) : const Color(0xFF475569),
        ),
      ),
    );
  }

  Widget _qtyStockRow() {
    return Row(
      key: Key('prep-item-qty-stock-${item.id}'),
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: _qtyBadge(),
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerEnd,
              child: _stockBadge(),
            ),
          ),
        ),
      ],
    );
  }

  Widget _priceBarcodeRow(BuildContext context, String? barcode) {
    return Row(
      key: Key('prep-item-price-barcode-${item.id}'),
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: _priceRow(fontSize: 14),
          ),
        ),
        if (barcode != null && barcode.isNotEmpty) ...[
          const SizedBox(width: 8),
          Flexible(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerEnd,
                child: _barcodeChip(context, barcode),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _notesStrip(String note) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: Colors.amber.shade100,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Colors.amber.shade700),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.comment_rounded, size: 15, color: Colors.amber.shade900),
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
      );

  Widget _alternativesButton() {
    if (!canSendAlternatives) return const SizedBox.shrink();
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        onPressed: hasPendingAlternatives ? null : onSendAlternatives,
        icon: Icon(
          hasPendingAlternatives
              ? Icons.hourglass_top_rounded
              : Icons.swap_horiz_rounded,
          size: 18,
        ),
        label: Text(
          hasPendingAlternatives ? 'بدائل بانتظار الرد' : 'إرسال بدائل',
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
        style: TextButton.styleFrom(
          foregroundColor: Colors.deepOrange,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          visualDensity: VisualDensity.compact,
        ),
      ),
    );
  }

  /// Narrow phones: row 1 = checkbox · thumb · full name (never truncated);
  /// row 2 = qty · barcode · stock · price.
  Widget _mobileBody(BuildContext context, String? barcode) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Transform.scale(
              scale: 1.25,
              child: Checkbox(
                key: Key('prep-item-check-${item.id}'),
                value: isChecked,
                activeColor: AppColors.success,
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(4)),
                onChanged: (val) => onToggle(val == true),
              ),
            ),
            const SizedBox(width: 4),
            ProductThumb(
              imageUrl: item.imageUrl,
              size: 52,
              iconSize: 22,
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
                  _productName(fontSize: 14.5),
                  if (item.hasOffer)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: _offerBadge(),
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _qtyStockRow(),
        const SizedBox(height: 8),
        _priceBarcodeRow(context, barcode),
        if (item.trimmedNotes case final note?) ...[
          const SizedBox(height: 8),
          _notesStrip(note),
        ],
        if (insistOnOriginal && !hasPendingAlternatives) ...[
          const SizedBox(height: 8),
          const Text(
            'مطلوب الصنف الأصلي',
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 12,
              color: AppColors.primary,
            ),
          ),
        ],
        if (canSendAlternatives) ...[
          const SizedBox(height: 4),
          _alternativesButton(),
        ],
      ],
    );
  }

  Widget _offerBadge() => Container(
        key: Key('prep-item-offer-${item.id}'),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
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
      );

  Widget _priceRow({required double fontSize}) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (item.displayListPrice case final list?) ...[
            Text(
              AppCurrency.of(list),
              style: TextStyle(
                fontSize: fontSize - 1.5,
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
              fontSize: fontSize,
              fontWeight: FontWeight.w900,
            ),
          ),
        ],
      );

  Widget _wideBody(BuildContext context, String? barcode) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Transform.scale(
              scale: 1.3,
              child: Checkbox(
                key: Key('prep-item-check-${item.id}'),
                value: isChecked,
                activeColor: AppColors.success,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(4)),
                onChanged: (val) => onToggle(val == true),
              ),
            ),
            const SizedBox(width: 8),
            ProductThumb(
              imageUrl: item.imageUrl,
              size: 52,
              iconSize: 20,
              openLightboxOnTap: true,
              productName: item.productName,
              barcode: item.barcode,
              heroTag: 'prep-thumb-${item.id}',
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _productName(fontSize: 15),
                  if (item.hasOffer)
                    Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: _offerBadge(),
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _qtyStockRow(),
        const SizedBox(height: 8),
        _priceBarcodeRow(context, barcode),
        if (item.trimmedNotes case final note?) ...[
          const SizedBox(height: 8),
          _notesStrip(note),
        ],
        if (insistOnOriginal && !hasPendingAlternatives) ...[
          const SizedBox(height: 8),
          const Text(
            'مطلوب الصنف الأصلي',
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 12,
              color: AppColors.primary,
            ),
          ),
        ],
        if (canSendAlternatives) ...[
          const SizedBox(height: 4),
          _alternativesButton(),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final barcode = item.barcode?.trim();
    final hasBarcode = barcode != null && barcode.isNotEmpty;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isChecked
            ? (palette.isDark
                ? Colors.green.withValues(alpha: 0.15)
                : Colors.green.shade50)
            : palette.card,
        border: Border.all(
          color: hasPendingAlternatives
              ? Colors.deepOrange
              : isChecked
                  ? Colors.green
                  : palette.border,
          width: isChecked || hasPendingAlternatives ? 2 : 1,
        ),
        borderRadius: BorderRadius.circular(12),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final mobile = constraints.maxWidth < 520;
          return mobile
              ? _mobileBody(context, hasBarcode ? barcode : null)
              : _wideBody(context, hasBarcode ? barcode : null);
        },
      ),
    );
  }
}

class _ActionCard extends StatelessWidget {
  final String title, desc;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;
  const _ActionCard(
      {super.key,
      required this.title,
      required this.desc,
      required this.icon,
      required this.color,
      required this.onTap});
  @override
  Widget build(BuildContext context) {
    final effective = color;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
            color: effective.withValues(alpha: 0.1),
            border: Border.all(color: effective.withValues(alpha: 0.3)),
            borderRadius: BorderRadius.circular(16)),
        child: Row(children: [
          Icon(icon, color: effective, size: 40),
          const SizedBox(width: 16),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                Text(title,
                    style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 18,
                        color: effective)),
                Text(desc, style: TextStyle(color: context.palette.muted))
              ]))
        ]),
      ),
    );
  }
}

/// 2-column grid of equal square-ish [_ActionTile]s.
class _ActionTileGrid extends StatelessWidget {
  const _ActionTileGrid({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      const spacing = 10.0;
      final tileWidth = (constraints.maxWidth - spacing) / 2;
      // Keep ≥ ~132px of height on narrow panels; 1.05–1.20 otherwise.
      final ratio = (tileWidth / 132).clamp(0.8, 1.2).toDouble();
      return GridView.count(
        crossAxisCount: 2,
        mainAxisSpacing: spacing,
        crossAxisSpacing: spacing,
        childAspectRatio: ratio,
        shrinkWrap: true,
        padding: EdgeInsets.zero,
        physics: const NeverScrollableScrollPhysics(),
        children: children,
      );
    });
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({
    super.key,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.color,
    this.onTap,
    this.enabled = true,
    this.active = false,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Color color;
  final VoidCallback? onTap;
  final bool enabled;

  /// Highlights the subtitle (e.g. «جاري التعديل الآن»).
  final bool active;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final effective = enabled ? color : Colors.blueGrey;
    return Opacity(
      opacity: enabled ? 1 : 0.55,
      child: Material(
        color: effective.withValues(alpha: 0.08),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: effective.withValues(alpha: 0.32)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: enabled ? onTap : null,
          hoverColor: effective.withValues(alpha: 0.10),
          splashColor: effective.withValues(alpha: 0.16),
          child: LayoutBuilder(builder: (context, c) {
            // Scale down (never overflow) when the panel is very narrow.
            return FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox(
                width: c.maxWidth,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 12,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: effective.withValues(alpha: 0.14),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          enabled ? icon : Icons.lock_rounded,
                          color: effective,
                          size: 28,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        title,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 15,
                          height: 1.25,
                          color: effective,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight:
                              active ? FontWeight.w900 : FontWeight.w600,
                          color: active ? color : palette.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }),
        ),
      ),
    );
  }
}

// ==========================================
// 8. شاشات الإدارة الكاملة (المنتجات، الطاقم، التقارير)
// ==========================================

class _ProductsGridView extends ConsumerStatefulWidget {
  const _ProductsGridView();

  @override
  ConsumerState<_ProductsGridView> createState() => _ProductsGridViewState();
}

class _ProductsGridViewState extends ConsumerState<_ProductsGridView> {
  /// Optimistic `image_url` overrides keyed by product id after upload.
  final Map<String, String> _imageOverrides = {};

  /// Hand-picked products across category/filter changes (never cleared on
  /// filter change — only via «إلغاء التحديد»).
  final _selectedProductsMap = <String, Map<String, dynamic>>{};

  /// When true (or when any product is already selected), card taps toggle
  /// selection instead of opening كارتة الصنف.
  var _quickSelectMode = false;
  var _mobileToolsOpen = false;
  var _desktopToolsOpen = true;
  var _scanning = false;
  late final TextEditingController _searchController;
  final _productsScroll = ScrollController();
  final _toolsScroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _searchController =
        TextEditingController(text: ref.read(adminProductSearchProvider));
  }

  @override
  void dispose() {
    _searchController.dispose();
    _productsScroll.dispose();
    _toolsScroll.dispose();
    super.dispose();
  }

  void _refreshProducts() {
    ref.invalidate(adminProductsProvider);
  }

  void _setSearch(String value) {
    ref.read(adminScannedBarcodeProvider.notifier).state = null;
    ref.read(adminProductSearchProvider.notifier).state = value;
    setState(() {});
  }

  void _clearProductFilters() {
    ref.read(adminProductFilterProvider.notifier).state = 0;
    ref.read(adminProductOffersOnlyProvider.notifier).state = false;
    ref.read(adminProductStockScopeProvider.notifier).state =
        ProductSearchFilterMode.allItems;
    ref.read(adminProductPacksProvider.notifier).state = {};
    ref.read(adminProductCategoryIdProvider.notifier).state = null;
    ref.read(adminProductPromoProgramIdsProvider.notifier).state = {};
  }

  Future<void> _scanProductBarcode() async {
    if (_scanning) return;
    _scanning = true;
    FocusScope.of(context).unfocus();
    final l10n = AppLocalizations.of(context)!;
    try {
      String? result;
      try {
        result = await ref.read(barcodeScannerProvider)(context);
      } on PlatformException {
        if (mounted) _toast(l10n.cameraOpenFailed);
        return;
      } on MissingPluginException {
        if (mounted) _toast(l10n.barcodeScanUnsupported);
        return;
      }
      if (!mounted || result == null) return;
      final barcode = normalizeAdminBarcode(result);
      if (barcode.isEmpty || barcode == '-1') return;

      // The customer scanner already gives sound and haptic feedback.
      _searchController.value = TextEditingValue(
        text: barcode,
        selection: TextSelection.collapsed(offset: barcode.length),
      );
      // A scan is a direct lookup: unrelated filters must not hide the item.
      _clearProductFilters();
      ref.read(adminProductSearchProvider.notifier).state = barcode;
      ref.read(adminScannedBarcodeProvider.notifier).state = barcode;
      ref.invalidate(adminProductsProvider);
      setState(() => _mobileToolsOpen = false);
      if (_productsScroll.hasClients) _productsScroll.jumpTo(0);

      try {
        final rows = await ref.read(adminProductsProvider.future);
        if (!mounted || ref.read(adminScannedBarcodeProvider) != barcode) {
          return;
        }
        if (rows.isEmpty) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(
              content: Text('لم يتم العثور على منتج بالباركود: $barcode'),
              action: SnackBarAction(
                label: 'مسح باركود آخر',
                onPressed: () => unawaited(_scanProductBarcode()),
              ),
            ));
        }
      } catch (_) {
        // The products area shows the provider error.
      }
    } finally {
      _scanning = false;
    }
  }

  bool get _selectionModeActive =>
      _quickSelectMode || _selectedProductsMap.isNotEmpty;

  Product _asProduct(Map<String, dynamic> p) {
    final id = '${p['id']}';
    final stock = switch (p['stock_quantity']) {
      final num n => n.round(),
      final String t => int.tryParse(t) ?? 0,
      _ => 0,
    };
    final discount = double.tryParse('${p['discount_price']}');
    return Product(
      id: id,
      name: p['name']?.toString() ?? '',
      price: double.tryParse('${p['price']}') ?? 0,
      imageUrl: _imageOverrides[id] ?? p['image_url']?.toString(),
      barcode: p['barcode']?.toString(),
      posItemEan: p['pos_item_ean']?.toString(),
      lastCost: parseAdminLastCost(p['last_cost']),
      stockQuantity: stock,
      isActive: p['is_active'] as bool? ?? true,
      unit: p['unit']?.toString() ?? Product.defaultUnit,
      category: p['category']?.toString(),
      discountPrice: discount,
      offerStartDate: DateTime.tryParse('${p['offer_start_date'] ?? ''}'),
      offerEndDate: DateTime.tryParse('${p['offer_end_date'] ?? ''}'),
      pieces: switch (p['pieces']) {
        final num n => n.round().clamp(1, 999999),
        final String t => int.tryParse(t) ?? 1,
        _ => 1,
      },
      isWeightBased: parseWeightFlag(p['is_weight_based']),
    );
  }

  Set<String> _barcodesForSelectedPrograms(
    List<PromoProgramFilterOption> programs,
    Set<String> selectedIds,
  ) {
    if (selectedIds.isEmpty) return const {};
    final out = <String>{};
    for (final program in programs) {
      if (!selectedIds.contains(program.id)) continue;
      out.addAll(program.barcodes);
    }
    return out;
  }

  List<Map<String, dynamic>> _applyExtraFilters(
    List<Map<String, dynamic>> rows, {
    Set<String>? promoBarcodes,
  }) {
    final packs = ref.read(adminProductPacksProvider);
    final selectedProgramIds = ref.read(adminProductPromoProgramIdsProvider);
    final barcodes = promoBarcodes ??
        _barcodesForSelectedPrograms(
          ref.read(adminPromoProgramsFilterProvider).valueOrNull ?? const [],
          selectedProgramIds,
        );
    return [
      for (final row in rows)
        if ((packs.isEmpty || _matchesPack(_asProduct(row), packs)) &&
            (selectedProgramIds.isEmpty ||
                barcodes.contains('${row['barcode'] ?? ''}'.trim())))
          row,
    ];
  }

  bool _matchesPack(Product product, Set<String> packs) {
    if (packs.isEmpty) return true;
    return (packs.contains('piece') && product.isPieceUnit) ||
        (packs.contains('box') && product.isBoxUnit) ||
        (packs.contains('weight') && product.isWeightBased);
  }

  void _togglePack(String pack) {
    final current = {...ref.read(adminProductPacksProvider)};
    if (!current.remove(pack)) current.add(pack);
    ref.read(adminProductPacksProvider.notifier).state = current;
  }

  void _toggleSelected(Map<String, dynamic> row) {
    final id = '${row['id']}';
    setState(() {
      if (_selectedProductsMap.containsKey(id)) {
        _selectedProductsMap.remove(id);
      } else {
        _selectedProductsMap[id] = Map<String, dynamic>.from(row);
      }
    });
  }

  Future<void> _openMagazine({required bool selectedOnly}) async {
    // «مشاريع مجلة العروض»: resume a saved magazine before loading anything.
    final choice = await pickMagazineProject(context);
    if (choice == null || !mounted) return;
    final resumeId = choice.resumeProjectId;
    if (resumeId != null) {
      await openMagazineProject(context, resumeId);
      return;
    }
    List<Product> products;
    final programIds = ref.read(adminProductPromoProgramIdsProvider);
    if (selectedOnly) {
      products = [
        for (final row in _selectedProductsMap.values) _asProduct(row),
      ];
      if (products.isEmpty) {
        _toast('حدّد أصنافاً أولاً أو اختر برامج الترويج / العروض');
        return;
      }
    } else if (programIds.isNotEmpty) {
      // Programs open with their own pages (page_number / page_name / order),
      // never re-paginated by category.
      _toast('جاري تحميل صفحات برامج الترويج…');
      final sources = <MagazineProgramSource>[];
      try {
        final options = await ref.read(adminPromoProgramsFilterProvider.future);
        final service = PromoProgramService();
        for (final option in options) {
          if (!programIds.contains(option.id)) continue;
          final snapshot = await service.loadSnapshot(option.id);
          if (snapshot != null) {
            sources.add(MagazineProgramSource.fromSnapshot(snapshot));
          }
        }
      } catch (e) {
        if (!mounted) return;
        _toast('تعذّر تحميل برامج الترويج: $e');
        return;
      }
      if (!mounted) return;
      if (sources.isEmpty) {
        _toast('لا توجد أصناف في البرامج المحددة');
        return;
      }
      await showPromotionalMagazineGenerator(
        context,
        products: const [],
        programs: sources,
        chooseProject: false,
      );
      return;
    } else {
      _toast('جاري تحميل كل العروض…');
      try {
        final rows = await fetchAllAdminOfferRows(
          isActiveFilter: ref.read(adminProductFilterProvider),
          stockScope: ref.read(adminProductStockScopeProvider),
          nameContains: ref.read(adminProductSearchProvider),
          categoryId: ref.read(adminProductCategoryIdProvider),
          packs: ref.read(adminProductPacksProvider),
        );
        final filtered = _applyExtraFilters(rows);
        products = [for (final r in filtered) _asProduct(r)];
      } catch (e) {
        if (!mounted) return;
        _toast('تعذّر تحميل العروض: $e');
        return;
      }
      if (products.isEmpty) {
        if (!mounted) return;
        _toast('لا توجد عروض نشطة مطابقة للفلاتر');
        return;
      }
    }
    if (!mounted) return;
    await showPromotionalMagazineGenerator(
      context,
      products: products,
      chooseProject: false,
    );
  }

  Future<void> _openPromoProgramsFilter() async {
    final programsAsync = ref.read(adminPromoProgramsFilterProvider);
    List<PromoProgramFilterOption> programs;
    try {
      programs = programsAsync.valueOrNull ??
          await ref.read(adminPromoProgramsFilterProvider.future);
    } catch (e) {
      if (!mounted) return;
      _toast('تعذّر تحميل برامج الترويج: $e');
      return;
    }
    if (!mounted) return;
    if (programs.isEmpty) {
      _toast('لا توجد برامج ترويج بعد');
      return;
    }
    var draft = {...ref.read(adminProductPromoProgramIdsProvider)};
    final saved = await showDialog<Set<String>>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            return AlertDialog(
              title: const Text('برامج الترويج'),
              content: SizedBox(
                width: 420,
                height: 420,
                child: Column(
                  children: [
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton(
                        onPressed: draft.isEmpty
                            ? null
                            : () => setLocal(() => draft.clear()),
                        child: const Text('مسح الاختيار'),
                      ),
                    ),
                    Expanded(
                      child: ListView.builder(
                        itemCount: programs.length,
                        itemBuilder: (context, index) {
                          final program = programs[index];
                          final selected = draft.contains(program.id);
                          return CheckboxListTile(
                            value: selected,
                            dense: true,
                            controlAffinity: ListTileControlAffinity.leading,
                            title: Text(
                              program.label,
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 13,
                              ),
                            ),
                            subtitle: Text(
                              '${program.itemCount} صنف'
                              '${program.status.isEmpty ? '' : ' · ${program.status}'}',
                            ),
                            onChanged: (v) => setLocal(() {
                              if (v == true) {
                                draft.add(program.id);
                              } else {
                                draft.remove(program.id);
                              }
                            }),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('إلغاء'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, draft),
                  child: Text(
                    draft.isEmpty ? 'تطبيق' : 'تطبيق (${draft.length})',
                  ),
                ),
              ],
            );
          },
        );
      },
    );
    if (saved == null || !mounted) return;
    ref.read(adminProductPromoProgramIdsProvider.notifier).state = saved;
  }

  void _toast(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        duration: const Duration(seconds: 2),
        content: Text(message),
      ));
  }

  Future<void> _copyName(String name) async {
    await Clipboard.setData(ClipboardData(text: name));
    if (mounted) _toast('تم نسخ اسم الصنف');
  }

  Future<void> _copyBarcode(String barcode) async {
    await Clipboard.setData(ClipboardData(text: barcode));
    if (mounted) _toast('تم نسخ الباركود');
  }

  Future<void> _editOfferValidity(Product product) async {
    var start = product.offerStartDate;
    var end = product.offerEndDate;
    var untilStock = start == null && end == null;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            Future<void> pick({required bool isStart}) async {
              final picked = await showDatePicker(
                context: ctx,
                initialDate: (isStart ? start : end) ?? DateTime.now(),
                firstDate: DateTime(2024),
                lastDate: DateTime(2035),
              );
              if (picked == null) return;
              setLocal(() {
                untilStock = false;
                if (isStart) {
                  start = picked;
                } else {
                  end = picked;
                }
              });
            }

            String fmt(DateTime? d) => d == null
                ? '—'
                : '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

            return AlertDialog(
              title: const Text('مدة سريان العرض'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    product.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 12),
                  FilterChip(
                    label: const Text('حتى نفاذ الكمية'),
                    selected: untilStock,
                    onSelected: (_) => setLocal(() {
                      untilStock = true;
                      start = null;
                      end = null;
                    }),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    onPressed: () => pick(isStart: true),
                    child: Text('من: ${fmt(start)}'),
                  ),
                  const SizedBox(height: 6),
                  OutlinedButton(
                    onPressed: () => pick(isStart: false),
                    child: Text('إلى: ${fmt(end)}'),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('إلغاء'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('حفظ'),
                ),
              ],
            );
          },
        );
      },
    );
    if (saved != true || !mounted) return;
    try {
      await Supabase.instance.client.from('products').update({
        'offer_start_date':
            untilStock ? null : start?.toUtc().toIso8601String(),
        'offer_end_date': untilStock ? null : end?.toUtc().toIso8601String(),
      }).eq('id', product.id);
      ref.invalidate(adminProductsProvider);
      _toast('تم حفظ مدة سريان العرض');
    } catch (e) {
      _toast('تعذّر الحفظ — طبّق ترحيل قاعدة البيانات أولاً');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final productsAsync = ref.watch(adminProductsProvider);
    final currentFilter = ref.watch(adminProductFilterProvider);
    final stockScope = ref.watch(adminProductStockScopeProvider);
    final offersOnly = ref.watch(adminProductOffersOnlyProvider);
    final categoryId = ref.watch(adminProductCategoryIdProvider);
    final packs = ref.watch(adminProductPacksProvider);
    final selectedProgramIds = ref.watch(adminProductPromoProgramIdsProvider);
    final promoProgramsAsync = ref.watch(adminPromoProgramsFilterProvider);
    final palette = context.palette;
    final selectedCount = _selectedProductsMap.length;

    Widget filterBtn(int index, String title) {
      final isSelected = currentFilter == index;
      return InkWell(
        onTap: () =>
            ref.read(adminProductFilterProvider.notifier).state = index,
        child: Container(
          margin: EdgeInsets.only(
              left: 8, bottom: MediaQuery.sizeOf(context).width < 768 ? 4 : 8),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
              border: Border.all(
                  color: isSelected ? palette.accent : palette.border),
              borderRadius: BorderRadius.circular(8),
              color: isSelected
                  ? palette.accent.withValues(alpha: 0.1)
                  : palette.card),
          child: Text(title,
              style: TextStyle(
                  color: isSelected ? palette.accent : palette.muted,
                  fontWeight: FontWeight.bold)),
        ),
      );
    }

    final screenWidth = MediaQuery.sizeOf(context).width;
    final isMobile = screenWidth < 768;
    final mobileDropdownWidth = math.max(120.0, (screenWidth - 60) / 2);
    final scanned = ref.watch(adminScannedBarcodeProvider);
    final activeFilters = (currentFilter != 0 ? 1 : 0) +
        (stockScope != ProductSearchFilterMode.allItems ? 1 : 0) +
        (offersOnly ? 1 : 0) +
        packs.length +
        (categoryId != null ? 1 : 0) +
        (selectedProgramIds.isNotEmpty ? 1 : 0);

    final canPromote =
        ref.watch(staffAllowedMenusProvider).contains(AdminMenu.promotions);
    final compactButton = isMobile
        ? const ButtonStyle(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: WidgetStatePropertyAll(
                EdgeInsets.symmetric(horizontal: 10, vertical: 8)),
          )
        : null;
    final promoAction = canPromote
        ? FilledButton.tonalIcon(
            key: const Key('admin-create-promo-program'),
            style: compactButton,
            onPressed: () => showPromoProgramTypeDialog(
              context,
              selectedProducts:
                  _selectedProductsMap.values.toList(growable: false),
            ),
            icon: const Icon(Icons.local_offer_rounded),
            label: Text(
              selectedCount == 0
                  ? 'إنشاء برنامج ترويج'
                  : 'إنشاء برنامج ترويج ($selectedCount)',
            ),
          )
        : null;
    final magazineAction = FilledButton.icon(
      key: const Key('admin-create-offers-magazine'),
      style: compactButton,
      onPressed: () => _openMagazine(selectedOnly: selectedCount > 0),
      icon: const Icon(Icons.auto_awesome_rounded),
      label: Text(
        selectedCount == 0
            ? 'إنشاء مجلة عروض'
            : 'إنشاء مجلة عروض ($selectedCount)',
      ),
    );
    final shelfAction = canPromote
        ? OutlinedButton.icon(
            key: const Key('admin-shelf-labels'),
            style: compactButton,
            onPressed: () => openShelfLabels(context),
            icon: const Icon(Icons.sell_outlined, size: 18),
            label: const Text('ملصقات الرفوف'),
          )
        : null;

    final searchBar = TextField(
      key: const Key('admin-products-search'),
      controller: _searchController,
      textInputAction: TextInputAction.search,
      onChanged: _setSearch,
      onSubmitted: (_) => FocusScope.of(context).unfocus(),
      decoration: InputDecoration(
        hintText: 'ابحث بالاسم أو الباركود...',
        prefixIcon: const Icon(Icons.search_rounded),
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_searchController.text.isNotEmpty)
              IconButton(
                key: const Key('admin-products-search-clear'),
                tooltip: 'مسح البحث',
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  _searchController.clear();
                  _setSearch('');
                },
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
            IconButton(
              key: const Key('admin-products-scan'),
              tooltip: 'مسح باركود المنتج',
              visualDensity: VisualDensity.compact,
              onPressed: _scanProductBarcode,
              icon: Icon(Icons.qr_code_scanner_rounded, color: palette.accent),
            ),
          ],
        ),
        isDense: true,
        filled: true,
        fillColor: palette.card,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide:
              isMobile ? BorderSide(color: palette.border) : BorderSide.none,
        ),
        enabledBorder: isMobile
            ? OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(color: palette.border),
              )
            : null,
      ),
    );

    final statusChips = <Widget>[
      filterBtn(0, l10n.all),
      filterBtn(1, l10n.adminActiveProducts),
      filterBtn(2, l10n.adminInactiveProducts),
    ];

    final Widget filterControls = Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        FilterChip(
          label: const Text('المخزون الفعلي'),
          selected: stockScope == ProductSearchFilterMode.inStock,
          onSelected: (_) {
            final next = stockScope == ProductSearchFilterMode.inStock
                ? ProductSearchFilterMode.allItems
                : ProductSearchFilterMode.inStock;
            ref.read(adminProductStockScopeProvider.notifier).state = next;
          },
        ),
        FilterChip(
          label: const Text('الغير متوفر'),
          selected: stockScope == ProductSearchFilterMode.outOfStock,
          onSelected: (_) {
            final next = stockScope == ProductSearchFilterMode.outOfStock
                ? ProductSearchFilterMode.allItems
                : ProductSearchFilterMode.outOfStock;
            ref.read(adminProductStockScopeProvider.notifier).state = next;
          },
        ),
        FilterChip(
          label: const Text('العروض'),
          selected: offersOnly,
          onSelected: (_) => ref
              .read(adminProductOffersOnlyProvider.notifier)
              .state = !offersOnly,
        ),
        FilterChip(
          label: const Text('قطعة'),
          selected: packs.contains('piece'),
          onSelected: (_) => _togglePack('piece'),
        ),
        FilterChip(
          label: const Text('علبة'),
          selected: packs.contains('box'),
          onSelected: (_) => _togglePack('box'),
        ),
        FilterChip(
          label: const Text('وزن'),
          selected: packs.contains('weight'),
          onSelected: (_) => _togglePack('weight'),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: isMobile ? mobileDropdownWidth : 220,
          child: DropdownButtonFormField<String?>(
            key: const Key('admin-products-category-filter'),
            value: categoryId,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: 'الأقسام',
              filled: true,
              fillColor: palette.card,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('كل الأقسام'),
              ),
              for (final cat in MainCategories.all)
                DropdownMenuItem<String?>(
                  value: cat.id,
                  child: Text(cat.name, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) =>
                ref.read(adminProductCategoryIdProvider.notifier).state = v,
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: isMobile ? mobileDropdownWidth : 260,
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: 'برامج الترويج',
              filled: true,
              fillColor: palette.card,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
              ),
              suffixIcon: selectedProgramIds.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'مسح الاختيار',
                      onPressed: () => ref
                          .read(adminProductPromoProgramIdsProvider.notifier)
                          .state = {},
                      icon: const Icon(Icons.clear_rounded, size: 18),
                    ),
            ),
            child: InkWell(
              key: const Key('admin-products-promo-programs-filter'),
              onTap: () => unawaited(_openPromoProgramsFilter()),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      selectedProgramIds.isEmpty
                          ? (promoProgramsAsync.isLoading
                              ? 'جاري التحميل…'
                              : 'كل البرامج')
                          : '${selectedProgramIds.length} برنامج محدد',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: selectedProgramIds.isEmpty
                            ? FontWeight.w600
                            : FontWeight.w800,
                        color: selectedProgramIds.isEmpty
                            ? palette.muted
                            : palette.accent,
                      ),
                    ),
                  ),
                  if (selectedProgramIds.isNotEmpty)
                    Container(
                      margin: const EdgeInsetsDirectional.only(end: 4),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: palette.accent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${selectedProgramIds.length}',
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 12,
                          color: palette.accent,
                        ),
                      ),
                    ),
                  const Icon(Icons.arrow_drop_down_rounded),
                ],
              ),
            ),
          ),
        ),
      ],
    );

    final Widget bulkControls = Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        FilterChip(
          key: const Key('admin-products-quick-select'),
          label: const Text('وضع التحديد السريع'),
          selected: _selectionModeActive,
          onSelected: (v) => setState(() => _quickSelectMode = v),
        ),
        TextButton(
          onPressed: () {
            final rows =
                _applyExtraFilters(productsAsync.valueOrNull ?? const []);
            setState(() {
              for (final row in rows) {
                _selectedProductsMap['${row['id']}'] =
                    Map<String, dynamic>.from(row);
              }
              _quickSelectMode = true;
            });
          },
          child: const Text('تحديد الكل المعروض'),
        ),
        TextButton(
          onPressed: selectedCount == 0
              ? null
              : () => setState(() {
                    _selectedProductsMap.clear();
                    _quickSelectMode = false;
                  }),
          child: const Text('إلغاء التحديد'),
        ),
        if (selectedCount > 0)
          Text(
            'محدد: $selectedCount',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              color: palette.accent,
            ),
          ),
      ],
    );

    // Promo names for each card, built once per render.
    final promoByBarcode = <String, List<String>>{};
    for (final program in promoProgramsAsync.valueOrNull ??
        const <PromoProgramFilterOption>[]) {
      for (final code in program.barcodes) {
        (promoByBarcode[code] ??= <String>[]).add(
          program.description.trim().isEmpty
              ? program.label
              : program.description.trim(),
        );
      }
    }

    final sourceAsync = selectedProgramIds.isEmpty
        ? productsAsync
        : ref.watch(adminPromoFilteredProductsProvider);
    final visibleProducts = sourceAsync.valueOrNull == null
        ? null
        : _applyExtraFilters(sourceAsync.valueOrNull!);

    Widget productCard(List<Map<String, dynamic>> products, int index) {
      final p = products[index];
      final product = _asProduct(p);
      final isActive = product.isActive;
      final selected = _selectedProductsMap.containsKey(product.id);
      final barcode = (product.barcode?.trim().isNotEmpty == true)
          ? product.barcode!.trim()
          : product.id.substring(0, product.id.length.clamp(0, 6));
      final imageUrl = product.hasValidImageUrl ? product.imageUrl : null;
      void openCard() => showProductImageViewer(
            context,
            product,
            imageUrl: imageUrl,
            showAdminMetrics: true,
          );

      final promos =
          promoByBarcode[(product.barcode ?? '').trim()] ?? const <String>[];
      final promoLabel = promos.isNotEmpty
          ? promos.first + (promos.length > 1 ? ' (+${promos.length - 1})' : '')
          : (product.hasActiveOffer ? 'عرض نشط' : 'خارج برامج العروض');
      final promoBadge = Tooltip(
        message: promos.isEmpty ? promoLabel : promos.join('\n'),
        child: Text(
          promoLabel,
          key: Key('admin-product-promo-${product.id}'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: isMobile ? TextAlign.start : TextAlign.center,
          style: TextStyle(
            fontSize: 11,
            color: promos.isNotEmpty || product.hasActiveOffer
                ? palette.accent
                : palette.muted,
            fontWeight: FontWeight.w600,
          ),
        ),
      );

      Future<void> toggleActive() async {
        final scaffold = ScaffoldMessenger.of(context);
        try {
          await Supabase.instance.client
              .from('products')
              .update({'is_active': !isActive}).eq('id', product.id);
          if (mounted) _refreshProducts();
        } catch (e) {
          scaffold.showSnackBar(SnackBar(
              content: Text(l10n.adminUpdateErrorOccurred),
              backgroundColor: Colors.red));
        }
      }

      Widget copyButton(String kind, String tooltip, VoidCallback onPressed,
              Color color) =>
          IconButton(
            key: Key('admin-product-copy-$kind-${product.id}'),
            tooltip: tooltip,
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 28, height: 28),
            onPressed: onPressed,
            icon: Icon(Icons.copy, size: 16, color: color),
          );

      final image = DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: palette.border),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Padding(
                padding: EdgeInsets.all(isMobile ? 3 : 6),
                child: DraggableProductImage(
                  imageUrl: imageUrl,
                  fit: BoxFit.contain,
                  iconSize: isMobile ? 32 : 40,
                  padding: EdgeInsets.zero,
                  onTap: _selectionModeActive
                      ? () => _toggleSelected(p)
                      : openCard,
                ),
              ),
              PositionedDirectional(
                top: 0,
                end: 0,
                child: SizedBox(
                  width: isMobile ? 32 : 36,
                  height: isMobile ? 32 : 36,
                  child: Checkbox(
                    key: Key('admin-product-select-${product.id}'),
                    value: selected,
                    visualDensity: VisualDensity.compact,
                    onChanged: (_) => _toggleSelected(p),
                  ),
                ),
              ),
              if (_selectionModeActive)
                PositionedDirectional(
                  top: isMobile ? null : 2,
                  bottom: isMobile ? 38 : null,
                  start: 2,
                  child: IconButton(
                    key: Key('admin-product-open-card-${product.id}'),
                    tooltip: 'كارتة الصنف',
                    visualDensity: VisualDensity.compact,
                    constraints:
                        const BoxConstraints.tightFor(width: 30, height: 30),
                    padding: EdgeInsets.zero,
                    style: IconButton.styleFrom(
                      backgroundColor: Colors.white.withValues(alpha: 0.92),
                    ),
                    onPressed: openCard,
                    icon: Icon(
                      Icons.open_in_new_rounded,
                      size: 18,
                      color: palette.accent,
                    ),
                  ),
                ),
              PositionedDirectional(
                bottom: isMobile ? 4 : 6,
                start: isMobile ? 4 : 6,
                child: AdminProductCameraButton(
                  key: Key('admin-product-camera-${product.id}'),
                  size: isMobile ? 30 : 32,
                  onPressed: () => showAdminProductImagePicker(
                    context,
                    product: product,
                    onUploaded: (url) {
                      setState(() => _imageOverrides[product.id] = url);
                      _refreshProducts();
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      );

      final activeToggle = InkWell(
        key: Key('admin-product-active-${product.id}'),
        onTap: toggleActive,
        child: Container(
          height: isMobile ? 30 : 36,
          padding: isMobile
              ? const EdgeInsets.symmetric(horizontal: 10)
              : EdgeInsets.zero,
          decoration: BoxDecoration(
            color: isActive
                ? AppColors.success.withValues(alpha: 0.1)
                : palette.surface,
            borderRadius: isMobile
                ? BorderRadius.circular(999)
                : const BorderRadius.only(
                    bottomLeft: Radius.circular(12),
                    bottomRight: Radius.circular(12)),
          ),
          alignment: Alignment.center,
          child: Text(
            isActive ? l10n.inStock : l10n.outOfStock,
            style: TextStyle(
              color: isActive ? AppColors.success : palette.muted,
              fontWeight: FontWeight.bold,
              fontSize: isMobile ? 12 : 13,
            ),
          ),
        ),
      );

      final offerDates = TextButton(
        key: Key('admin-product-offer-dates-${product.id}'),
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          minimumSize: const Size(0, 28),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        ),
        onPressed: () => _editOfferValidity(product),
        child: Text(
          'مدة سريان العرض',
          style: TextStyle(fontSize: isMobile ? 11 : 13),
        ),
      );

      final nameRow = Row(
        children: [
          Expanded(
            child: Text(
              product.name,
              maxLines: isMobile ? 2 : 1,
              overflow: TextOverflow.ellipsis,
              textAlign: isMobile ? TextAlign.start : TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
          copyButton('name', l10n.adminCopyProductName,
              () => _copyName(product.name), palette.accent),
        ],
      );
      final barcodeRow = Row(
        mainAxisAlignment:
            isMobile ? MainAxisAlignment.start : MainAxisAlignment.center,
        children: [
          Flexible(
            child: Text(
              l10n.adminBarcodeValue(barcode),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: palette.muted),
            ),
          ),
          copyButton('barcode', l10n.adminCopyBarcode,
              () => _copyBarcode(barcode), palette.muted),
        ],
      );

      return Material(
        key: Key('admin-product-card-${product.id}'),
        color: palette.card,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: _selectionModeActive ? () => _toggleSelected(p) : openCard,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected ? palette.accent : palette.border,
                width: selected ? 2 : 1,
              ),
            ),
            child: isMobile
                ? Padding(
                    padding: const EdgeInsets.all(8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(width: 88, height: 120, child: image),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              nameRow,
                              barcodeRow,
                              const SizedBox(height: 2),
                              AdminProductMetrics(product: product),
                              const SizedBox(height: 6),
                              Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        promoBadge,
                                        offerDates,
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  activeToggle,
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  )
                : Column(
                    children: [
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                          child: image,
                        ),
                      ),
                      const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
                        child: Column(
                          children: [
                            nameRow,
                            const SizedBox(height: 2),
                            barcodeRow,
                            const SizedBox(height: 4),
                            AdminProductMetrics(
                                product: product, centered: true),
                            const SizedBox(height: 4),
                            promoBadge,
                            offerDates,
                          ],
                        ),
                      ),
                      activeToggle,
                    ],
                  ),
          ),
        ),
      );
    }

    final productsArea = sourceAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, stack) =>
          Center(child: Text(l10n.adminErrorOccurred('$err'))),
      data: (rawProducts) {
        final products = visibleProducts ?? _applyExtraFilters(rawProducts);
        if (products.isEmpty) {
          return LayoutBuilder(
            builder: (context, box) => SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: box.maxHeight),
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: scanned != null
                        ? Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'لم يتم العثور على منتج بالباركود: $scanned',
                                key: const Key('admin-products-scan-empty'),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    fontSize: 16, color: palette.muted),
                              ),
                              const SizedBox(height: 10),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                alignment: WrapAlignment.center,
                                children: [
                                  FilledButton.icon(
                                    key: const Key('admin-products-scan-again'),
                                    onPressed: _scanProductBarcode,
                                    icon: const Icon(
                                        Icons.qr_code_scanner_rounded),
                                    label: const Text('مسح باركود آخر'),
                                  ),
                                  if (activeFilters > 0)
                                    ActionChip(
                                      label: const Text('عرض كل الأقسام'),
                                      onPressed: _clearProductFilters,
                                    ),
                                ],
                              ),
                            ],
                          )
                        : Text(
                            selectedProgramIds.isEmpty
                                ? l10n.adminNoProducts
                                : 'لا توجد أصناف في برامج الترويج المحددة',
                            textAlign: TextAlign.center,
                            style:
                                TextStyle(fontSize: 18, color: palette.muted)),
                  ),
                ),
              ),
            ),
          );
        }
        if (isMobile) {
          return ListView.separated(
            key: const Key('admin-products-list'),
            controller: _productsScroll,
            physics: const AlwaysScrollableScrollPhysics(),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.only(top: 4, bottom: 12),
            itemCount: products.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (context, index) => productCard(products, index),
          );
        }
        return GridView.builder(
          key: const Key('admin-products-grid'),
          controller: _productsScroll,
          physics: const AlwaysScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 240,
            mainAxisExtent: 400,
            crossAxisSpacing: 16,
            mainAxisSpacing: 16,
          ),
          itemCount: products.length,
          itemBuilder: (context, index) => productCard(products, index),
        );
      },
    );

    final toolsOpen = isMobile ? _mobileToolsOpen : _desktopToolsOpen;
    void toggleTools() {
      if (isMobile) FocusScope.of(context).unfocus();
      setState(() {
        if (isMobile) {
          _mobileToolsOpen = !_mobileToolsOpen;
        } else {
          _desktopToolsOpen = !_desktopToolsOpen;
        }
      });
    }

    final filterLabel = activeFilters > 0
        ? 'الفلاتر والأدوات ($activeFilters)'
        : 'الفلاتر والأدوات';
    final toggle = InkWell(
      key: const Key('admin-products-tools-toggle'),
      borderRadius: BorderRadius.circular(999),
      onTap: toggleTools,
      child: Container(
        height: isMobile ? 34 : 30,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color:
              toolsOpen ? palette.accent.withValues(alpha: 0.12) : palette.card,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: activeFilters > 0 ? palette.accent : palette.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.tune_rounded, size: 16, color: palette.accent),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                isMobile && toolsOpen ? '$filterLabel · إخفاء' : filterLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: palette.onSurface,
                ),
              ),
            ),
            const SizedBox(width: 4),
            AnimatedRotation(
              turns: toolsOpen ? 0.5 : 0,
              duration: const Duration(milliseconds: 180),
              child: Icon(Icons.keyboard_arrow_down_rounded,
                  size: 20, color: palette.onSurface),
            ),
          ],
        ),
      ),
    );

    final countText = sourceAsync.isLoading
        ? 'جاري التحميل…'
        : visibleProducts == null
            ? '— صنف'
            : '${NumberFormat.decimalPattern('en').format(visibleProducts.length)} صنف';
    final countReadout = Text(
      countText,
      key: const Key('admin-products-count'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: palette.muted,
      ),
    );

    final background =
        palette.isDark ? palette.background : const Color(0xFFF4F6F8);

    if (!isMobile) {
      return Container(
        color: background,
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(l10n.adminManageProducts,
                      style: const TextStyle(
                          fontSize: 24, fontWeight: FontWeight.w900)),
                ),
                if (promoAction != null) promoAction,
                const SizedBox(width: 8),
                magazineAction,
                if (shelfAction != null) ...[
                  const SizedBox(width: 8),
                  shelfAction,
                ],
              ],
            ),
            const SizedBox(height: 16),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              runSpacing: 6,
              children: [
                if (toolsOpen) ...statusChips,
                if (toolsOpen) const SizedBox(width: 8),
                SizedBox(width: 320, child: searchBar),
                toggle,
                countReadout,
              ],
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeInOut,
              alignment: Alignment.topCenter,
              child: toolsOpen
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 10),
                        filterControls,
                        const SizedBox(height: 10),
                        bulkControls,
                      ],
                    )
                  : const SizedBox(width: double.infinity),
            ),
            const SizedBox(height: 12),
            Expanded(child: productsArea),
          ],
        ),
      );
    }

    return Container(
      color: background,
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
      child: LayoutBuilder(
        builder: (context, box) {
          final screenHeight = MediaQuery.sizeOf(context).height;
          final available =
              box.maxHeight.isFinite ? box.maxHeight : screenHeight;
          // Leave room for the pinned search and at least some of the list,
          // including when the keyboard is open.
          final panelMax = math.max(
            0.0,
            math.min(screenHeight * 0.48 - 8, available - 158),
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              searchBar,
              const SizedBox(height: 6),
              SizedBox(
                height: 38,
                child: Row(
                  children: [
                    Flexible(
                        child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: toggle,
                    )),
                    if (selectedCount > 0) ...[
                      const SizedBox(width: 6),
                      Text(
                        'محدد: $selectedCount',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: palette.accent,
                        ),
                      ),
                    ],
                    const SizedBox(width: 8),
                    countReadout,
                  ],
                ),
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeInOut,
                alignment: Alignment.topCenter,
                child: toolsOpen
                    ? Container(
                        key: const Key('admin-products-tools-panel'),
                        margin: const EdgeInsets.only(top: 4, bottom: 4),
                        constraints: BoxConstraints(
                          maxHeight: math.max(0.0, panelMax),
                        ),
                        decoration: BoxDecoration(
                          color: palette.card,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: palette.border),
                        ),
                        child: Scrollbar(
                          controller: _toolsScroll,
                          thumbVisibility: true,
                          interactive: true,
                          child: SingleChildScrollView(
                            controller: _toolsScroll,
                            padding: const EdgeInsets.all(8),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    if (promoAction != null) promoAction,
                                    magazineAction,
                                    if (shelfAction != null) shelfAction,
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  spacing: 6,
                                  children: statusChips,
                                ),
                                const SizedBox(height: 2),
                                filterControls,
                                const SizedBox(height: 6),
                                bulkControls,
                              ],
                            ),
                          ),
                        ),
                      )
                    : const SizedBox(width: double.infinity),
              ),
              const SizedBox(height: 4),
              Expanded(child: productsArea),
            ],
          );
        },
      ),
    );
  }
}
