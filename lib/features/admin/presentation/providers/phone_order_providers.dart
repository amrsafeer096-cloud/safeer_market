import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../../core/network/supabase_providers.dart';
import '../../../../core/notifications/order_push_dispatcher.dart';
import '../../../catalog/domain/main_categories.dart';
import '../../../cart/domain/weight_options.dart';
import '../../../home/domain/entities/product.dart';
import '../../data/products_local_cache.dart';
import '../../data/repositories/supabase_phone_orders_repository.dart';
import '../../domain/phone_order.dart';
import '../../domain/product_search_filter.dart';
import '../../domain/repositories/phone_orders_repository.dart';
import 'system_admin_providers.dart';

/// Shared local product catalog for «تلقي الطلبات» (instant search).
final productsLocalCacheProvider = Provider<ProductsLocalCache>((ref) {
  final cache = ProductsLocalCache(ref.watch(supabaseClientProvider));
  ref.onDispose(() {});
  return cache;
});

/// Keeps the cache warm: load on first watch, refresh every 15 minutes.
final productsLocalCacheKeeperProvider = Provider<void>((ref) {
  final cache = ref.watch(productsLocalCacheProvider);
  unawaited(cache.ensureLoaded());
  final timer = Timer.periodic(ProductsLocalCache.refreshInterval, (_) {
    unawaited(cache.ensureLoaded(forceRefresh: true));
  });
  ref.onDispose(timer.cancel);
});

final phoneOrdersRepositoryProvider = Provider<PhoneOrdersRepository>((ref) {
  final repo = SupabasePhoneOrdersRepository(ref.watch(supabaseClientProvider));
  repo.productsCache = ref.watch(productsLocalCacheProvider);
  // Start background keep-alive whenever phone orders are used.
  ref.watch(productsLocalCacheKeeperProvider);
  return repo;
});

/// Bumped by the dashboard Esc handler so the product search popup dismisses.
final phoneOrderDismissSearchProvider = StateProvider<int>((ref) => 0);

/// Whether the تلقي الطلبات product-search popup is open (for Esc stepping).
final phoneOrderSearchOpenProvider = StateProvider<bool>((ref) => false);

/// Callers matching what was typed in «ابحث برقم الهاتف أو اسم العميل».
final phoneOrderCustomersProvider = FutureProvider.autoDispose
    .family<List<PhoneOrderCustomer>, String>((ref, query) {
  return ref.watch(phoneOrdersRepositoryProvider).searchCustomers(query);
});

typedef PhoneOrderProductQuery = ({
  String text,
  MainCategory? category,
  ProductSearchFilterMode filter,
  bool offersOnly,
});

final phoneOrderProductsProvider = FutureProvider.autoDispose
    .family<List<Product>, PhoneOrderProductQuery>((ref, query) async {
  final cache = ref.watch(productsLocalCacheProvider);
  // Prefer local snapshot; ensureLoaded is a no-op when already warm.
  if (!cache.isReady) {
    try {
      await cache.ensureLoaded();
    } catch (error) {
      debugPrint('products cache warm failed, falling back to network: $error');
    }
  }
  return ref.watch(phoneOrdersRepositoryProvider).searchProducts(
        query.text,
        category: query.category,
        filter: query.filter,
        offersOnly: query.offersOnly,
      );
});

/// Delivery zones of a city, for the new-customer address form.
final phoneOrderAreasProvider = FutureProvider.autoDispose
    .family<List<PhoneOrderArea>, String?>((ref, city) {
  return ref.watch(phoneOrdersRepositoryProvider).fetchAreas(city: city);
});

/// The governorates and their cities offered in the address form.
class ZoneGeo {
  const ZoneGeo(this.citiesByGovernorate);

  /// Cairo only, until zones are added in «إدارة النظام ← المناطق».
  static const fallback = ZoneGeo({
    'القاهرة': ['مدينة نصر', 'مصر الجديدة', 'التجمع الخامس'],
  });

  final Map<String, List<String>> citiesByGovernorate;

  List<String> get governorates => citiesByGovernorate.keys.toList();

  List<String> citiesOf(String? governorate) =>
      citiesByGovernorate[governorate] ?? const [];
}

/// Governorate → city lists from the active delivery zones (`areas`), so
/// the address dropdowns follow «المناطق».
final phoneOrderGeoProvider = FutureProvider.autoDispose<ZoneGeo>((ref) async {
  final zones = await ref.watch(systemAdminServiceProvider).zones();
  final map = <String, List<String>>{};
  for (final zone in zones.where((z) => z.isActive)) {
    final cities = map.putIfAbsent(zone.governorate, () => []);
    if (!cities.contains(zone.city)) cities.add(zone.city);
  }
  return map.isEmpty ? ZoneGeo.fallback : ZoneGeo(map);
});

/// Picks the InstaPay transfer screenshot (overridden in tests).
final phoneOrderReceiptPickerProvider =
    Provider<Future<PaymentReceiptImage?> Function()>((ref) {
  return () async {
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      imageQuality: 85,
      maxWidth: 2000,
    );
    if (picked == null) return null;
    final bytes = await picked.readAsBytes();
    if (bytes.isEmpty) return null;
    final name = picked.name.trim().isEmpty
        ? 'instapay_receipt.jpg'
        : picked.name.trim();
    final lower = name.toLowerCase();
    final contentType = switch (null) {
      _ when lower.endsWith('.png') => 'image/png',
      _ when lower.endsWith('.webp') => 'image/webp',
      _ when lower.endsWith('.gif') => 'image/gif',
      _ when lower.endsWith('.heic') => 'image/heic',
      _ => 'image/jpeg',
    };
    return PaymentReceiptImage(
      bytes: bytes,
      fileName: name,
      contentType: contentType,
    );
  };
});

final phoneOrderControllerProvider =
    NotifierProvider<PhoneOrderController, PhoneOrderState>(
  PhoneOrderController.new,
);

/// One Reception «تراجع» step: the draft [draftId] (and the staged `+`
/// cache) exactly as it was before [label].
class PhoneOrderUndoEntry {
  const PhoneOrderUndoEntry({
    required this.draftId,
    required this.label,
    required this.snapshot,
    required this.staged,
    required this.at,
  });

  final int draftId;
  final String label;
  final PhoneOrderState snapshot;

  /// Opaque copy of the search popup's `+` cache (owned by the widget).
  final Object? staged;
  final DateTime at;
}

/// Undo history of every open draft, oldest first.
final phoneOrderUndoProvider =
    StateProvider<List<PhoneOrderUndoEntry>>((ref) => const []);

/// The newest «تراجع» step of the active draft (drives the top-bar button).
final phoneOrderLastUndoProvider = Provider<PhoneOrderUndoEntry?>((ref) {
  final draftId = ref.watch(
    phoneOrderControllerProvider.select((state) => state.id),
  );
  final entries = ref.watch(phoneOrderUndoProvider);
  return entries.where((e) => e.draftId == draftId).lastOrNull;
});

/// The order placed last from this screen, while «تراجع عن آخر طلب» may
/// still pull it back into the cart.
class PhoneOrderLastSubmitted {
  const PhoneOrderLastSubmitted({
    required this.orderId,
    required this.code,
    required this.submittedAt,
    required this.snapshot,
  });

  final String orderId;

  /// Short number shown to staff («#XXXX»).
  final String code;
  final DateTime submittedAt;

  /// The draft exactly as submitted (caller, lines, fee, payment).
  final PhoneOrderState snapshot;
}

final phoneOrderLastSubmittedProvider =
    StateProvider<PhoneOrderLastSubmitted?>((ref) => null);

/// Past purchases for the locked-in caller (keyed by [PhoneOrderCustomer.key]).
final phoneOrderCustomerHistoryProvider = FutureProvider.autoDispose
    .family<CustomerPurchaseHistory, String>((ref, customerKey) async {
  final customer = ref.watch(
    phoneOrderControllerProvider.select((state) => state.customer),
  );
  if (customer == null || customer.key != customerKey) {
    return const CustomerPurchaseHistory.empty();
  }
  return ref.watch(phoneOrdersRepositoryProvider).fetchCustomerHistory(customer);
});

/// Past order headers for the left «الطلبات السابقة» tab.
final phoneOrderCustomerPastOrdersProvider = FutureProvider.autoDispose
    .family<List<CustomerPastOrderSummary>, String>((ref, customerKey) async {
  final customer = ref.watch(
    phoneOrderControllerProvider.select((state) => state.customer),
  );
  if (customer == null || customer.key != customerKey) {
    return const [];
  }
  return ref
      .watch(phoneOrdersRepositoryProvider)
      .fetchCustomerPastOrders(customer);
});

/// The order being taken over the phone: the caller, their cart and the
/// delivery fee. Kept while staff switch between orders on the dashboard.
class PhoneOrderController extends Notifier<PhoneOrderState> {
  @override
  PhoneOrderState build() => const PhoneOrderState();

  // ---------------------------------------------------------------- undo

  /// «تراجع» steps kept per draft.
  static const undoLimit = 25;

  /// Repeated edits of one field (typing a fee / note) within this window
  /// collapse into one step.
  static const _coalesceWindow = Duration(milliseconds: 1500);

  /// Set by the order builder: copies / restores its staged `+` cache so
  /// «تراجع» covers it too. Null while no builder is on screen.
  Object? Function()? captureStaged;
  void Function(Object? staged)? restoreStaged;

  int _recordDepth = 0;

  /// Runs [mutate] as one «تراجع» step named [label]. Nested calls (e.g.
  /// [add] → [setQuantity]) belong to the outermost step.
  void runRecorded(String label, void Function() mutate, {bool coalesce = false}) {
    if (_recordDepth > 0 || state.isReadOnly) {
      mutate();
      return;
    }
    final before = state;
    final staged = captureStaged?.call();
    _recordDepth++;
    try {
      mutate();
    } finally {
      _recordDepth--;
    }
    if (identical(state, before)) return;
    _pushUndo(label, before, staged, coalesce: coalesce);
  }

  /// Records [label] right before a change the controller does not see
  /// (the builder's `+` cache).
  void recordUndo(String label) {
    if (_recordDepth > 0 || state.isReadOnly || state.submitting) return;
    _pushUndo(label, state, captureStaged?.call());
  }

  void _pushUndo(
    String label,
    PhoneOrderState before,
    Object? staged, {
    bool coalesce = false,
  }) {
    final notifier = ref.read(phoneOrderUndoProvider.notifier);
    final entries = notifier.state;
    final now = DateTime.now();
    final last = entries.where((e) => e.draftId == before.id).lastOrNull;
    if (coalesce &&
        last != null &&
        last.label == label &&
        now.difference(last.at) < _coalesceWindow) {
      // Keep the snapshot from before the first keystroke.
      notifier.state = [
        for (final e in entries)
          identical(e, last)
              ? PhoneOrderUndoEntry(
                  draftId: e.draftId,
                  label: e.label,
                  snapshot: e.snapshot,
                  staged: e.staged,
                  at: now,
                )
              : e,
      ];
      return;
    }
    final next = [
      ...entries,
      PhoneOrderUndoEntry(
        draftId: before.id,
        label: label,
        snapshot: before.copyWith(parked: const [], submitting: false),
        staged: staged,
        at: now,
      ),
    ];
    final mine = next.where((e) => e.draftId == before.id).toList();
    if (mine.length > undoLimit) next.remove(mine.first);
    notifier.state = next;
  }

  void _dropUndo(int draftId) {
    final notifier = ref.read(phoneOrderUndoProvider.notifier);
    if (!notifier.state.any((e) => e.draftId == draftId)) return;
    notifier.state = [
      for (final e in notifier.state)
        if (e.draftId != draftId) e,
    ];
  }

  /// Steps the active draft back one «تراجع»; returns the undone step's
  /// label, or null when there is nothing to undo.
  String? undo() {
    if (state.isReadOnly || state.submitting) return null;
    final notifier = ref.read(phoneOrderUndoProvider.notifier);
    final entries = notifier.state;
    final index = entries.lastIndexWhere((e) => e.draftId == state.id);
    if (index < 0) return null;
    final entry = entries[index];
    notifier.state = [...entries]..removeAt(index);
    state = entry.snapshot.copyWith(
      id: state.id,
      nextId: state.nextId,
      parked: state.parked,
      submitting: false,
    );
    restoreStaged?.call(entry.staged);
    return entry.label;
  }

  /// Opens [submitted] (a placed order pulled back by «تراجع عن آخر طلب»)
  /// for editing. A non-blank active draft is parked first.
  void reopenSubmitted(PhoneOrderState submitted) {
    if (state.submitting) return;
    final reopened = submitted.copyWith(
      submitting: false,
      isReadOnly: false,
      clearSource: true,
      parked: const [],
    );
    if (state.isBlank) {
      state = reopened.copyWith(
        id: state.id,
        nextId: state.nextId,
        parked: state.parked,
      );
      return;
    }
    final parked = [...state.parked, state.copyWith(parked: const [])];
    state = reopened.copyWith(
      id: state.nextId,
      nextId: state.nextId + 1,
      parked: parked,
    );
  }

  // ------------------------------------------------------------ customer

  /// Attach [customer] to the active draft. Cart lines stay intact so the
  /// taker can swap / re-attach callers without re-building the basket.
  void selectCustomer(PhoneOrderCustomer customer) {
    if (state.isReadOnly) return;
    final previous = state.customer;
    final label = previous == null
        ? 'اختيار العميل'
        : previous.key == customer.key
            ? 'تعديل بيانات العميل'
            : 'تغيير العميل';
    runRecorded(label, () => state = state.copyWith(customer: customer));
  }

  /// Detach the caller only («إزالة العميل» / «تغيير العميل»). Cart, fees,
  /// payment and receipt stay as they are.
  void detachCustomer() {
    if (state.isReadOnly || state.customer == null) return;
    runRecorded(
      'إزالة العميل',
      () => state = state.copyWith(
        clearCustomer: true,
        isSupplemental: false,
      ),
    );
  }

  /// [selectCustomer], then the delivery fee of the customer's zone (from
  /// `delivery_zones`, matched by its Fujitsu id, else by name) when it has
  /// one. The fee stays editable afterwards.
  Future<void> selectCustomerWithZoneFee(PhoneOrderCustomer customer) async {
    selectCustomer(customer);
    final zoneId = customer.fujitsuZoneId?.trim();
    final zone = customer.zone?.trim();
    final hasId = zoneId != null && zoneId.isNotEmpty;
    if (!hasId && (zone == null || zone.isEmpty)) return;
    try {
      final areas = await ref.read(phoneOrdersRepositoryProvider).fetchAreas();
      final matches = hasId
          ? areas.where((area) => area.fujitsuZoneId == zoneId)
          : areas.where((area) => area.name == zone);
      final fee = matches.map((area) => area.deliveryFee).firstOrNull;
      // The caller may have changed while the zones were loading. Part of
      // the customer's «تراجع» step (its snapshot holds the old fee).
      if (fee != null &&
          state.customer?.key == customer.key &&
          !state.isReadOnly &&
          fee != state.deliveryFee) {
        state = state.copyWith(deliveryFee: fee < 0 ? 0 : fee);
      }
    } catch (_) {
      // Zones are optional; keep the current fee.
    }
  }

  /// Empties the active order (parked orders stay).
  void clear() => runRecorded(
        'تفريغ الطلب',
        () => state = PhoneOrderState(
          id: state.id,
          nextId: state.nextId,
          parked: state.parked,
        ),
      );

  // ------------------------------------------------------ open orders

  /// Parks the active order (caller, cart, fee, payment and receipt) and
  /// opens a blank one. Nothing to park when the active order is blank.
  void parkAndNew() {
    if (state.isBlank || state.submitting) return;
    final parked = [...state.parked, state.copyWith(parked: const [])];
    state = PhoneOrderState(
      id: state.nextId,
      nextId: state.nextId + 1,
      parked: parked,
    );
  }

  /// Makes the parked order [id] the active one; the order being left is
  /// parked (a blank one is dropped).
  void switchTo(int id) {
    if (id == state.id || state.submitting) return;
    final target = state.parked.where((o) => o.id == id).firstOrNull;
    if (target == null) return;
    final others = [
      for (final order in state.parked)
        if (order.id != id) order,
    ];
    final leaving = state.copyWith(parked: const []);
    state = target.copyWith(
      parked: leaving.isBlank ? others : [...others, leaving],
      nextId: state.nextId,
    );
  }

  /// Opens each of [details] as a local read-only tab and focuses the first.
  /// Parks the current editable draft when it isn't blank. Never touches
  /// Supabase / Fujitsu — tabs are UI-only snapshots.
  void openReadOnlyTodayOrders({
    required PhoneOrderCustomer customer,
    required List<CustomerPastOrderDetail> details,
  }) {
    if (details.isEmpty || state.submitting) return;
    var nextId = state.nextId;
    var parked = [
      for (final order in state.parked)
        if (!(order.isReadOnly &&
            details.any((d) => d.summary.orderId == order.sourceOrderId)))
          order,
    ];
    if (!state.isBlank) {
      final leaving = state.copyWith(parked: const []);
      final replacingSame = leaving.isReadOnly &&
          details.any((d) => d.summary.orderId == leaving.sourceOrderId);
      if (!replacingSame) {
        parked = [...parked, leaving];
      }
    }
    final tabs = <PhoneOrderState>[
      for (final detail in details)
        _readOnlyFromDetail(
          customer: customer,
          detail: detail,
          id: nextId++,
        ),
    ];
    final first = tabs.first;
    state = first.copyWith(
      parked: [...parked, ...tabs.skip(1)],
      nextId: nextId,
    );
  }

  /// Removes a read-only tab from the switcher only (never deletes the remote
  /// order). Editable drafts are unchanged.
  void dismissReadOnlyTab(int id) {
    if (state.submitting) return;
    if (state.id == id) {
      if (!state.isReadOnly) return;
      _closeActive();
      return;
    }
    final target = state.parked.where((o) => o.id == id).firstOrNull;
    if (target == null || !target.isReadOnly) return;
    state = state.copyWith(
      parked: [
        for (final order in state.parked)
          if (order.id != id) order,
      ],
    );
  }

  /// Throws the active order away (cart, caller, fee and payment). The most
  /// recently parked order, if any, becomes the active one.
  ///
  /// For read-only tabs this only closes the local view — it never deletes
  /// the real order in Supabase / Fujitsu.
  void cancelCurrent() {
    if (state.submitting) return;
    _closeActive();
  }

  void _closeActive() {
    _dropUndo(state.id);
    final parked = state.parked;
    if (parked.isEmpty) {
      state = PhoneOrderState(id: state.nextId, nextId: state.nextId + 1);
      return;
    }
    state = parked.last.copyWith(
      parked: parked.sublist(0, parked.length - 1),
      nextId: state.nextId,
    );
  }

  static PhoneOrderPayment _paymentFromStored(String? raw) {
    return switch ((raw ?? '').toLowerCase().trim()) {
      'visa_on_delivery' || 'card' || 'visa' =>
        PhoneOrderPayment.visaOnDelivery,
      'instapay' => PhoneOrderPayment.instaPay,
      _ => PhoneOrderPayment.cash,
    };
  }

  static PhoneOrderState _readOnlyFromDetail({
    required PhoneOrderCustomer customer,
    required CustomerPastOrderDetail detail,
    required int id,
  }) {
    final address = detail.addressDetails?.trim();
    return PhoneOrderState(
      customer: customer.copyWith(
        address: (address != null && address.isNotEmpty)
            ? address
            : customer.address,
      ),
      lines: List.of(detail.lines),
      deliveryFee: detail.summary.deliveryFee,
      paymentMethod: _paymentFromStored(detail.summary.paymentMethod),
      isReadOnly: true,
      sourceOrderId: detail.summary.orderId,
      sourceOrderNumber: detail.summary.displayNumber,
      sourceOrderCreatedAt: detail.summary.createdAt,
      sourceOrderStatus: detail.summary.status,
      sourceAdminNote: detail.adminNote,
      sourcePrepCompletedAt: detail.summary.prepCompletedAt,
      id: id,
    );
  }

  /// Replaces a read-only tab's snapshot after a live edit save.
  void refreshReadOnlyFromDetail(CustomerPastOrderDetail detail) {
    final orderId = detail.summary.orderId;
    PhoneOrderState apply(PhoneOrderState order) {
      if (!order.isReadOnly || order.sourceOrderId != orderId) return order;
      final customer = order.customer ??
          PhoneOrderCustomer(
            source: PhoneOrderCustomerSource.pos,
            fullName: detail.summary.customerName,
            phone: detail.summary.customerPhone,
            address: detail.addressDetails,
          );
      return _readOnlyFromDetail(
        customer: customer,
        detail: detail,
        id: order.id,
      );
    }

    if (state.isReadOnly && state.sourceOrderId == orderId) {
      state = apply(state).copyWith(
        parked: [for (final o in state.parked) apply(o)],
        nextId: state.nextId,
      );
      return;
    }
    state = state.copyWith(
      parked: [for (final o in state.parked) apply(o)],
    );
  }

  // ------------------------------------------------------------ payment

  /// Switching away from InstaPay drops the receipt image.
  void setPayment(PhoneOrderPayment method) {
    if (state.isReadOnly || state.paymentMethod == method) return;
    runRecorded(
      'تغيير طريقة الدفع',
      () => state = state.copyWith(
        paymentMethod: method,
        clearReceipt: !method.needsReceipt,
      ),
    );
  }

  void setReceipt(PaymentReceiptImage? receipt) {
    if (state.isReadOnly) return;
    runRecorded(
      receipt == null ? 'حذف صورة التحويل' : 'إرفاق صورة التحويل',
      () => state = receipt == null
          ? state.copyWith(clearReceipt: true)
          : state.copyWith(receipt: receipt),
    );
  }

  /// Unit products only. Weight-based products go through [setWeight].
  void add(Product product) {
    if (state.isReadOnly) return;
    runRecorded('إضافة ${product.name}', () {
      if (product.isWeightBased) {
        final grams = state.weightOf(product.id) ?? 0;
        setWeight(
          product,
          WeightOptions.nextAdmin(
            grams,
            maxGramsLimit: WeightOptions.adminMaxGrams,
          ),
        );
        return;
      }
      setQuantity(product, state.quantityOf(product.id) + 1);
    });
  }

  /// Adds exactly [quantity] more of a unit product (bulk add).
  void addQuantity(Product product, int quantity, {String? notes}) {
    if (state.isReadOnly) return;
    if (quantity < 1) return;
    runRecorded(
      'إضافة ${product.name}',
      () => setQuantity(
        product,
        state.quantityOf(product.id) + quantity,
        notes: notes,
      ),
    );
  }

  void remove(Product product) {
    if (state.isReadOnly) return;
    runRecorded('تقليل ${product.name}', () {
      if (product.isWeightBased) {
        final grams = state.weightOf(product.id);
        if (grams == null) return;
        setWeight(product, WeightOptions.previousAdmin(grams));
        return;
      }
      setQuantity(product, state.quantityOf(product.id) - 1);
    });
  }

  String _lineLabel(Product product, {required bool removing}) {
    if (removing) return 'حذف ${product.name}';
    return state.lineOf(product.id) == null
        ? 'إضافة ${product.name}'
        : 'تعديل ${product.name}';
  }

  void setQuantity(Product product, int quantity, {String? notes}) {
    if (state.isReadOnly) return;
    final clamped = quantity.clamp(0, PhoneOrderState.maxQuantity);
    runRecorded(_lineLabel(product, removing: clamped == 0), () {
      final lines = [...state.lines];
      final index = lines.indexWhere((line) => line.product.id == product.id);
      final existingNotes = index >= 0 ? lines[index].notes : null;
      if (clamped == 0) {
        if (index < 0) return;
        lines.removeAt(index);
      } else if (index >= 0) {
        lines[index] = PhoneOrderLine(
          product: product,
          quantity: clamped,
          notes: notes ?? existingNotes,
        );
      } else {
        lines.add(PhoneOrderLine(
          product: product,
          quantity: clamped,
          notes: notes,
        ));
      }
      state = state.copyWith(lines: lines);
    });
  }

  /// Sets or clears a weight-based line. [grams] ≤ 0 removes it.
  void setWeight(Product product, int grams, {String? notes}) {
    if (state.isReadOnly) return;
    runRecorded(_lineLabel(product, removing: grams <= 0), () {
      final lines = [...state.lines];
      final index = lines.indexWhere((line) => line.product.id == product.id);
      final existingNotes = index >= 0 ? lines[index].notes : null;
      if (grams <= 0) {
        if (index < 0) return;
        lines.removeAt(index);
      } else if (index >= 0) {
        lines[index] = PhoneOrderLine(
          product: product,
          quantity: 1,
          weightInGrams: grams,
          notes: notes ?? existingNotes,
        );
      } else {
        lines.add(PhoneOrderLine(
          product: product,
          quantity: 1,
          weightInGrams: grams,
          notes: notes,
        ));
      }
      state = state.copyWith(lines: lines);
    });
  }

  void setLineNotes(Product product, String? notes) {
    if (state.isReadOnly) return;
    final index =
        state.lines.indexWhere((line) => line.product.id == product.id);
    if (index < 0) return;
    final trimmed = notes?.trim();
    final next = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    if (state.lines[index].notes == next) return;
    runRecorded(
      'ملاحظة ${product.name}',
      coalesce: true,
      () {
        final lines = [...state.lines];
        lines[index] = lines[index].withNotes(next);
        state = state.copyWith(lines: lines);
      },
    );
  }

  void setDeliveryFee(double fee) {
    if (state.isReadOnly) return;
    final next = fee < 0 ? 0.0 : fee;
    if (next == state.deliveryFee) return;
    runRecorded(
      'تغيير رسوم التوصيل',
      coalesce: true,
      () => state = state.copyWith(deliveryFee: next),
    );
  }

  /// Marks / clears a same-day «طلب ملحق» (does not change the fee by itself).
  void setSupplemental(bool value) {
    if (state.isReadOnly || state.isSupplemental == value) return;
    runRecorded(
      value ? 'تحديد طلب ملحق' : 'إلغاء طلب ملحق',
      () => state = state.copyWith(isSupplemental: value),
    );
  }

  /// Replaces the cart (e.g. «إعادة آخر طلب بالكامل»).
  void replaceLines(List<PhoneOrderLine> lines) {
    if (state.isReadOnly) return;
    runRecorded(
      'إعادة آخر طلب',
      () => state = state.copyWith(lines: List.of(lines)),
    );
  }

  /// Sets the cart line to the caller's last amount for [product].
  void addFromHistory(
    Product product, {
    int? lastQuantity,
    int? lastWeightInGrams,
  }) {
    if (state.isReadOnly) return;
    runRecorded('إضافة ${product.name} من مشتريات العميل', () {
      if (product.isWeightBased ||
          (lastWeightInGrams != null && lastWeightInGrams > 0)) {
        final grams = (lastWeightInGrams != null && lastWeightInGrams > 0)
            ? lastWeightInGrams
            : WeightOptions.defaultGrams;
        setWeight(product, grams);
        return;
      }
      setQuantity(
        product,
        (lastQuantity ?? 1).clamp(1, PhoneOrderState.maxQuantity),
      );
    });
  }

  /// Synchronously locks the confirm button before any await (double-tap guard).
  bool beginSubmitLock() {
    if (state.isReadOnly || state.customer == null || state.submitting) {
      return false;
    }
    if (state.lines.isEmpty) return false;
    state = state.copyWith(submitting: true);
    return true;
  }

  void releaseSubmitLock() {
    if (state.submitting) {
      state = state.copyWith(submitting: false);
    }
  }

  /// Places the order and starts over; returns the new order's id.
  ///
  /// Pass [alreadyLocked] when [beginSubmitLock] was called first (confirm UI).
  Future<String> submit({
    bool alreadyLocked = false,
    String? clientRequestId,
  }) async {
    final customer = state.customer;
    if (state.isReadOnly || customer == null) {
      throw StateError('Nothing to submit');
    }
    if (!alreadyLocked) {
      if (!state.canSubmit) throw StateError('Nothing to submit');
      state = state.copyWith(submitting: true);
    }
    final requestId = clientRequestId ?? _newClientRequestId();
    final submitted = state.copyWith(parked: const [], submitting: false);
    try {
      final orderId = await ref.read(phoneOrdersRepositoryProvider).placeOrder(
            customer: customer,
            lines: state.lines,
            deliveryFee: state.deliveryFee,
            paymentMethod: state.paymentMethod,
            receipt: state.receipt,
            isSupplemental: state.isSupplemental,
            clientRequestId: requestId,
          );
      unawaited(
        ref.read(orderPushDispatcherProvider).notifyOrderCreated(orderId),
      );
      ref.read(phoneOrderLastSubmittedProvider.notifier).state =
          PhoneOrderLastSubmitted(
        orderId: orderId,
        code: phoneOrderShortCode(orderId),
        submittedAt: DateTime.now(),
        snapshot: submitted,
      );
      _closeActive();
      return orderId;
    } catch (_) {
      state = state.copyWith(submitting: false);
      rethrow;
    }
  }
}

/// The short «#XXXX» staff see for a new order (first 6 id characters).
String phoneOrderShortCode(String orderId) =>
    orderId.length >= 6 ? orderId.substring(0, 6) : orderId;

String _newClientRequestId() {
  final r = Random.secure();
  final bytes = List<int>.generate(16, (_) => r.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final h = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-'
      '${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
}
