import 'package:flutter_test/flutter_test.dart';

import 'package:safeer_market/core/utils/weighted_item.dart';
import 'package:safeer_market/features/admin/data/promo_program_service.dart';
import 'package:safeer_market/features/admin/presentation/widgets/magazine_program_sources.dart';
import 'package:safeer_market/features/home/data/models/product_model.dart';
import 'package:safeer_market/features/home/domain/entities/product.dart';

const _pieceNames = [
  'جود فرانس صوص ثاوزند ايلند 500 جم',
  'فروزن فراولة 400 جم',
  'فراولة فروزن 400 جم',
  'بطاطس فروزن 1 كجم',
  'امتنان عسل نحل نوارة البرسيم الوزن المثالي 800 جم',
];

const _weightNames = [
  'سفير براميلي سادة وزن',
  'شيدر اصفر نيوزلاندي وزن',
  'قرنفل حب وزن',
  'جبنة رومي (وزن)',
  'زيتون اسود بالوزن',
  'لب سوبر بالوزن',
  'زيتون اخضر (وزن)',
  'وزن',
  'جبنة-وزن',
  'مكسرات سائب',
  'كواليتي ستريت شيكولاتة سايب',
];

void main() {
  group('isWeightedProductName', () {
    test('ignores وزن inside another word', () {
      for (final name in _pieceNames) {
        expect(isWeightedProductName(name), isFalse, reason: name);
      }
    });

    test('matches standalone weight words', () {
      for (final name in _weightNames) {
        expect(isWeightedProductName(name), isTrue, reason: name);
      }
    });
  });

  group('isWeightedItem', () {
    test('uses the POS unit and the in-store scale barcode', () {
      expect(isWeightedItem(name: 'جبنة', unit: 'كيلوجرام'), isTrue);
      expect(isWeightedItem(name: 'جبنة', unit: 'KG'), isTrue);
      expect(isWeightedItem(name: 'جبنة', unitCode: 2001), isTrue);
      expect(isWeightedItem(name: 'جبنة', barcode: '2300601000002'), isTrue);
      expect(isWeightedItem(name: 'شيدر', barcode: '2300664000001'), isTrue);
    });

    test('other in-store barcodes are not scale items', () {
      expect(isScaleBarcode('2392020029689'), isFalse);
      expect(isScaleBarcode('2012210000020'), isFalse);
      expect(isScaleBarcode('6224009463107'), isFalse);
    });

    test('packs are never weighted', () {
      expect(isWeightedItem(name: 'ارز وزن', pieces: 25), isFalse);
      expect(isWeightedItem(name: 'ارز وزن', unit: 'ك * 25'), isFalse);
    });
  });

  group('Product', () {
    test('thousand island sauce is a piece item', () {
      final product = ProductModel.fromJson({
        'id': '1',
        'name': 'جود فرانس صوص ثاوزند ايلند 500 جم',
        'price': 68,
        'barcode': '6224009463107',
        'unit': 'قطعة',
        'is_weight_based': false,
      });
      expect(product.isWeightBased, isFalse);
      expect(product.displayUnit, 'قطعة');

      final noUnit = ProductModel.fromJson({
        'id': '1',
        'name': 'جود فرانس صوص ثاوزند ايلند 500 جم',
        'price': 68,
      });
      expect(noUnit.unit, 'قطعة');
      expect(noUnit.isWeightBased, isFalse);
    });

    test('frozen items are piece items', () {
      for (final name in ['فروزن فراولة 400 جم', 'بطاطس فروزن 1 كجم']) {
        final product = Product(id: '2', name: name, price: 50);
        expect(product.isWeightBased, isFalse, reason: name);
      }
    });

    test('a false database flag is respected', () {
      final product = ProductModel.fromJson({
        'id': '3',
        'name': 'جبنة وزن',
        'price': 100,
        'unit': 'قطعة',
        'is_weight_based': false,
      });
      expect(product.isWeightBased, isFalse);
      expect(product.withoutImage().isWeightBased, isFalse);
      expect(
        ProductModel.fromJson(ProductModel.toJson(product)).isWeightBased,
        isFalse,
      );

      final noUnit = ProductModel.fromJson({
        'id': '3',
        'name': 'جبنة وزن',
        'price': 100,
        'is_weight_based': false,
      });
      expect(noUnit.isWeightBased, isFalse);
    });

    test('weighted items are priced per kilo', () {
      final synced = ProductModel.fromJson({
        'id': '4',
        'name': 'سفير براميلي سادة وزن',
        'price': 200,
        'barcode': '2300601000002',
        'unit': 'وزن',
        'is_weight_based': true,
      });
      expect(synced.isWeightBased, isTrue);
      expect(synced.displayUnit, 'كيلو');

      for (final name in _weightNames) {
        final product = ProductModel.fromJson({
          'id': '5',
          'name': name,
          'price': 100,
        });
        expect(product.isWeightBased, isTrue, reason: name);
        expect(product.displayUnit, 'كيلو', reason: name);
      }
    });

    test('magazine program lines use the same rule', () {
      Product line(String name, String barcode) => magazineProductFromLine(
            PromoProgramLine(
              barcode: barcode,
              name: name,
              retailPrice: 68,
              offerPrice: 60,
            ),
          );
      expect(
        line('جود فرانس صوص ثاوزند ايلند 500 جم', '6224009463107')
            .isWeightBased,
        isFalse,
      );
      expect(
          line('سفير براميلي سادة وزن', '2300601000002').isWeightBased, isTrue);
    });
  });
}
