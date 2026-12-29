import 'package:flutter/material.dart';

import '../../../../core/theme/app_palette.dart';
import '../../data/order_fujitsu_invoice_service.dart';
import 'fujitsu_system_receipt_view.dart';
import 'invoice_compare_dialog.dart';

class InvoiceMatchPill extends StatelessWidget {
  const InvoiceMatchPill({super.key, required this.link, this.dense = false});

  final OrderInvoiceLink link;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final (Color color, IconData icon) = switch (link.state) {
      InvoiceMatchState.matched => (
          const Color(0xFF15803D),
          Icons.verified_rounded
        ),
      InvoiceMatchState.hasDiff => (
          const Color(0xFFC2410C),
          Icons.warning_amber_rounded
        ),
      InvoiceMatchState.unlinked => (
          const Color(0xFF64748B),
          Icons.link_off_rounded
        ),
    };
    final count =
        link.state == InvoiceMatchState.hasDiff && link.mismatchCount > 0
            ? ' (${link.mismatchCount})'
            : '';
    return Container(
      key: Key('invoice-match-${link.state.name}'),
      padding: EdgeInsets.symmetric(
        horizontal: dense ? 6 : 10,
        vertical: dense ? 2 : 4,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: dense ? 12 : 15, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text('${link.label}$count',
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.w900,
                  fontSize: dense ? 11 : 12.5,
                )),
          ),
        ],
      ),
    );
  }
}

/// Extract / compare / pull the order's closed POS invoice.
///
/// Shared by حالة الطلب and التقارير واليومية.
class OrderInvoiceActions extends StatefulWidget {
  const OrderInvoiceActions({
    super.key,
    required this.order,
    this.report = false,
    this.dense = false,
    this.onLinked,
    this.refresh = refreshOrderInvoice,
  });

  final Map<String, dynamic> order;

  /// Reports wording and always-visible status badge.
  final bool report;
  final bool dense;
  final ValueChanged<Map<String, dynamic>>? onLinked;
  final Future<InvoiceRefreshResult> Function(String orderId) refresh;

  @override
  State<OrderInvoiceActions> createState() => _OrderInvoiceActionsState();
}

class _OrderInvoiceActionsState extends State<OrderInvoiceActions> {
  Map<String, dynamic>? _pulled;
  var _busy = false;

  Map<String, dynamic> get _order {
    final pulled = _pulled;
    if (pulled != null &&
        '${pulled['id']}' == '${widget.order['id']}' &&
        !OrderInvoiceLink.of(widget.order).linked) {
      return pulled;
    }
    return widget.order;
  }

  Future<void> _pull() async {
    if (_busy) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final result = await widget.refresh('${widget.order['id']}');
      if (!mounted) return;
      final order = result.order;
      if (result.linked && order != null) {
        setState(() => _pulled = order);
        widget.onLinked?.call(order);
        messenger?.showSnackBar(
          const SnackBar(content: Text('تم سحب الفاتورة من السيستم ✓')),
        );
      } else {
        messenger?.showSnackBar(SnackBar(
          content: Text(result.message ?? 'تعذّر سحب الفاتورة من السيستم'),
        ));
      }
    } catch (error) {
      messenger?.showSnackBar(
        SnackBar(content: Text('تعذّر سحب الفاتورة: $error')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _compare() async {
    var order = _order;
    final items = order['fujitsu_invoice_items'];
    if (items is! List || items.isEmpty) {
      try {
        order = await loadOrderWithInvoice('${order['id']}') ?? order;
      } catch (_) {}
    }
    if (!mounted) return;
    await showInvoiceCompareDialog(context, order: order);
  }

  @override
  Widget build(BuildContext context) {
    final order = _order;
    final link = OrderInvoiceLink.of(order);
    final canPull = !link.linked && orderAwaitingInvoice(order);
    if (!widget.report && !link.linked && !canPull) {
      return const SizedBox.shrink();
    }
    final palette = context.palette;
    final dense = widget.dense;
    final id = '${order['id']}';
    final style = OutlinedButton.styleFrom(
      visualDensity: dense ? VisualDensity.compact : null,
      padding: EdgeInsets.symmetric(horizontal: dense ? 8 : 12),
      minimumSize: Size(0, dense ? 30 : 38),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      textStyle: TextStyle(
        fontWeight: FontWeight.w800,
        fontSize: dense ? 11.5 : 13,
      ),
    );
    final iconSize = dense ? 14.0 : 18.0;

    final buttons = <Widget>[
      if (link.linked) ...[
        OutlinedButton.icon(
          key: widget.report
              ? Key('report-extract-invoice-$id')
              : const Key('action-system-invoice'),
          style: style.copyWith(
            foregroundColor: const WidgetStatePropertyAll(Color(0xFF4338CA)),
          ),
          onPressed: () =>
              showFujitsuSystemReceiptDialog(context, order: order),
          icon: Icon(Icons.point_of_sale_rounded, size: iconSize),
          label: Text(
              widget.report ? 'استخراج الفاتورة' : 'استخراج فاتورة السيستم'),
        ),
        OutlinedButton.icon(
          key: widget.report
              ? Key('report-compare-invoice-$id')
              : const Key('action-compare-fujitsu-invoice'),
          style: style.copyWith(
            foregroundColor: WidgetStatePropertyAll(
              link.state == InvoiceMatchState.hasDiff
                  ? const Color(0xFFC2410C)
                  : const Color(0xFF0F766E),
            ),
          ),
          onPressed: _compare,
          icon: Icon(Icons.compare_arrows_rounded, size: iconSize),
          label:
              Text(widget.report ? 'مقارنة الطلب' : 'مقارنة الطلب بالفاتورة'),
        ),
      ],
      if (canPull)
        OutlinedButton.icon(
          key: widget.report
              ? Key('report-pull-invoice-$id')
              : const Key('action-pull-fujitsu-invoice'),
          style: style,
          onPressed: _busy ? null : _pull,
          icon: _busy
              ? SizedBox.square(
                  dimension: iconSize,
                  child: const CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(Icons.cloud_download_outlined, size: iconSize),
          label: Text(
            widget.report ? 'سحب الفاتورة' : 'تحديث / سحب الفاتورة من السيستم',
          ),
        ),
    ];

    final header = <Widget>[
      InvoiceMatchPill(link: link, dense: dense),
      if (link.invoiceCode != null)
        Text(
          'فاتورة ${link.invoiceCode}',
          style: TextStyle(
            fontSize: dense ? 11 : 12.5,
            fontWeight: FontWeight.w700,
            color: palette.muted,
          ),
        ),
    ];

    if (widget.report) {
      return Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [...header, ...buttons],
      );
    }
    return Container(
      key: const Key('order-invoice-actions'),
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: header,
          ),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: buttons),
        ],
      ),
    );
  }
}
