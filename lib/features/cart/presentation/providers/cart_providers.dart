import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../core/network/supabase_providers.dart';
import '../../../../core/providers/settings_providers.dart';
import '../../../home/data/models/product_model.dart';
import '../../../home/domain/entities/product.dart';
import '../../domain/entities/cart_item.dart';
import '../../domain/weight_options.dart';

const _cartPrefsKey = 'cart.items';

final cartProvider = NotifierProvider<CartNotifier, List<CartItem>>(
  CartNotifier.new,
);

/// Outcome of a cart change that may hit the stock cap.
enum CartChange {
  applied,

  /// Clamped / refused at [CartNotifier.maxQuantityFor].
  limitReached,

  /// Inactive or `stock_quantity <= 0`: nothing added.
  outOfStock,
}

/// Units of [product] a customer may hold in the cart: its live
/// `stock_quantity` (never above [WeightOptions.customerMaxQuantity]); 0 when
/// inactive / out of stock. Weight items are capped by the weight picker
/// instead, so only availability applies to them.
int maxCartQuantityFor(Product product) {
  if (!product.inStock) return 0;
  if (product.isWeightBased) return WeightOptions.customerMaxQuantity;
  return product.stockQuantity < WeightOptions.customerMaxQuantity
      ? product.stockQuantity
      : WeightOptions.customerMaxQuantity;
}

/// Same rule everywhere a `+` is drawn: whether one more unit / weight step
/// of [product] fits, given what the cart already holds for its id.
bool canIncrementInCart(Product product, CartItem? line) {
  if (!product.inStock) return false;
  final grams = line?.selectedWeightInGrams;
  if (grams != null) {
    return WeightOptions.next(grams,
            maxGramsLimit: WeightOptions.customerMaxGrams) !=
        grams;
  }
  return (line?.quantity ?? 0) < maxCartQuantityFor(product);
}

/// «المتاح في المخزون 3 قطعة فقط» — shown when a `+` is refused.
String stockLimitMessage(Product product) {
  final max = maxCartQuantityFor(product);
  if (max <= 0) return 'هذا المنتج غير متوفر حالياً';
  return 'المتاح في المخزون $max ${product.displayUnit} فقط';
}

/// This product's cart line (or null) — rebuilds only when that line changes.
final cartLineProvider = Provider.family<CartItem?, String>((ref, productId) {
  return ref.watch(cartProvider.select(
    (items) => items.where((item) => item.product.id == productId).firstOrNull,
  ));
});

/// Re-reads `stock_quantity` / `is_active` for the saved cart lines (their
/// rows were stored when added, possibly days ago). Watched by the cart
/// screen; offline / errors keep the stored values.
final cartLiveStockProvider = FutureProvider.autoDispose<void>((ref) async {
  final ids = {for (final item in ref.read(cartProvider)) item.product.id};
  if (ids.isEmpty) return;
  try {
    final rows = await ref
        .read(supabaseClientProvider)
        .from('products')
        .select('id, stock_quantity, is_active')
        .inFilter('id', ids.toList());
    final live = <String, ({int stock, bool isActive})>{};
    for (final row in rows) {
      final stock = switch (row['stock_quantity']) {
        final num value => value.floor(),
        final String value => double.tryParse(value.trim())?.floor() ?? 0,
        _ => 0,
      };
      live[row['id'].toString()] =
          (stock: stock, isActive: row['is_active'] != false);
    }
    ref.read(cartProvider.notifier).applyLiveStock(live);
  } catch (e) {
    debugPrint('Cart stock refresh failed: $e');
  }
});

final cartItemCountProvider = Provider<int>((ref) {
  return ref.watch(cartProvider).fold(0, (sum, item) => sum + item.quantity);
});

final cartTotalProvider = Provider<double>((ref) {
  return ref.watch(cartProvider).fold(0, (sum, item) => sum + item.total);
});

class CartNotifier extends Notifier<List<CartItem>> {
  @override
  List<CartItem> build() {
    // Persist on every mutation (add / update / remove / clear).
    listenSelf((_, next) => _persist(next));
    return _load();
  }

  SharedPreferences? get _prefs => ref.read(sharedPreferencesProvider);

  List<CartItem> _load() {
    final raw = _prefs?.getString(_cartPrefsKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final item in decoded)
          if (item is Map)
            if (_cartItemFromJson(Map<String, dynamic>.from(item))
                case final cartItem?)
              cartItem,
      ];
    } catch (e, st) {
      debugPrint('Failed to restore cart: $e\n$st');
      return const [];
    }
  }

  Future<void> _persist(List<CartItem> items) async {
    final prefs = _prefs;
    if (prefs == null) return;
    try {
      await prefs.setString(
        _cartPrefsKey,
        jsonEncode([for (final item in items) _cartItemToJson(item)]),
      );
    } catch (e, st) {
      debugPrint('Failed to persist cart: $e\n$st');
    }
  }

  CartItem? _line(String productId) =>
      state.where((item) => item.product.id == productId).firstOrNull;

  /// Weight-based products step up to the next weight instead of adding a
  /// whole kilo; prefer [setWeight] with the weight the user picked.
  ///
  /// Capped at [maxCartQuantityFor] against the total already in the cart
  /// for this id, whichever section [product] came from. [product] is the
  /// caller's (fresher) row, so its stock also refreshes the cart line.
  CartChange add(Product product) {
    final existing = _line(product.id);
    if (product.isWeightBased) {
      final grams = existing?.selectedWeightInGrams;
      return setWeight(
        product,
        grams == null
            ? WeightOptions.defaultGrams
            : WeightOptions.next(
                grams,
                maxGramsLimit: WeightOptions.customerMaxGrams,
              ),
      );
    }
    if (!product.inStock) return CartChange.outOfStock;
    if (existing == null) {
      state = [...state, CartItem(product: product, quantity: 1)];
      return CartChange.applied;
    }
    _refreshProduct(product);
    return updateQuantity(product.id, existing.quantity + 1);
  }

  /// Swaps the stored row of [product]'s line for [product] (live stock /
  /// price), keeping quantity, weight and notes.
  void _refreshProduct(Product product) {
    final existing = _line(product.id);
    if (existing == null || identical(existing.product, product)) return;
    state = [
      for (final item in state)
        item.product.id == product.id
            ? CartItem(
                product: product,
                quantity: item.quantity,
                selectedWeightInGrams: item.selectedWeightInGrams,
                notes: item.notes,
              )
            : item,
    ];
  }

  /// Live `stock_quantity` / `is_active` per id from the server: lines keep
  /// their quantity (the cart never silently drops units), but `+` is then
  /// judged against the new stock.
  void applyLiveStock(Map<String, ({int stock, bool isActive})> live) {
    var changed = false;
    final next = <CartItem>[];
    for (final item in state) {
      final row = live[item.product.id];
      if (row == null ||
          (row.stock == item.product.stockQuantity &&
              row.isActive == item.product.isActive)) {
        next.add(item);
        continue;
      }
      changed = true;
      next.add(CartItem(
        product: _withStock(item.product, row.stock, row.isActive),
        quantity: item.quantity,
        selectedWeightInGrams: item.selectedWeightInGrams,
        notes: item.notes,
      ));
    }
    if (changed) state = next;
  }

  static Product _withStock(Product p, int stock, bool isActive) => Product(
        id: p.id,
        name: p.name,
        price: p.price,
        imageUrl: p.imageUrl,
        unit: p.unit,
        description: p.description,
        categoryId: p.categoryId,
        category: p.category,
        subCategory: p.subCategory,
        stockQuantity: stock,
        barcode: p.barcode,
        discountPrice: p.discountPrice,
        offerStartDate: p.offerStartDate,
        offerEndDate: p.offerEndDate,
        isActive: isActive,
        createdAt: p.createdAt,
        pieces: p.pieces,
        posItemEan: p.posItemEan,
        lastCost: p.lastCost,
        isWeightBased: p.isWeightBased,
      );

  void remove(String productId) {
    state = [
      for (final item in state)
        if (item.product.id != productId) item,
    ];
  }

  /// A quantity of zero or less removes the item. Increases stop at
  /// [maxCartQuantityFor] of the line's product; decreases always apply,
  /// even while the line sits above a stock that has since dropped.
  CartChange updateQuantity(String productId, int quantity) {
    if (quantity <= 0) {
      remove(productId);
      return CartChange.applied;
    }
    final existing = _line(productId);
    if (existing == null) return CartChange.applied;
    var next = quantity.clamp(1, WeightOptions.customerMaxQuantity);
    var result = CartChange.applied;
    if (next > existing.quantity) {
      final max = maxCartQuantityFor(existing.product);
      if (max <= 0) return CartChange.outOfStock;
      final ceiling = max > existing.quantity ? max : existing.quantity;
      if (next > ceiling) {
        next = ceiling;
        result = CartChange.limitReached;
      }
    }
    if (next == existing.quantity) {
      return result == CartChange.applied ? result : CartChange.limitReached;
    }
    state = [
      for (final item in state)
        item.product.id == productId ? item.copyWith(quantity: next) : item,
    ];
    return result;
  }

  /// Adds or replaces a weight-based item; zero grams or less removes it.
  /// Out-of-stock products can only go down.
  CartChange setWeight(Product product, int grams, {String? notes}) {
    if (grams <= 0) {
      remove(product.id);
      return CartChange.applied;
    }
    final currentGrams = _line(product.id)?.selectedWeightInGrams;
    if (!product.inStock && (currentGrams == null || grams > currentGrams)) {
      return CartChange.outOfStock;
    }
    if (grams > WeightOptions.customerMaxGrams) {
      grams = WeightOptions.customerMaxGrams;
    }
    String? existingNotes;
    for (final existing in state) {
      if (existing.product.id == product.id) {
        existingNotes = existing.notes;
        break;
      }
    }
    final item = CartItem(
      product: product,
      quantity: 1,
      selectedWeightInGrams: grams,
      notes: notes ?? existingNotes,
    );
    final exists = state.any((existing) => existing.product.id == product.id);
    state = exists
        ? [
            for (final existing in state)
              existing.product.id == product.id ? item : existing,
          ]
        : [...state, item];
    return CartChange.applied;
  }

  void setItemNotes(String productId, String? notes) {
    final trimmed = notes?.trim();
    state = [
      for (final item in state)
        item.product.id == productId
            ? item.copyWith(
                notes: trimmed,
                clearNotes: trimmed == null || trimmed.isEmpty,
              )
            : item,
    ];
  }

  void clear() => state = const [];
}

Map<String, dynamic> _cartItemToJson(CartItem item) => {
      'product': ProductModel.toJson(item.product),
      'quantity': item.quantity,
      'selected_weight_in_grams': item.selectedWeightInGrams,
      if (item.trimmedNotes != null) 'notes': item.trimmedNotes,
    };

CartItem? _cartItemFromJson(Map<String, dynamic> json) {
  final productRaw = json['product'];
  if (productRaw is! Map) return null;
  final product = ProductModel.fromJson(Map<String, dynamic>.from(productRaw));
  if (product.id.isEmpty) return null;
  final quantity = switch (json['quantity']) {
    final int value => value,
    final num value => value.round(),
    final String value => int.tryParse(value.trim()),
    _ => null,
  };
  if (quantity == null || quantity <= 0) return null;
  final grams = switch (json['selected_weight_in_grams']) {
    final int value => value,
    final num value => value.round(),
    final String value => int.tryParse(value.trim()),
    _ => null,
  };
  final notesRaw = json['notes']?.toString().trim();
  return CartItem(
    product: product,
    quantity: product.isWeightBased ? 1 : quantity,
    selectedWeightInGrams: product.isWeightBased
        ? (grams == null || grams <= 0 ? WeightOptions.defaultGrams : grams)
        : grams,
    notes: (notesRaw == null || notesRaw.isEmpty) ? null : notesRaw,
  );
}
