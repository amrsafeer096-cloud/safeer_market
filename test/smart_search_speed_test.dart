import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/catalog/data/search_query_cache.dart';
import 'package:safeer_market/features/home/domain/entities/product.dart';
import 'package:safeer_market/features/search/domain/search_request_gate.dart';

void main() {
  const milk = Product(id: 'm1', name: 'لبن جهينة', price: 40);

  test('LRU cache hit returns immediately without re-querying', () async {
    final cache = SearchQueryCache(maxEntries: 60);
    var calls = 0;

    Future<List<Product>> load(String query) async {
      final key = SearchQueryCache.keyFor(
        query,
        limit: 20,
        offset: 0,
        includeProductsWithoutImage: false,
      );
      final cached = cache.get(key);
      if (cached != null) return cached;
      calls += 1;
      cache.put(key, const [milk]);
      return const [milk];
    }

    expect(await load('بامية'), [milk]);
    expect(await load('باميه'), [milk]);
    expect(calls, 1);
  });

  test('stale older search responses are ignored', () {
    final gate = SearchRequestGate();
    final first = gate.begin();
    final second = gate.begin();
    expect(gate.isCurrent(first), isFalse);
    expect(gate.isCurrent(second), isTrue);
  });

  test('customer search list stays lazy and thumbnails decode small', () {
    final source = File(
      'lib/features/search/presentation/screens/search_screen.dart',
    ).readAsStringSync();
    expect(source.contains('shrinkWrap: true'), isFalse);
    expect(source.contains('memCacheWidth: 160'), isTrue);
    expect(source.contains('memCacheHeight: 160'), isTrue);
    expect(source.contains('BackdropFilter'), isFalse);
    expect(source.contains('static const pageSize = 20'), isTrue);
    expect(source.contains('ScrollCacheExtent.pixels(300)'), isTrue);
  });
}
