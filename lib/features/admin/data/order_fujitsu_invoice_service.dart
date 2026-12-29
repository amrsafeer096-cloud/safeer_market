import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/backend/hub_backend.dart';
import '../domain/entities/order_status.dart';

enum InvoiceMatchState { matched, hasDiff, unlinked }

/// The closed POS invoice linked to an order, read from the order row.
class OrderInvoiceLink {
  const OrderInvoiceLink({
    required this.state,
    this.invoiceCode,
    this.mismatchCount = 0,
    this.comparison,
  });

  final InvoiceMatchState state;
  final String? invoiceCode;
  final int mismatchCount;
  final Map<String, dynamic>? comparison;

  bool get linked => state != InvoiceMatchState.unlinked;

  String get label => switch (state) {
        InvoiceMatchState.matched => 'مطابق 100%',
        InvoiceMatchState.hasDiff => 'يوجد فرق',
        InvoiceMatchState.unlinked => 'غير مربوط بفاتورة',
      };

  factory OrderInvoiceLink.of(Map<String, dynamic> order) {
    final code = '${order['fujitsu_invoice_code'] ?? ''}'.trim();
    if (code.isEmpty) {
      return const OrderInvoiceLink(state: InvoiceMatchState.unlinked);
    }
    final receipt = order['pos_receipt_snapshot'];
    final raw = order['invoice_comparison'] ??
        (receipt is Map ? receipt['comparison'] : null);
    final comparison = raw is Map ? Map<String, dynamic>.from(raw) : null;
    final count = switch (order['invoice_mismatch_count']) {
      final num n => n.toInt(),
      final String s => int.tryParse(s) ?? 0,
      _ => 0,
    };
    final status = comparison?['status'];
    final diff = status != null
        ? status == 'has_diff'
        : order['invoice_has_mismatch'] == true || count > 0;
    return OrderInvoiceLink(
      state: diff ? InvoiceMatchState.hasDiff : InvoiceMatchState.matched,
      invoiceCode: code,
      mismatchCount: count,
      comparison: comparison,
    );
  }
}

/// Whether cashiering is done, so a missing invoice may be pulled.
bool orderAwaitingInvoice(Map<String, dynamic> order) {
  final status = OrderStatus.normalize('${order['status'] ?? ''}');
  if (status == OrderStatus.cancelled.value ||
      status == OrderStatus.pending.value) {
    return false;
  }
  if ('${order['order_source'] ?? ''}'.toLowerCase() == 'external') {
    return false;
  }
  if (status == OrderStatus.preparing.value) {
    return order['prep_completed_at'] != null;
  }
  return true;
}

class InvoiceRefreshResult {
  const InvoiceRefreshResult({required this.linked, this.order, this.message});

  final bool linked;
  final Map<String, dynamic>? order;
  final String? message;
}

const _notFound = 'لا توجد فاتورة مغلقة على السيستم لهذا الطلب بعد';

String _reasonMessage(Object? reason) => switch ('$reason') {
      'no_closed_invoice' || 'not_found' => _notFound,
      'pos_unreachable' => 'تعذّر الوصول إلى جهاز السيستم (فوجيتسو)',
      'cloud_offline' => 'يلزم الاتصال بالإنترنت لسحب الفاتورة',
      'invoice_lines_missing' => 'أصناف الفاتورة لم تُسجَّل على السيستم بعد',
      _ => 'تعذّر سحب الفاتورة من السيستم',
    };

/// Full order row with the persisted invoice merged in.
Future<Map<String, dynamic>?> loadOrderWithInvoice(String orderId) async {
  final hub = HubApi.instance;
  Map<String, dynamic>? order;
  Map<String, dynamic>? stored;
  if (hub.usable && hub.cloudKnownOffline) {
    final raw = await hub.get('/api/orders/$orderId/fujitsu-invoice');
    if (raw is Map) {
      if (raw['order'] is Map) {
        order = Map<String, dynamic>.from(raw['order'] as Map);
      }
      if (raw['invoice'] is Map) {
        stored = Map<String, dynamic>.from(raw['invoice'] as Map);
      }
    }
  } else {
    final client = Supabase.instance.client;
    order = await client.from('orders').select().eq('id', orderId).maybeSingle();
    if (order != null &&
        '${order['fujitsu_invoice_code'] ?? ''}'.trim().isNotEmpty) {
      try {
        stored = await client
            .from('order_fujitsu_invoices')
            .select()
            .eq('order_id', orderId)
            .maybeSingle();
      } catch (_) {}
    }
  }
  if (order == null) return null;
  return mergeStoredInvoice(order, stored);
}

Map<String, dynamic> mergeStoredInvoice(
  Map<String, dynamic> order,
  Map<String, dynamic>? stored,
) {
  final out = Map<String, dynamic>.from(order);
  if (stored == null || stored['match_status'] == 'unlinked') return out;
  final code = '${out['fujitsu_invoice_code'] ?? ''}'.trim();
  if (code.isEmpty || '${stored['invoice_code'] ?? ''}'.trim() != code) {
    return out;
  }
  out['invoice_comparison'] = stored['comparison'];
  out['fujitsu_invoice_items'] ??= stored['items'];
  out['fujitsu_invoice_total'] ??= stored['total'];
  out['pos_receipt_snapshot'] ??= stored['receipt'];
  return out;
}

/// Looks up the order's closed POS invoice right now.
Future<InvoiceRefreshResult> refreshOrderInvoice(String orderId) async {
  final hub = HubApi.instance;
  if (hub.usable) {
    try {
      final raw = await hub.postJson(
        '/api/orders/$orderId/fujitsu-invoice/refresh',
        const {},
        timeout: const Duration(seconds: 30),
      );
      if (raw is Map) {
        final reason = raw['reason'];
        if (raw['linked'] == true) {
          final order = raw['order'] is Map
              ? mergeStoredInvoice(
                  Map<String, dynamic>.from(raw['order'] as Map),
                  raw['invoice'] is Map
                      ? Map<String, dynamic>.from(raw['invoice'] as Map)
                      : null,
                )
              : await loadOrderWithInvoice(orderId);
          return InvoiceRefreshResult(linked: true, order: order);
        }
        if (reason != 'error' && reason != 'dry_run') {
          return InvoiceRefreshResult(
            linked: false,
            message: _reasonMessage(reason),
          );
        }
      }
    } catch (error) {
      if (hub.cloudKnownOffline) {
        return InvoiceRefreshResult(linked: false, message: '$error');
      }
    }
  }

  final client = Supabase.instance.client;
  try {
    await client.rpc(
      'request_order_fujitsu_invoice',
      params: {'p_order_id': orderId},
    );
  } on PostgrestException catch (error) {
    return InvoiceRefreshResult(
      linked: false,
      message: 'تعذّر طلب الفاتورة: ${error.message}',
    );
  }
  for (var i = 0; i < 15; i++) {
    await Future<void>.delayed(const Duration(seconds: 2));
    final req = await client
        .from('order_fujitsu_invoice_requests')
        .select('status, detail')
        .eq('order_id', orderId)
        .maybeSingle();
    final status = '${req?['status'] ?? 'pending'}';
    if (status == 'pending') continue;
    if (status == 'linked') {
      return InvoiceRefreshResult(
        linked: true,
        order: await loadOrderWithInvoice(orderId),
      );
    }
    return InvoiceRefreshResult(
      linked: false,
      message: _reasonMessage(status == 'not_found' ? (req?['detail']) : status),
    );
  }
  return const InvoiceRefreshResult(
    linked: false,
    message: 'خدمة مزامنة السيستم لم تستجب بعد، حاول مرة أخرى',
  );
}
