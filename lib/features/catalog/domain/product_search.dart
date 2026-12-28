import '../../../core/utils/arabic_search_helper.dart';
import '../../../core/utils/keyboard_layout_converter.dart';
import '../../home/domain/entities/product.dart';

abstract final class ProductSearch {
  static String normalize(String text) => ArabicSearchHelper.normalize(text);

  static bool matchesBarcode(Product product, String query) {
    final barcode = product.barcode;
    final needle = normalize(query);
    return barcode != null && needle.isNotEmpty && normalize(barcode) == needle;
  }

  static bool matches(Product product, String query) =>
      matchesWithLayout(query, (q) => _matches(product, q));

  static bool _matches(Product product, String query) {
    final needle = normalize(query);
    if (needle.isEmpty) return false;
    if (matchesBarcode(product, needle)) return true;
    final haystack = [
      product.name,
      product.category ?? '',
      product.subCategory ?? '',
    ].join(' ');
    return ArabicSearchHelper.matchesText(haystack, query);
  }

  static List<Product> filter(Iterable<Product> products, String query) {
    final byBarcode = <String, Product>{};
    final byName = <String, Product>{};
    for (final product in products) {
      if (matchesBarcode(product, query)) {
        byBarcode[product.id] = product;
      } else if (matches(product, query)) {
        byName[product.id] = product;
      }
    }
    return [...byBarcode.values, ...byName.values];
  }
}
