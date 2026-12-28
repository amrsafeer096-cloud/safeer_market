import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/core/utils/arabic_search_helper.dart';
import 'package:safeer_market/core/utils/keyboard_layout_converter.dart';
import 'package:safeer_market/features/catalog/domain/product_search.dart';
import 'package:safeer_market/features/home/domain/entities/product.dart';

void main() {
  test('teh marbuta and heh normalize to the same search text', () {
    expect(
      ArabicSearchHelper.normalize('بامية'),
      ArabicSearchHelper.normalize('باميه'),
    );
  });

  test('repeated letters collapse and digits stay intact', () {
    expect(
      ArabicSearchHelper.normalize('لافييل'),
      ArabicSearchHelper.normalize('لافيل'),
    );
    expect(ArabicSearchHelper.normalize('شيبسي 500'), contains('500'));
    expect(ArabicSearchHelper.normalize('مياه 1000'), contains('1000'));
  });

  test('طعمية expands to include فلافل', () {
    final expanded = ArabicSearchHelper.synonymsFor('طعمية')
        .map(ArabicSearchHelper.normalize)
        .toList();
    expect(expanded, contains(ArabicSearchHelper.normalize('فلافل')));
  });

  test('جبنة تركي expands to include جبنة رومي', () {
    final expanded = ArabicSearchHelper.expandedQueries('جبنة تركي')
        .map(ArabicSearchHelper.normalize)
        .toList();
    expect(expanded, contains(ArabicSearchHelper.normalize('جبنة رومي')));
  });

  test('chocolate spellings match the same product name', () {
    const product = Product(id: 'ch', name: 'شوكولاتة خام', price: 10);
    expect(ProductSearch.matches(product, 'شيكولاتة'), isTrue);
    expect(ProductSearch.matches(product, 'شوكولاتة'), isTrue);
    expect(ProductSearch.matches(product, 'شكولاته'), isTrue);
  });

  test('wrong keyboard layout converts back to Arabic', () {
    // Arabic (101): بامية is typed as fhldm. fhlhm types باماه.
    expect(keyboardLayoutAlternate('fhldm'), 'بامية');
    expect(
      ArabicSearchHelper.normalize(keyboardLayoutAlternate('fhldm')!),
      ArabicSearchHelper.normalize('باميه'),
    );
  });
}
