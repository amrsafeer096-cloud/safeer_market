import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/backend/hub_backend.dart';
import '../../catalog/domain/main_categories.dart';
import '../../home/data/models/product_model.dart';
import '../../home/domain/entities/product.dart';
import '../domain/product_search_filter.dart';

/// Local (browser / device) snapshot of `products` for instant phone-order search.
///
/// Persists via SharedPreferences (web → localStorage). Search is in-memory;
/// a silent background refresh keeps prices/stock fresh.
class ProductsLocalCache {
  ProductsLocalCache(this._client);

  static const _prefsKey = 'admin_products_cache_v2';
  static const _prefsAtKey = 'admin_products_cache_at_v1';
  static const refreshInterval = Duration(minutes: 15);
  static const _pageSize = 1000;
  static const _select =
      'id, barcode, name, price, discount_price, unit, category, '
      'category_id, stock_quantity, is_active, image_url, is_weight_based, '
      'pieces, pos_item_ean, last_cost';

  final SupabaseClient _client;

  List<Product> _products = const [];
  DateTime? _fetchedAt;
  var _loading = false;
  Future<void>? _inFlight;

  List<Product> get products => _products;
  DateTime? get fetchedAt => _fetchedAt;
  bool get isReady => _products.isNotEmpty;
  bool get isStale {
    final at = _fetchedAt;
    if (at == null || _products.isEmpty) return true;
    return DateTime.now().difference(at) >= refreshInterval;
  }

  /// Load from disk (if any), then ensure a network snapshot when empty/stale.
  Future<void> ensureLoaded({bool forceRefresh = false}) {
    final existing = _inFlight;
    if (existing != null && !forceRefresh) return existing;
    final future = _ensureLoaded(forceRefresh: forceRefresh);
    _inFlight = future;
    return future.whenComplete(() {
      if (identical(_inFlight, future)) _inFlight = null;
    });
  }

  Future<void> _ensureLoaded({required bool forceRefresh}) async {
    if (_products.isEmpty) {
      await _readDisk();
    }
    if (!forceRefresh && _products.isNotEmpty && !isStale) return;
    await refresh();
  }

  Future<void> refresh() async {
    if (_loading) return;
    _loading = true;
    try {
      final rows = <Map<String, dynamic>>[];
      final hub = HubApi.instance;
      if (hub.usable) {
        try {
          rows.addAll(await hub.list(
            '/api/products/snapshot',
            timeout: const Duration(seconds: 30),
          ));
        } catch (error) {
          debugPrint('ProductsLocalCache hub snapshot failed: $error');
          rows.clear();
        }
      }
      var from = 0;
      final fromCloud = rows.isEmpty;
      while (fromCloud) {
        final page = await _client
            .from('products')
            .select(_select)
            .order('name')
            .range(from, from + _pageSize - 1);
        final list = List<Map<String, dynamic>>.from(page as List);
        rows.addAll(list);
        if (list.length < _pageSize) break;
        from += _pageSize;
        // Hard safety cap (~50k rows).
        if (from >= 50000) break;
      }
      _products = [
        for (final row in rows) ProductModel.fromJson(row),
      ];
      _fetchedAt = DateTime.now();
      await _writeDisk();
      debugPrint(
        'ProductsLocalCache: refreshed ${_products.length} products',
      );
    } catch (error, stack) {
      debugPrint('ProductsLocalCache refresh failed: $error\n$stack');
      // Keep last good snapshot (memory / disk) on network failure.
      if (_products.isEmpty) rethrow;
    } finally {
      _loading = false;
    }
  }

  /// Instant local search — no network.
  List<Product> search(
    String query, {
    MainCategory? category,
    ProductSearchFilterMode filter = ProductSearchFilterMode.inStock,
    bool offersOnly = false,
    double? exactPrice,
    int limit = 40,
  }) {
    final trimmed = query.trim();
    final words =
        trimmed.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final wantOffers =
        offersOnly || filter == ProductSearchFilterMode.offers;
    final barcodeOnly = RegExp(r'^\d{4,}$').hasMatch(trimmed);

    final out = <Product>[];
    for (final product in _products) {
      if (filter == ProductSearchFilterMode.inStock) {
        if (!product.isActive || product.stockQuantity <= 0) continue;
      } else if (filter == ProductSearchFilterMode.outOfStock) {
        if (product.stockQuantity > 0) continue;
      } else if (filter == ProductSearchFilterMode.offers) {
        if (!product.isActive) continue;
      }
      if (wantOffers && !product.hasActiveOffer) continue;
      if (exactPrice != null && (product.price - exactPrice).abs() >= 0.01) {
        continue;
      }
      if (category != null) {
        final cat = (product.category ?? '').trim();
        final ok = category.subCategories.any(
          (name) => cat == name || cat == '$name ',
        );
        if (!ok) continue;
      }
      if (words.isNotEmpty) {
        final name = product.name;
        final barcode = product.barcode ?? '';
        if (barcodeOnly) {
          if (!(barcode.startsWith(trimmed) ||
              arabicSearchContains(name, trimmed) ||
              arabicSearchContains(barcode, trimmed))) {
            continue;
          }
        } else {
          final match = words.every(
            (word) =>
                arabicSearchContains(name, word) ||
                arabicSearchContains(barcode, word),
          );
          if (!match) continue;
        }
      } else if (category == null && exactPrice == null) {
        continue;
      }
      out.add(product);
      if (out.length >= limit) break;
    }
    return out;
  }

  Future<void> _readDisk() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      final atMs = prefs.getInt(_prefsAtKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      _products = [
        for (final row in decoded)
          if (row is Map)
            ProductModel.fromJson(Map<String, dynamic>.from(row)),
      ];
      if (atMs != null) {
        _fetchedAt = DateTime.fromMillisecondsSinceEpoch(atMs);
      }
      debugPrint(
        'ProductsLocalCache: loaded ${_products.length} products from disk',
      );
    } catch (error) {
      debugPrint('ProductsLocalCache disk read failed: $error');
      _products = const [];
      _fetchedAt = null;
    }
  }

  Future<void> _writeDisk() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final payload = [
        for (final p in _products) ProductModel.toJson(p),
      ];
      await prefs.setString(_prefsKey, jsonEncode(payload));
      await prefs.setInt(
        _prefsAtKey,
        (_fetchedAt ?? DateTime.now()).millisecondsSinceEpoch,
      );
    } catch (error) {
      debugPrint('ProductsLocalCache disk write failed (quota?): $error');
    }
  }
}
