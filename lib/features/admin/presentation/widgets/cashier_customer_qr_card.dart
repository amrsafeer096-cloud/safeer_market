import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../domain/prep_receipt.dart';
import 'prep_receipt_sheet.dart';

/// Cashier QR for the open order, using the same payload as the prep receipt.
class CashierCustomerQrCard extends StatefulWidget {
  const CashierCustomerQrCard({
    super.key,
    required this.orderId,
    this.customerName,
    this.customerCode,
    this.paymentMethod,
    this.loadReceipt,
    this.onPayloadChanged,
  });

  final String orderId;
  final String? customerName;
  final String? customerCode;

  /// `orders.payment_method`; falls back to the loaded receipt's value.
  final String? paymentMethod;

  /// Defaults to [fetchPrepReceipt], the same loader «طباعة الإيصال» uses.
  final Future<PrepReceipt> Function(String orderId)? loadReceipt;

  /// Fires after each load so a collapsed header can show Quick-QR.
  final VoidCallback? onPayloadChanged;

  @override
  State<CashierCustomerQrCard> createState() => CashierCustomerQrCardState();
}

class CashierCustomerQrCardState extends State<CashierCustomerQrCard> {
  PrepReceipt? _receipt;
  var _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant CashierCustomerQrCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.orderId != widget.orderId) _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _receipt = null;
    });
    try {
      final receipt =
          await (widget.loadReceipt ?? fetchPrepReceipt)(widget.orderId);
      if (!mounted) return;
      if (receipt.orderId.isNotEmpty && receipt.orderId != widget.orderId) {
        return;
      }
      setState(() {
        _receipt = receipt;
        _loading = false;
      });
      widget.onPayloadChanged?.call();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _receipt = null;
        _loading = false;
      });
      widget.onPayloadChanged?.call();
    }
  }

  String get _payload => _receipt?.cashierQrPayload.trim() ?? '';

  /// True when a cashier QR can be enlarged, including while the card is hidden.
  bool get hasPayload => !_loading && _payload.isNotEmpty;

  /// Opens the enlarged cashier QR + payment dialog.
  void enlarge() => _enlarge();

  String? get _code {
    final fromReceipt = _receipt?.fujitsuCustomerNo?.trim();
    if (fromReceipt != null && fromReceipt.isNotEmpty && fromReceipt != '0') {
      return fromReceipt;
    }
    final fallback = widget.customerCode?.trim();
    if (fallback != null && fallback.isNotEmpty && fallback != '0') {
      return fallback;
    }
    return null;
  }

  String? get _payment {
    final passed = widget.paymentMethod?.trim();
    if (passed != null && passed.isNotEmpty) return passed;
    final loaded = _receipt?.paymentMethod?.trim();
    return loaded == null || loaded.isEmpty ? null : loaded;
  }

  Future<void> _copy(String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(
        content: Text('تم نسخ كود العميل'),
        duration: Duration(seconds: 1),
      ));
  }

  void _enlarge() {
    final payload = _payload;
    if (payload.isEmpty) return;
    final name = (_receipt?.customerName ?? widget.customerName ?? '').trim();
    final payment = _payment;
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.white,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'كود الكاشير — QR العميل',
                style: TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
              ),
              const SizedBox(height: 12),
              ColoredBox(
                color: Colors.white,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: _cashierQr(payload, 250),
                ),
              ),
              if (payment != null) ...[
                const SizedBox(height: 6),
                CashierPaymentBadge(
                  key: const Key('cashier-qr-payment-dialog'),
                  method: payment,
                  large: true,
                ),
              ],
              if (name.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(name, style: const TextStyle(fontWeight: FontWeight.w800)),
              ],
              if (_code != null) ...[
                const SizedBox(height: 4),
                Text(
                  _code!,
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(
                      fontWeight: FontWeight.w900, fontSize: 18),
                ),
              ],
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('إغلاق'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: LinearProgressIndicator(minHeight: 2),
      );
    }
    final payload = _payload;
    if (payload.isEmpty) {
      return const Padding(
        key: Key('cashier-qr-missing'),
        padding: EdgeInsets.only(bottom: 8),
        child: Text(
          'لا يوجد كود عميل لهذا الطلب',
          style:
              TextStyle(fontWeight: FontWeight.w700, color: Color(0xFF64748B)),
        ),
      );
    }
    final code = _code;
    final payment = _payment;
    return Container(
      key: const Key('cashier-customer-qr-card'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Row(
        children: [
          Material(
            color: Colors.white,
            child: InkWell(
              key: const Key('cashier-customer-qr'),
              onTap: _enlarge,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: _cashierQr(payload, 122),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'كود الكاشير (بيانات العميل)',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 14),
                ),
                if (code != null) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          code,
                          textDirection: TextDirection.ltr,
                          style: const TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 18,
                          ),
                        ),
                      ),
                      IconButton(
                        key: const Key('cashier-customer-qr-copy'),
                        tooltip: 'نسخ',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _copy(code),
                        icon: const Icon(Icons.copy_rounded, size: 18),
                      ),
                    ],
                  ),
                ],
                if (payment != null) ...[
                  const SizedBox(height: 4),
                  CashierPaymentBadge(
                    key: const Key('cashier-qr-payment'),
                    method: payment,
                  ),
                ],
                const SizedBox(height: 4),
                const Text(
                  'اضغط على الكود لتكبيره للمسح',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF64748B),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// High-contrast payment method shown with the cashier QR.
class CashierPaymentBadge extends StatelessWidget {
  const CashierPaymentBadge({
    super.key,
    required this.method,
    this.large = false,
  });

  final String method;
  final bool large;

  static (String, Color, IconData) styleOf(String method) =>
      switch (method.trim().toLowerCase()) {
        'cash' || 'cash_on_delivery' => (
            'كاش عند الاستلام',
            const Color(0xFF166534),
            Icons.payments_rounded
          ),
        'visa_on_delivery' => (
            'فيزا عند الاستلام',
            const Color(0xFF1D4ED8),
            Icons.credit_card_rounded
          ),
        'card' || 'visa' || 'online' => (
            'دفع أونلاين (فيزا)',
            const Color(0xFF0F766E),
            Icons.language_rounded
          ),
        'instapay' => (
            'إنستا باي',
            const Color(0xFF6B21A8),
            Icons.bolt_rounded
          ),
        'wallet' || 'fawry' => (
            'فوري / محفظة',
            const Color(0xFFB45309),
            Icons.account_balance_wallet_rounded
          ),
        'paid_in_store' => (
            'مدفوع في المحل',
            const Color(0xFF334155),
            Icons.storefront_rounded
          ),
        final other => (other, const Color(0xFF334155), Icons.payment_rounded),
      };

  @override
  Widget build(BuildContext context) {
    final (label, color, icon) = styleOf(method);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: large ? 16 : 10,
        vertical: large ? 10 : 6,
      ),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(large ? 12 : 20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: Colors.white, size: large ? 26 : 18),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              'طريقة الدفع: $label',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w900,
                fontSize: large ? 19 : 13.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

Widget _cashierQr(String payload, double size) {
  return QrImageView(
    key: ValueKey('cashier-qr-$size-$payload'),
    data: payload,
    size: size,
    backgroundColor: Colors.white,
    eyeStyle: const QrEyeStyle(
      eyeShape: QrEyeShape.square,
      color: Colors.black,
    ),
    dataModuleStyle: const QrDataModuleStyle(
      dataModuleShape: QrDataModuleShape.square,
      color: Colors.black,
    ),
  );
}
