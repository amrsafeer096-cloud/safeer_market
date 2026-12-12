/// Shared Arabic money labels for Reception, Order Status, and share preview.
abstract final class OrderTotalLabels {
  static const productsBeforeCashier =
      'الإجمالي قبل احتساب الفاتورة فعلياً على الكاشير';
  static const deliveryFee = 'رسوم التوصيل';
  static const afterDelivery = 'الإجمالي بعد خدمة التوصيل';

  static String itemCount(int count) => 'عدد الأصناف: $count صنف';
}
