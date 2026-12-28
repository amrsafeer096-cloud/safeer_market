import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/network/postgrest_helpers.dart';
import '../../../../core/utils/arabic_search_helper.dart';
import '../../../../core/utils/keyboard_layout_converter.dart';
import '../../domain/product_search.dart';
import '../../../home/data/models/product_model.dart';
import '../../../home/domain/entities/product.dart';
import '../../domain/entities/category_page.dart';
import '../../domain/main_categories.dart';
import '../../domain/repositories/catalog_repository.dart';
import '../../domain/similar_products_query.dart';
import '../search_query_cache.dart';

class SupabaseCatalogRepository implements CatalogRepository {
  SupabaseCatalogRepository(
    this._client, {
    this.includeProductsWithoutImage = false,
  });

  final SupabaseClient _client;

  /// False for customers: category pages, search and similar products then
  /// leave out products with no photo. [fetchProductById] never does.
  final bool includeProductsWithoutImage;

  PostgrestFilterBuilder<List<Map<String, dynamic>>> _products() => _client
      .from('products')
      .select()
      .withImageUnless(includeProductsWithoutImage);

  // ----------------------------------------------------
  // Reverting to the exact safe version that handles duplicates
  // and includes unit in the unique key without breaking dependencies
  // ----------------------------------------------------
  List<Product> _removeDuplicates(List<Product> products) {
    final uniqueMap = <String, Product>{};
    for (final product in products) {
      final nameKey = '${product.name.trim().toLowerCase()}_${product.unit}';

      if (!uniqueMap.containsKey(nameKey)) {
        uniqueMap[nameKey] = product;
      } else {
        if (uniqueMap[nameKey]!.imageUrl == null && product.imageUrl != null) {
          uniqueMap[nameKey] = product;
        }
      }
    }
    return uniqueMap.values.toList();
  }

  @override
  Future<CategoryPage> fetchCategoryProducts({
    required List<String> categories,
    required int offset,
    required int limit,
  }) async {
    final spellings = MainCategories.querySpellingsFor(categories);

    final fetchLimit = limit + 25;

    final response = await _products()
        .inFilter('category', spellings)
        .inStock()
        .order('name')
        .order('id')
        .range(offset, offset + fetchLimit - 1)
        .count(CountOption.exact);

    final rawProducts = response.data.map(ProductModel.fromJson).toList();
    final uniqueProducts = _removeDuplicates(rawProducts);

    return CategoryPage(
      products: uniqueProducts.take(limit).toList(),
      total: response.count,
    );
  }

  @override
  Future<List<Product>> searchProducts(
    String query, {
    int limit = 20,
    int offset = 0,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return [];

    final cacheKey = SearchQueryCache.keyFor(
      trimmed,
      limit: limit,
      offset: offset,
      includeProductsWithoutImage: includeProductsWithoutImage,
    );
    final cached = SearchQueryCache.shared.get(cacheKey);
    if (cached != null) {
      if (kDebugMode) {
        debugPrint(
          '[SmartSearch] "$trimmed" -> ${cached.length} results in 0ms (cached: true)',
        );
      }
      return cached;
    }

    final started = DateTime.now();
    try {
      final merged = <String, Product>{};
      final pages = await Future.wait([
        for (final variant in keyboardLayoutVariants(trimmed))
          _client.rpc(
            'search_products_smart',
            params: {
              'p_query': variant,
              'p_limit': limit,
              'p_offset': offset,
              'p_only_active': true,
            },
          ),
      ]);
      for (final rows in pages) {
        if (rows is! List) continue;
        for (final row in rows) {
          if (row is! Map) continue;
          final product =
              ProductModel.fromJson(Map<String, dynamic>.from(row));
          merged.putIfAbsent(product.id, () => product);
        }
      }
      final visible = [
        for (final product in merged.values)
          if (includeProductsWithoutImage || product.hasValidImageUrl) product,
      ];
      final results = _removeDuplicates(visible);
      SearchQueryCache.shared.put(cacheKey, results);
      if (kDebugMode) {
        debugPrint(
          '[SmartSearch] "$trimmed" -> ${results.length} results in '
          '${DateTime.now().difference(started).inMilliseconds}ms (cached: false)',
        );
      }
      return results;
    } on PostgrestException {
      // RPC missing or failing: keep customer search working with ilike.
    }

    final fallback = await _fallbackSearch(trimmed, limit: limit, offset: offset);
    SearchQueryCache.shared.put(cacheKey, fallback);
    if (kDebugMode) {
      debugPrint(
        '[SmartSearch] "$trimmed" -> ${fallback.length} results in '
        '${DateTime.now().difference(started).inMilliseconds}ms (cached: false)',
      );
    }
    return fallback;
  }

  /// Used until `search_products_smart` is deployed. Expands synonyms and
  /// the other keyboard layout, then ranks locally.
  Future<List<Product>> _fallbackSearch(
    String query, {
    required int limit,
    required int offset,
  }) async {
    final escaped = query
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
    final needles = <String>{
      escaped,
      ...ArabicSearchHelper.expandedQueries(query),
    }.where((needle) => needle.trim().isNotEmpty).take(8);

    final requests = <Future<List<Map<String, dynamic>>>>[
      _products().inStock().ilike('barcode', escaped).limit(limit),
    ];
    for (final needle in needles) {
      final safe = needle
          .replaceAll(r'\', r'\\')
          .replaceAll('%', r'\%')
          .replaceAll('_', r'\_');
      requests.add(
        _products().inStock().ilike('name', '%$safe%').order('name').limit(limit),
      );
    }
    final pages = await Future.wait(requests);
    final raw = [for (final page in pages) ...page];
    final products = _removeDuplicates(raw.map(ProductModel.fromJson).toList());
    final ranked = ProductSearch.filter(products, query);
    final page = ranked.isEmpty ? products : ranked;
    if (offset <= 0) return page.take(limit).toList();
    return page.skip(offset).take(limit).toList();
  }

  /// Barcode lookup that may return OOS rows — used only to show
  /// «غير متوفر» after an in-stock search misses. Never listed in grids.
  Future<Product?> lookupBarcodeAnyStock(String barcode) async {
    final escaped = barcode
        .trim()
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
    if (escaped.isEmpty) return null;
    final row = await _client
        .from('products')
        .select()
        .ilike('barcode', escaped)
        .limit(1)
        .maybeSingle();
    if (row == null) return null;
    return ProductModel.fromJson(row);
  }

  @override
  Future<Product?> fetchProductById(String id) async {
    final response =
        await _client.from('products').select().eq('id', id).maybeSingle();

    if (response == null) return null;
    return ProductModel.fromJson(response);
  }

  @override
  Future<List<Product>> fetchSimilarProducts({
    required SimilarProductsQuery query,
    required int limit,
  }) async {
    // Over-fetch so dedupe can drop same-name rows and still fill [limit].
    final fetchLimit = limit * 3;
    final found = <String, Product>{};

    void keep(List<Map<String, dynamic>> rows) {
      for (final product
          in _removeDuplicates(rows.map(ProductModel.fromJson).toList())) {
        if (product.id == query.productId) continue;
        found.putIfAbsent(product.id, () => product);
      }
    }

    PostgrestFilterBuilder<List<Map<String, dynamic>>> inStockOthers() =>
        _products().neq('id', query.productId).inStock();

    // 1. Same sub-category within the same category: the closest match.
    if (query.categoryId case final categoryId?
        when query.subCategory != null) {
      keep(await inStockOthers()
          .eq('category_id', categoryId)
          .eq('sub_category', query.subCategory!)
          .order('name')
          .limit(fetchLimit));
    }

    // 2. Same category, by `category_id` or else by the `category` group.
    if (found.length < limit) {
      final categoryId = query.categoryId;
      final group = query.category;
      final byCategory = categoryId != null
          ? inStockOthers().eq('category_id', categoryId)
          : group != null
              ? inStockOthers().inFilter('category', [group, '$group '])
              : null;
      if (byCategory != null) {
        keep(await byCategory.order('name').limit(fetchLimit));
      }
    }

    // 3. Same leading word of the name: same brand or kind, ranked by how
    //    many leading words they share with the product.
    if (found.length < limit) {
      if (leadingWord(query.name) case final word?) {
        final escaped = word
            .replaceAll(r'\', r'\\')
            .replaceAll('%', r'\%')
            .replaceAll('_', r'\_');
        final rows = await inStockOthers()
            .ilike('name', '$escaped%')
            .order('name')
            .limit(fetchLimit);
        final byName =
            _removeDuplicates(rows.map(ProductModel.fromJson).toList())
              ..sort((a, b) => sharedLeadingWords(query.name, b.name)
                  .compareTo(sharedLeadingWords(query.name, a.name)));
        for (final product in byName) {
          if (product.id == query.productId) continue;
          found.putIfAbsent(product.id, () => product);
        }
      }
    }

    return found.values.take(limit).toList();
  }
}
