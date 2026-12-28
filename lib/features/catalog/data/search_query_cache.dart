import '../../home/domain/entities/product.dart';
import '../../../core/utils/arabic_search_helper.dart';

/// In-memory LRU of recent customer searches. A backspace or repeat query
/// returns the previous page without another network round-trip.
class SearchQueryCache {
  SearchQueryCache({
    this.maxEntries = 60,
    this.ttl = const Duration(minutes: 3),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  static final SearchQueryCache shared = SearchQueryCache();

  final int maxEntries;
  final Duration ttl;
  final DateTime Function() _clock;
  final _entries = <String, _SearchCacheEntry>{};

  static String keyFor(
    String query, {
    required int limit,
    required int offset,
    required bool includeProductsWithoutImage,
  }) {
    return [
      ArabicSearchHelper.normalize(query),
      limit,
      offset,
      includeProductsWithoutImage,
    ].join('|');
  }

  List<Product>? get(String key) {
    final entry = _entries.remove(key);
    if (entry == null) return null;
    if (_clock().difference(entry.storedAt) > ttl) return null;
    _entries[key] = entry;
    return entry.products;
  }

  void put(String key, List<Product> products) {
    _entries.remove(key);
    _entries[key] = _SearchCacheEntry(
      List<Product>.unmodifiable(products),
      _clock(),
    );
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }

  void clear() => _entries.clear();
}

class _SearchCacheEntry {
  const _SearchCacheEntry(this.products, this.storedAt);

  final List<Product> products;
  final DateTime storedAt;
}
