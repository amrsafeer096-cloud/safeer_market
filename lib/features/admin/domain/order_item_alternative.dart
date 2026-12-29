import '../../../core/utils/weighted_item.dart';

int? _qty(Object? value) => switch (value) {
      final num n => n.round(),
      final String t => num.tryParse(t)?.round(),
      _ => null,
    };

/// A pending / resolved «إرسال بدائل» row for one order line.
class OrderItemAlternative {
  const OrderItemAlternative({
    required this.id,
    required this.orderId,
    required this.originalOrderItemId,
    required this.suggestedProducts,
    required this.status,
    required this.createdAt,
    this.selectedProductId,
    this.createdByStaffId,
    this.originalProductName,
    this.availableOriginalQty = 0,
    this.proposedSubstituteQty,
  });

  final String id;
  final String orderId;
  final String originalOrderItemId;
  final List<AlternativeProduct> suggestedProducts;

  /// `pending` | `selected` | `rejected` | `removed`
  final String status;
  final String? selectedProductId;
  final String? createdByStaffId;
  final DateTime createdAt;
  final String? originalProductName;

  /// Original quantity kept (pieces or grams). 0 = full replacement.
  final int availableOriginalQty;
  final int? proposedSubstituteQty;

  bool get isPending => status == 'pending';
  bool get isPartial => availableOriginalQty > 0;

  int? proposedQtyFor(AlternativeProduct product) =>
      product.proposedQty ?? proposedSubstituteQty;

  factory OrderItemAlternative.fromRow(Map<String, dynamic> row) {
    final raw = row['suggested_products'];
    final products = <AlternativeProduct>[];
    int? embeddedAvailable;
    if (raw is List) {
      for (final entry in raw) {
        if (entry is Map) {
          embeddedAvailable ??= _qty(entry['available_original_qty']);
          products.add(
            AlternativeProduct.fromJson(Map<String, dynamic>.from(entry)),
          );
        }
      }
    }
    final available = _qty(row['available_original_qty']);
    return OrderItemAlternative(
      id: '${row['id']}',
      orderId: '${row['order_id']}',
      originalOrderItemId: '${row['original_order_item_id']}',
      suggestedProducts: products,
      status: '${row['status'] ?? 'pending'}',
      selectedProductId: row['selected_product_id']?.toString(),
      createdByStaffId: row['created_by_staff_id']?.toString(),
      createdAt: DateTime.tryParse('${row['created_at']}')?.toLocal() ??
          DateTime.now(),
      originalProductName: row['original_product_name']?.toString(),
      availableOriginalQty: (available != null && available > 0)
          ? available
          : (embeddedAvailable ?? 0),
      proposedSubstituteQty: _qty(row['proposed_substitute_qty']),
    );
  }
}

class AlternativeProduct {
  const AlternativeProduct({
    required this.productId,
    required this.name,
    required this.price,
    this.barcode,
    this.imageUrl,
    this.isWeight,
    this.proposedQty,
  });

  final String productId;
  final String name;
  final double price;
  final String? barcode;
  final String? imageUrl;

  /// Null on legacy rows that did not record it.
  final bool? isWeight;

  /// Proposed substitute quantity (pieces or grams).
  final int? proposedQty;

  bool get weighted =>
      isWeight ?? isWeightedItem(name: name, barcode: barcode);

  AlternativeProduct withQty(int qty) => AlternativeProduct(
        productId: productId,
        name: name,
        price: price,
        barcode: barcode,
        imageUrl: imageUrl,
        isWeight: weighted,
        proposedQty: qty,
      );

  Map<String, dynamic> toJson() => {
        'product_id': productId,
        'id': productId,
        'name': name,
        'price': price,
        if (barcode != null) 'barcode': barcode,
        if (imageUrl != null) 'image_url': imageUrl,
        if (isWeight != null) 'is_weight': isWeight,
        if (proposedQty != null) 'proposed_qty': proposedQty,
      };

  factory AlternativeProduct.fromJson(Map<String, dynamic> json) {
    final id = '${json['product_id'] ?? json['id'] ?? ''}';
    final price = switch (json['price']) {
      final num n => n.toDouble(),
      final String t => double.tryParse(t) ?? 0,
      _ => 0.0,
    };
    return AlternativeProduct(
      productId: id,
      name: '${json['name'] ?? ''}',
      price: price,
      barcode: json['barcode']?.toString(),
      imageUrl: json['image_url']?.toString() ?? json['imageUrl']?.toString(),
      isWeight: parseWeightFlag(json['is_weight']),
      proposedQty: _qty(json['proposed_qty']),
    );
  }

  factory AlternativeProduct.fromProductRow(Map<String, dynamic> row) {
    final image = row['image_url']?.toString().trim();
    final name = '${row['name'] ?? ''}';
    final barcode = row['barcode']?.toString();
    return AlternativeProduct(
      productId: '${row['id']}',
      name: name,
      price: switch (row['price']) {
        final num n => n.toDouble(),
        final String t => double.tryParse(t) ?? 0,
        _ => 0.0,
      },
      barcode: barcode,
      imageUrl: image == null || image.isEmpty ? null : image,
      isWeight: isWeightedItem(
        name: name,
        barcode: barcode,
        unit: row['unit']?.toString(),
        pieces: _qty(row['pieces']) ?? 1,
        flagged: parseWeightFlag(row['is_weight_based']),
      ),
    );
  }
}
