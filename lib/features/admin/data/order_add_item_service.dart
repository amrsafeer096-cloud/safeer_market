import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/backend/hub_backend.dart';

class OrderAddItemFailure implements Exception {
  const OrderAddItemFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Adds one line to an open order without replacing existing lines.
class OrderAddItemService {
  OrderAddItemService(this._client);

  final SupabaseClient _client;

  Future<void> addItem({
    required String orderId,
    required String productId,
    required int quantity,
    int? weightInGrams,
  }) async {
    final hub = HubApi.instance;
    if (hub.usable) {
      try {
        await hub.post('/api/orders/$orderId/items', {
          'product_id': productId,
          'quantity': quantity,
          if (weightInGrams != null && weightInGrams > 0)
            'weight_in_grams': weightInGrams,
        });
        return;
      } on HubApiException catch (error) {
        if (hub.cloudKnownOffline) {
          throw OrderAddItemFailure(error.message);
        }
      }
    }
    try {
      await _client.rpc(
        'add_order_item',
        params: {
          'p_order_id': orderId,
          'p_product_id': productId,
          'p_quantity': quantity,
          'p_weight_in_grams': weightInGrams,
        },
      );
    } on PostgrestException catch (error) {
      throw OrderAddItemFailure(error.message);
    }
  }
}
