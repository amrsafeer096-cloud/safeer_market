/// One payment method staff can pick in «تعديل الطلب» (`طريقة الدفع`).
class OrderPaymentChoice {
  const OrderPaymentChoice(this.value, this.label);

  /// Written to `orders.payment_method`.
  final String value;

  /// Arabic label (the ones checkout and the phone-order screen use).
  final String label;
}

/// The methods staff may switch an order to. Same values and labels as
/// checkout (`cash_on_delivery`, `card`, `instapay`) and phone orders
/// (`cash`, `visa_on_delivery`, `instapay`).
const editableOrderPayments = <OrderPaymentChoice>[
  OrderPaymentChoice('cash', 'كاش عند الاستلام'),
  OrderPaymentChoice('visa_on_delivery', 'فيزا عند الاستلام'),
  OrderPaymentChoice('card', 'بطاقة بنكية (فيزا/ماستركارد)'),
  OrderPaymentChoice('instapay', 'إنستا باي (InstaPay)'),
];

/// `cash` and `cash_on_delivery` are the same method (phone orders vs. the
/// app spell it differently); everything is compared through this.
String? canonicalOrderPayment(String? raw) {
  final value = raw?.trim().toLowerCase();
  if (value == null || value.isEmpty) return null;
  return value == 'cash_on_delivery' ? 'cash' : value;
}

/// Arabic label of any stored `payment_method`, including the ones staff
/// can't pick (`visa` paid online, `paid_in_store`, `wallet`).
String orderPaymentChoiceLabel(String? raw) {
  final key = canonicalOrderPayment(raw);
  for (final choice in editableOrderPayments) {
    if (choice.value == key) return choice.label;
  }
  return switch (key) {
    null => 'غير محدد',
    'visa' => 'مدفوع بالفيزا',
    'paid_in_store' => 'مدفوع في المحل',
    'wallet' => 'المحفظة',
    final other => other,
  };
}

/// The choices to show for an order currently paid with [current]: the
/// editable ones, plus [current] itself when it is something staff can't
/// pick, so opening the sheet never hides what the order has now.
List<OrderPaymentChoice> orderPaymentChoicesFor(String? current) {
  final key = canonicalOrderPayment(current);
  if (key == null || editableOrderPayments.any((c) => c.value == key)) {
    return editableOrderPayments;
  }
  return [
    OrderPaymentChoice(key, orderPaymentChoiceLabel(key)),
    ...editableOrderPayments,
  ];
}
