import 'prep_receipt.dart';

/// Totals block of «مشاركة طلب العميل» (PNG card and PDF).
///
/// Final: the exact figures of the cashier's Fujitsu invoice. Estimate: the
/// live order before weighing / invoicing.
class CustomerShareTotals {
  const CustomerShareTotals({
    required this.isFinal,
    required this.deliveryFee,
    required this.grossTotal,
    required this.discounts,
    required this.netTotal,
    this.invoiceCode,
  });

  factory CustomerShareTotals.estimate(PrepReceipt receipt) =>
      CustomerShareTotals(
        isFinal: false,
        deliveryFee: receipt.deliveryFee,
        grossTotal: receipt.itemsTotal + receipt.deliveryFee,
        discounts: receipt.pointsDiscount,
        netTotal: receipt.totalAmount,
      );

  static const estimateNote = 'تقديري قبل الوزن وإصدار فاتورة الكاشير';

  final bool isFinal;
  final double deliveryFee;

  /// «الإجمالي قبل الخصم» — items and delivery before any discount.
  final double grossTotal;

  /// «الخصومات» — line, invoice and loyalty discounts.
  final double discounts;

  /// «الصافي النهائي المطلوب».
  final double netTotal;
  final String? invoiceCode;

  String get note => isFinal
      ? 'من فاتورة الكاشير النهائية${invoiceCode == null ? '' : ' $invoiceCode'}'
      : estimateNote;
}
