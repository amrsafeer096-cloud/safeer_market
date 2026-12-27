import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:safeer_market/features/admin/presentation/widgets/magazine_shelf_mapper.dart';

final _png = base64Encode(Uint8List.fromList(const [
  137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 1,
  0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137, 0, 0, 0, 10, 73, 68, 65, 84,
  120, 156, 99, 0, 1, 0, 0, 5, 0, 1, 13, 10, 45, 180, 0, 0, 0, 0, 73, 69,
  78, 68, 174, 66, 96, 130,
]));

Map<String, dynamic> _state() => {
      'host': {
        'programPageOf': {'a': 1, 'b': 1, 'c': 2, 'gone': 2},
        'programPageNames': {'1': 'جاردينو', '2': 'كواليتي'},
      },
      'studio': {
        'page1Layout': 'fullCover',
        'orderedProductIds': ['a', 'b', 'c', 'gone'],
        'products': [
          {
            'id': 'a',
            'name': 'زيت جاردينو 1 لتر',
            'price': 40,
            'discountPrice': 30,
            'barcode': '6221001',
            'imageUrl': 'https://img/a.png',
          },
          {
            'id': 'b',
            'name': 'زيت جاردينو 2 لتر',
            'price': 70,
            'discountPrice': 55,
            'barcode': '6221002',
            'imageUrl': 'https://img/b.png',
          },
          {
            'id': 'c',
            'name': 'جبنة وزن',
            'price': 80,
            'discountPrice': 60,
            'barcode': '6222001',
            'imageUrl': 'https://img/c.png',
            'isWeightBased': true,
          },
          {
            'id': 'gone',
            'name': 'دي لينت',
            'price': 25,
            'discountPrice': 19,
            'barcode': '6223001',
            'imageUrl': 'https://img/gone.png',
          },
          {
            'id': 'manual_1',
            'name': 'صنف يدوي',
            'price': 18,
            'discountPrice': 12.5,
            'barcode': '',
          },
        ],
        'progPageOf': {'a': 1, 'b': 1, 'c': 2, 'gone': 2},
        'mergeGroups': [
          ['a', 'b'],
        ],
        'itemOverrides': {
          'a': {
            'displayName': 'زيت جاردينو عرض',
            'hiddenVariantIds': ['b'],
            'customImagesB64': [_png],
          },
          'c': {
            'weightDisplayUnit': 'g250',
            'baseOfferPrice': 60,
            'baseOriginalPrice': 80,
          },
          'manual_1': {
            'isManualItem': true,
            'weightText': '250 جم',
          },
        },
        'manualPages': {
          'manual_1': {'pageIndex': 2, 'programPage': 2},
        },
        'extraPages': [
          {'blank': true, 'label': 'بوستر جاهز (أسعار فقط)'},
        ],
        'brandPages': {
          '3': {'layout': 'fullBrand'},
        },
        'pageLayers': {
          '3': [
            {
              'id': 'stamp-1',
              'kind': 'price',
              'linkedProductId': 'gone',
              'price': 17.5,
              'oldPrice': 25,
              'transferredFromSource': true,
            },
          ],
        },
      },
    };

void main() {
  test('merged magazine cards stay one shelf label with visible photos', () {
    final labels = magazineShelfLabels(
      magazineShelfSourceFromState(_state()),
      keepMerged: true,
    );
    final merged = labels.where((l) => l.title == 'زيت جاردينو عرض').toList();
    expect(merged, hasLength(1));
    expect(merged.single.barcode, '6221001 (+1)');
    expect(merged.single.imageBytes, hasLength(1));
    expect(merged.single.imageUrls, isEmpty);
    expect(merged.single.offer, 30);

    final weighted = labels.singleWhere((l) => l.title == 'جبنة وزن');
    expect(weighted.offer, 15);
    expect(weighted.oldPrice, 20);
    expect(weighted.weightLabel, '250 جم');

    expect(labels.any((l) => l.title == 'صنف يدوي'), isTrue);
    final poster = labels.singleWhere((l) => l.title == 'دي لينت');
    expect(poster.offer, 17.5);
    expect(poster.oldPrice, 25);
    expect(poster.pageName, 'بوستر جاهز (أسعار فقط)');
    expect(labels.where((l) => l.barcode.startsWith('6223001')), hasLength(1));
  });

  test('splitting merged cards emits one label per item', () {
    final labels = magazineShelfLabels(
      magazineShelfSourceFromState(_state()),
      keepMerged: false,
    );
    expect(labels.where((l) => l.barcode == '6221001'), hasLength(1));
    expect(labels.where((l) => l.barcode == '6221002'), hasLength(1));
    expect(
      labels.singleWhere((l) => l.barcode == '6221002').imageUrls,
      ['https://img/b.png'],
    );
  });

  test('program magazines keep page names from the saved programs', () {
    final state = _state();
    final host = Map<String, dynamic>.from(state['host'] as Map);
    state['host'] = host;
    host.remove('programPageNames');
    host['programs'] = <Map<String, dynamic>>[
      {
        'id': 'g',
        'description': 'جاردينو',
        'pageCount': 1,
        'pageNames': {'1': 'جاردينو'},
        'lines': [
          {'barcode': '6221001', 'page_number': 1},
        ],
      },
      {
        'id': 'q',
        'description': 'كواليتي',
        'pageCount': 1,
        'pageNames': {'1': 'كواليتي'},
        'lines': [
          {'barcode': '6222001', 'page_number': 1},
        ],
      },
    ];
    final labels = magazineShelfLabels(
      magazineShelfSourceFromState(state),
      keepMerged: true,
    );
    expect(
      labels.singleWhere((l) => l.title == 'زيت جاردينو عرض').pageName,
      'جاردينو',
    );
    expect(
      labels.singleWhere((l) => l.title == 'جبنة وزن').pageName,
      'كواليتي',
    );
  });

  test('a photo removed with × stays off the merged shelf label', () {
    final state = _state();
    final overrides = (state['studio'] as Map)['itemOverrides'] as Map;
    (overrides['a'] as Map).remove('customImagesB64');
    final label = magazineShelfLabels(
      magazineShelfSourceFromState(state),
      keepMerged: true,
    ).singleWhere((l) => l.title == 'زيت جاردينو عرض');
    expect(label.imageUrls, ['https://img/a.png']);
    expect(label.imageUrls, isNot(contains('https://img/b.png')));
  });
}
