import 'package:flutter/material.dart';

import '../../domain/prep_receipt.dart';
import 'cashier_customer_qr_card.dart';
import 'order_detail_panels.dart';

String shortPaymentPill(String? method) => switch (method?.trim()) {
      'cash' || 'cash_on_delivery' => 'كاش',
      'visa_on_delivery' || 'card' || 'visa' => 'فيزا',
      'instapay' => 'إنستا باي',
      'paid_in_store' => 'مدفوع',
      final other? when other.isNotEmpty => orderPaymentLabel(other),
      _ => '—',
    };

/// Collapsible customer + cashier QR block above the products panel.
///
/// Key this by order id so each order starts at [initiallyExpanded].
class OrderCustomerHeaderDrawer extends StatefulWidget {
  const OrderCustomerHeaderDrawer({
    super.key,
    required this.initiallyExpanded,
    required this.customerName,
    required this.paymentMethod,
    required this.infoCard,
    required this.orderId,
    this.customerCode,
    this.loadReceipt,
  });

  final bool initiallyExpanded;
  final String? customerName;
  final String? paymentMethod;
  final Widget infoCard;
  final String orderId;
  final String? customerCode;
  final Future<PrepReceipt> Function(String orderId)? loadReceipt;

  @override
  State<OrderCustomerHeaderDrawer> createState() =>
      _OrderCustomerHeaderDrawerState();
}

class _OrderCustomerHeaderDrawerState extends State<OrderCustomerHeaderDrawer> {
  late var _expanded = widget.initiallyExpanded;
  final _qrKey = GlobalKey<CashierCustomerQrCardState>();

  void _toggle() => setState(() => _expanded = !_expanded);

  @override
  Widget build(BuildContext context) {
    final name = widget.customerName?.trim();
    final preview = (name == null || name.isEmpty) ? 'عميل' : name;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            key: const Key('customer-header-toggle'),
            onTap: _toggle,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: const EdgeInsetsDirectional.fromSTEB(10, 8, 6, 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.person_rounded,
                      size: 20, color: Color(0xFF0F2A4A)),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'بيانات العميل وكود الكاشير  ·  $preview',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 13,
                        color: Color(0xFF0F2A4A),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    key: const Key('customer-header-payment'),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFFEEF3FA),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      shortPaymentPill(widget.paymentMethod),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 11,
                        color: Color(0xFF0F2A4A),
                      ),
                    ),
                  ),
                  if (_qrKey.currentState?.hasPayload == true)
                    IconButton(
                      key: const Key('customer-header-quick-qr'),
                      tooltip: 'كود الكاشير',
                      visualDensity: VisualDensity.compact,
                      constraints:
                          const BoxConstraints.tightFor(width: 36, height: 36),
                      padding: EdgeInsets.zero,
                      onPressed: () => _qrKey.currentState?.enlarge(),
                      icon: const Icon(Icons.qr_code_2_rounded,
                          color: Color(0xFF0F2A4A)),
                    ),
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0,
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeInOut,
                    child: const Icon(Icons.keyboard_arrow_down_rounded,
                        color: Color(0xFF0F2A4A)),
                  ),
                  Text(
                    _expanded ? 'إخفاء' : 'عرض',
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                      color: Color(0xFF0F2A4A),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        // QR stays mounted while collapsed so Quick-QR can still enlarge it.
        AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeInOut,
          alignment: Alignment.topCenter,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_expanded) ...[
                const SizedBox(height: 8),
                KeyedSubtree(
                  key: const Key('customer-header-body'),
                  child: widget.infoCard,
                ),
              ],
              Offstage(
                offstage: !_expanded,
                child: CashierCustomerQrCard(
                  key: _qrKey,
                  orderId: widget.orderId,
                  customerName: widget.customerName,
                  customerCode: widget.customerCode,
                  paymentMethod: widget.paymentMethod,
                  loadReceipt: widget.loadReceipt,
                  onPayloadChanged: () {
                    if (mounted) setState(() {});
                  },
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}
