import '../order_item_quantity_label.dart';

class AdminOrder {
  const AdminOrder({
    required this.id,
    required this.createdAt,
    required this.totalAmount,
    required this.status,
    this.paymentMethod,
    this.paymentStatus,
    this.receiptUrl,
    this.customerName,
    this.customerPhone,
    this.addressDetails,
    this.deliveryFee = 0,
  });

  final String id;
  final DateTime createdAt;

  /// Grand total, including [deliveryFee].
  final double totalAmount;
  final double deliveryFee;
  final String? addressDetails;

  /// Raw `orders.status` value, kept as-is so unknown values still display.
  final String status;
  final String? paymentMethod;
  final String? paymentStatus;

  /// Public URL of an InstaPay transfer screenshot (`orders.receipt_url`).
  final String? receiptUrl;
  final String? customerName;
  final String? customerPhone;

  String get shortId => id.length > 6 ? id.substring(0, 6) : id;

  double get itemsTotal => totalAmount - deliveryFee;

  AdminOrder copyWith({String? status}) => AdminOrder(
        id: id,
        createdAt: createdAt,
        totalAmount: totalAmount,
        status: status ?? this.status,
        paymentMethod: paymentMethod,
        paymentStatus: paymentStatus,
        receiptUrl: receiptUrl,
        customerName: customerName,
        customerPhone: customerPhone,
        addressDetails: addressDetails,
        deliveryFee: deliveryFee,
      );
}

/// Who an order is for, from their `profiles` row.
class OrderCustomer {
  const OrderCustomer({this.fullName, this.phone});

  final String? fullName;
  final String? phone;
}

class AdminOrderItem {
  const AdminOrderItem({
    required this.id,
    required this.productName,
    required this.quantity,
    required this.price,
    this.productId,
    this.barcode,
    this.itemCode,
    this.imageUrl,
    this.unit,
    this.pieces = 1,
    this.listPrice,
    this.weightInGrams,
    this.notes,
    this.isWeightBased = false,
    this.stockQuantity,
    this.isPrepared = false,
    this.createdAt,
    this.category,
    this.subcategory,
  });

  /// `order_items.id`.
  final String id;
  final String? productId;
  final String productName;
  final String? barcode;

  /// Fujitsu `products.pos_item_ean` / ItemEan when available.
  final String? itemCode;
  final String? imageUrl;

  /// Product unit label from `products.unit` (قطعة / علبة / …).
  final String? unit;

  /// Pack size from `products.pieces` (1 = loose unit).
  final int pieces;
  final int quantity;

  /// Unit price at the time of the order (price of the chosen weight when
  /// [weightInGrams] is set).
  final double price;

  /// Shelf / list unit price from `products.price` (per piece or per kg).
  final double? listPrice;

  /// Grams for a weight-based line; null / ≤0 for unit products.
  final int? weightInGrams;
  final bool isWeightBased;

  /// Optional per-item instruction («ملاحظة للصنف»).
  final String? notes;

  /// Live `products.stock_quantity` at fetch time (prep screen).
  final num? stockQuantity;

  /// Preparer checked this line off (`order_items.is_prepared`).
  final bool isPrepared;

  /// `order_items.created_at`, used to keep a stable checklist order.
  final String? createdAt;

  /// Live `products.category` (الأقسام) at fetch time.
  final String? category;

  /// Live `products.subcategory` when the catalog stores one.
  final String? subcategory;

  AdminOrderItem copyWith({
    num? stockQuantity,
    String? category,
    String? subcategory,
  }) =>
      AdminOrderItem(
        id: id,
        productName: productName,
        quantity: quantity,
        price: price,
        productId: productId,
        barcode: barcode,
        itemCode: itemCode,
        imageUrl: imageUrl,
        unit: unit,
        pieces: pieces,
        listPrice: listPrice,
        weightInGrams: weightInGrams,
        notes: notes,
        isWeightBased: isWeightBased,
        stockQuantity: stockQuantity ?? this.stockQuantity,
        isPrepared: isPrepared,
        createdAt: createdAt,
        category: category ?? this.category,
        subcategory: subcategory ?? this.subcategory,
      );

  String? get trimmedNotes {
    final t = notes?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }

  /// True only when this line has a positive gram amount (never «0 جرام»).
  bool get isWeighted => weightInGrams != null && weightInGrams! > 0;

  double get total => price * quantity;

  /// Compact stock label for the preparer badge, e.g. `14` or `1.25`.
  String? get stockLabel {
    final stock = stockQuantity;
    if (stock == null) return null;
    if (stock == stock.roundToDouble()) return '${stock.round()}';
    var text = stock.toStringAsFixed(3);
    while (text.contains('.') && text.endsWith('0')) {
      text = text.substring(0, text.length - 1);
    }
    if (text.endsWith('.')) text = text.substring(0, text.length - 1);
    return text;
  }

  /// Out of stock, or less than the quantity / weight this line needs.
  bool get isStockShort {
    final stock = stockQuantity;
    if (stock == null) return false;
    if (stock <= 0) return true;
    if (isWeighted) {
      final neededKg = weightInGrams! / 1000.0;
      return stock + 1e-9 < neededKg;
    }
    return stock < quantity;
  }

  /// Badge / subtitle for preparers: weight label or «1 علبة 12 قطعة».
  String get quantityLabel => orderItemQuantityLabel(
        quantity: quantity,
        isWeightBased: isWeightBased || isWeighted,
        weightInGrams: weightInGrams,
        unit: unit,
        pieces: pieces,
      );

  /// True when shelf price is higher than the charged price (active offer).
  bool get hasOffer {
    final list = listPrice;
    if (list == null || list <= 0) return false;
    if (isWeighted) {
      final listLine = list * weightInGrams! / 1000.0;
      return listLine > price + 0.001;
    }
    return list > price + 0.001;
  }

  /// List amount to strike through next to [displaySoldPrice].
  double? get displayListPrice {
    if (!hasOffer || listPrice == null) return null;
    if (isWeighted) return listPrice! * weightInGrams! / 1000.0;
    return listPrice;
  }

  /// Charged amount shown next to an optional strikethrough list price.
  double get displaySoldPrice => price;
}
