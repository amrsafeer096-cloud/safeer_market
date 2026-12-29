import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/network/postgrest_helpers.dart';
import '../../../core/utils/keyboard_layout_converter.dart';
import '../domain/order_item_alternative.dart';
import '../domain/staff_session.dart';

/// Reads / writes `order_item_alternatives` and notifies the right audience.
class OrderAlternativesService {
  const OrderAlternativesService(this._client);

  final SupabaseClient _client;

  Future<List<OrderItemAlternative>> listForOrder(String orderId) async {
    final rows = await _client
        .from('order_item_alternatives')
        .select()
        .eq('order_id', orderId)
        .order('created_at', ascending: false);
    return [
      for (final row in rows) OrderItemAlternative.fromRow(row),
    ];
  }

  Future<List<OrderItemAlternative>> listPendingForOrders(
    Iterable<String> orderIds,
  ) async {
    final ids = orderIds.toSet().toList();
    if (ids.isEmpty) return const [];
    final rows = await _client
        .from('order_item_alternatives')
        .select()
        .inFilter('order_id', ids)
        .eq('status', 'pending');
    return [
      for (final row in rows) OrderItemAlternative.fromRow(row),
    ];
  }

  /// Order ids that currently have at least one pending alternative set.
  Future<Set<String>> pendingOrderIds() async {
    final rows = await _client
        .from('order_item_alternatives')
        .select('order_id')
        .eq('status', 'pending');
    return {for (final row in rows) '${row['order_id']}'};
  }

  Future<AlternativeProduct?> findProductByBarcode(String barcode) async {
    final needle = barcode.trim();
    if (needle.isEmpty) return null;
    final row = await _client
        .from('products')
        .select('id, name, price, barcode, image_url, is_active, unit, '
            'pieces, is_weight_based')
        .eq('barcode', needle)
        .eq('is_active', true)
        .maybeSingle();
    if (row == null) return null;
    return AlternativeProduct.fromProductRow(row);
  }

  Future<List<AlternativeProduct>> searchProducts(String query) async {
    final q = query.trim();
    if (q.length < 2) return const [];
    String clean(String v) => v.replaceAll(RegExp(r'[,()]'), '');
    final alt = keyboardLayoutAlternate(q);
    final altClean = alt == null ? '' : clean(alt);
    final rows = await _client
        .from('products')
        .select('id, name, price, barcode, image_url, unit, pieces, '
            'is_weight_based')
        .eq('is_active', true)
        .or(
          'name.ilike.%${clean(q)}%,barcode.ilike.%${clean(q)}%'
          '${altClean.isEmpty ? '' : ',name.ilike.%$altClean%'}',
        )
        .limit(20);
    return [
      for (final row in rows) AlternativeProduct.fromProductRow(row),
    ];
  }

  Future<String> submitAlternatives({
    required String orderId,
    required String orderItemId,
    required List<AlternativeProduct> products,
    String? staffId,
    required bool notifyCustomer,
    String? customerUserId,
    int availableOriginalQty = 0,
  }) async {
    if (products.isEmpty || products.length > 3) {
      throw const OrderAlternativesFailure(
        'يجب اختيار بديل واحد على الأقل وبحد أقصى 3',
      );
    }
    final params = <String, dynamic>{
      'p_order_id': orderId,
      'p_order_item_id': orderItemId,
      'p_products': [
        for (final p in products)
          {
            ...p.toJson(),
            if (availableOriginalQty > 0)
              'available_original_qty': availableOriginalQty,
          },
      ],
      'p_staff_id': staffId,
    };
    try {
      dynamic id;
      try {
        id = await _client.rpc(
          'suggest_order_item_alternatives_partial',
          params: {
            ...params,
            'p_available_original_qty': availableOriginalQty,
            'p_proposed_substitute_qty': products.first.proposedQty,
          },
        );
      } on PostgrestException catch (error) {
        if (!isMissingFunction(error)) rethrow;
        // Quantities stay inside suggested_products until the migration runs.
        id = await _client.rpc('suggest_order_item_alternatives', params: params);
      }
      await _notify(
        orderId: orderId,
        notifyCustomer: notifyCustomer,
        customerUserId: customerUserId,
      );
      return '$id';
    } on PostgrestException catch (error) {
      throw OrderAlternativesFailure(error.message);
    }
  }

  Future<void> selectAlternative({
    required String alternativeId,
    required String productId,
    int? keptOriginalQty,
    int? substituteQty,
    bool legacyDefault = false,
  }) async {
    assertCanDecideSubstitutes();
    try {
      try {
        await _client.rpc(
          'resolve_order_item_alternative',
          params: {
            'p_alternative_id': alternativeId,
            'p_product_id': productId,
            'p_kept_original_qty': keptOriginalQty,
            'p_substitute_qty': substituteQty,
          },
        );
      } on PostgrestException catch (error) {
        if (!isMissingFunction(error)) rethrow;
        if ((keptOriginalQty ?? 0) > 0 ||
            (substituteQty != null && !legacyDefault)) {
          throw const OrderAlternativesFailure(
            'التبديل الجزئي يحتاج تفعيل تحديث قاعدة البيانات '
            '(20261229211000_partial_substitutes_role_guard.sql)',
          );
        }
        await _client.rpc(
          'select_order_item_alternative',
          params: {
            'p_alternative_id': alternativeId,
            'p_product_id': productId,
          },
        );
      }
    } on PostgrestException catch (error) {
      throw OrderAlternativesFailure(error.message);
    }
  }

  Future<void> removeOriginalItem({required String alternativeId}) async {
    assertCanDecideSubstitutes();
    try {
      await _client.rpc(
        'remove_order_item_with_alternative',
        params: {'p_alternative_id': alternativeId},
      );
    } on PostgrestException catch (error) {
      throw OrderAlternativesFailure(error.message);
    }
  }

  /// Reject the pending substitute and leave the original order item unchanged.
  Future<void> rejectAlternative({required String alternativeId}) async {
    assertCanDecideSubstitutes();
    try {
      await _client.rpc(
        'reject_order_item_alternative',
        params: {'p_alternative_id': alternativeId},
      );
    } on PostgrestException catch (error) {
      if (!isMissingFunction(error)) {
        throw OrderAlternativesFailure(error.message);
      }
      // Migration not applied yet: mark only this pending row rejected.
      try {
        final updated = await _client
            .from('order_item_alternatives')
            .update({'status': 'rejected'})
            .eq('id', alternativeId)
            .eq('status', 'pending')
            .select('id');
        if (updated.isEmpty) {
          throw const OrderAlternativesFailure('alternative_not_pending');
        }
      } on PostgrestException catch (fallback) {
        throw OrderAlternativesFailure(fallback.message);
      }
    }
  }

  /// Live shelf stock for suggested substitute products, when readable.
  Future<Map<String, num>> stockForProducts(Iterable<String> productIds) async {
    final ids = productIds.where((id) => id.trim().isNotEmpty).toSet().toList();
    if (ids.isEmpty) return const {};
    try {
      final rows = await _client
          .from('products')
          .select('id, stock_quantity')
          .inFilter('id', ids);
      return {
        for (final row in rows)
          '${row['id']}': switch (row['stock_quantity']) {
            final num n => n,
            final String t => num.tryParse(t) ?? 0,
            _ => 0,
          },
      };
    } catch (_) {
      return const {};
    }
  }

  Future<void> _notify({
    required String orderId,
    required bool notifyCustomer,
    String? customerUserId,
  }) async {
    const title = 'منتج غير متوفر — اختر بديلاً لطلبك';
    const body =
        'أحد منتجات طلبك غير متوفر. افتح تفاصيل الطلب لاختيار بديل أو حذف المنتج.';
    try {
      if (notifyCustomer && customerUserId != null) {
        // Bell row via SECURITY DEFINER RPC (staff cannot insert for customers).
        try {
          await _client.rpc(
            'log_customer_order_notification',
            params: {
              'p_user_id': customerUserId,
              'p_title': title,
              'p_body': body,
              'p_order_id': orderId,
              'p_type': 'order',
              'p_source': 'order_lifecycle',
            },
          );
        } catch (error) {
          debugPrint('alternatives bell insert failed: $error');
        }
        final response = await _client.functions.invoke(
          'send-push',
          body: {
            'trigger': 'broadcast',
            'title': title,
            'body': body,
            'notification_type': 'order',
            'target_user_id': customerUserId,
            'target': customerUserId,
            'order_id': orderId,
          },
        );
        debugPrint(
          'send-push [alternatives→customer] → '
          'HTTP ${response.status} ${response.data}',
        );
      } else {
        final response = await _client.functions.invoke(
          'send-push',
          body: {
            'trigger': 'staff_alert',
            'title': 'بدائل بانتظار المتلقي',
            'body':
                'محضر أرسل بدائل لمنتج في طلب هاتف — راجع حالة الطلب واتصل بالعميل.',
            'order_id': orderId,
          },
        );
        debugPrint(
          'send-push [alternatives→staff] → '
          'HTTP ${response.status} ${response.data}',
        );
      }
    } catch (error) {
      debugPrint('alternatives notify failed: $error');
    }
  }
}

/// Only receivers and admins may accept, reject or delete substitutes.
bool canDecideSubstitutes(StaffSession? staff) =>
    staff != null && (staff.isAdmin || staff.isTaker);

/// Guard for every decision mutation. No staff session means the customer
/// app, where the order owner decides for themselves.
void assertCanDecideSubstitutes() {
  final staff = ActiveStaff.current;
  if (staff != null && !canDecideSubstitutes(staff)) {
    throw const OrderAlternativesFailure(
      'اعتماد البدائل أو رفضها من صلاحية المتلقي أو الأدمن فقط',
    );
  }
}

class OrderAlternativesFailure implements Exception {
  const OrderAlternativesFailure(this.message);
  final String message;

  @override
  String toString() => message;
}
