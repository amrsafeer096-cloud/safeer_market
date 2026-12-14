import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/notifications/order_push_dispatcher.dart';
import '../domain/pending_subscription.dart';
import '../domain/subscription.dart';

/// Neutral Arabic copy when the online-card gateway is not configured.
const onlineCardUnavailableAr =
    'الدفع بالفيزا أونلاين غير متاح حالياً — يرجى اختيار الدفع عند الاستلام أو إنستا باي';

/// Online card (MPGS Hosted Checkout) + InstaPay subscription helpers.
/// Card credentials never leave Supabase Edge Function secrets.
class OnlineCardPaymentService {
  OnlineCardPaymentService(this._client);

  final SupabaseClient _client;

  static const planPrices = <PaidTier, double>{
    PaidTier.vip: 180,
    PaidTier.prime: 90,
  };

  /// Starts Hosted Checkout for a paid subscription tier.
  Future<OnlineCardCheckout> createCheckout({
    required PaidTier tier,
  }) async {
    return _invokeCreateSession(body: {'tier': tier.value}, tier: tier);
  }

  /// Starts Hosted Checkout for an existing grocery [orderId].
  Future<OnlineCardCheckout> createOrderCheckout({
    required String orderId,
  }) async {
    try {
      await _client.from('orders').update({
        'payment_status': 'pending',
        'payment_method': 'visa',
      }).eq('id', orderId);
    } catch (e, st) {
      debugPrint('Could not set order pending before card checkout: $e\n$st');
    }
    return _invokeCreateSession(
      body: {'order_id': orderId},
      orderId: orderId,
    );
  }

  Future<OnlineCardCheckout> _invokeCreateSession({
    required Map<String, dynamic> body,
    PaidTier? tier,
    String? orderId,
  }) async {
    try {
      final response = await _client.functions.invoke(
        'banquemisr-create-session',
        body: body,
      );
      final data = _asMap(response.data);
      if (data == null) {
        throw const PaymentFailure(onlineCardUnavailableAr);
      }
      final error = data['error']?.toString();
      if (error != null && error.isNotEmpty) {
        throw PaymentFailure(
          data['message']?.toString() ?? onlineCardUnavailableAr,
        );
      }
      final transactionId = data['transaction_id']?.toString();
      final sessionId = data['session_id']?.toString();
      final checkoutJsUrl = data['checkout_js_url']?.toString();
      final gatewayUrl = data['gateway_url']?.toString();
      if (transactionId == null ||
          transactionId.isEmpty ||
          sessionId == null ||
          sessionId.isEmpty ||
          checkoutJsUrl == null ||
          checkoutJsUrl.isEmpty) {
        throw const PaymentFailure(onlineCardUnavailableAr);
      }
      return OnlineCardCheckout(
        transactionId: transactionId,
        sessionId: sessionId,
        checkoutJsUrl: checkoutJsUrl,
        gatewayUrl: gatewayUrl ??
            'https://banquemisr.gateway.mastercard.com',
        tier: tier,
        orderId: orderId ?? data['order_id']?.toString(),
      );
    } on PaymentFailure {
      rethrow;
    } on FunctionException catch (e) {
      debugPrint('create-session FunctionException: ${e.status} ${e.details}');
      final details = e.details;
      if (details is Map) {
        final message = details['message']?.toString();
        if (message != null && message.isNotEmpty) {
          throw PaymentFailure(message);
        }
      }
      throw const PaymentFailure(onlineCardUnavailableAr);
    } catch (e, st) {
      debugPrint('Online card create-session failed: $e\n$st');
      throw const PaymentFailure(onlineCardUnavailableAr);
    }
  }

  /// Verifies Hosted Checkout return and settles the payment server-side.
  Future<PaymentStatus> verifyPayment({
    required String transactionId,
    String? resultIndicator,
  }) async {
    try {
      final response = await _client.functions.invoke(
        'banquemisr-verify-payment',
        body: {
          'transaction_id': transactionId,
          if (resultIndicator != null && resultIndicator.isNotEmpty)
            'result_indicator': resultIndicator,
        },
      );
      final data = _asMap(response.data);
      if (data == null) return PaymentStatus.pending;
      final error = data['error']?.toString();
      if (error == 'method_unavailable') {
        throw PaymentFailure(
          data['message']?.toString() ?? onlineCardUnavailableAr,
        );
      }
      return PaymentStatus.fromValue(data['status']);
    } on PaymentFailure {
      rethrow;
    } on FunctionException catch (e) {
      debugPrint('verify-payment FunctionException: ${e.status} ${e.details}');
      final details = e.details;
      if (details is Map && details['status'] != null) {
        return PaymentStatus.fromValue(details['status']);
      }
      return PaymentStatus.pending;
    } catch (e, st) {
      debugPrint('verify-payment failed: $e\n$st');
      return PaymentStatus.pending;
    }
  }

  /// Polls `payment_transactions.status` (and optionally re-verifies).
  Future<PaymentStatus> fetchPaymentStatus(String transactionId) async {
    try {
      final row = await _client
          .from('payment_transactions')
          .select('status')
          .eq('id', transactionId)
          .maybeSingle();
      if (row != null) {
        final status = PaymentStatus.fromValue(row['status']);
        if (status != PaymentStatus.pending) return status;
      }
    } catch (e, st) {
      debugPrint('fetchPaymentStatus read failed: $e\n$st');
    }
    return verifyPayment(transactionId: transactionId);
  }

  /// Marks a grocery order paid by Visa after verified online card payment.
  Future<void> markOrderPaidVisa(String orderId) async {
    try {
      await _client.rpc('mark_order_paid_visa', params: {
        'p_order_id': orderId,
      });
      unawaited(
        OrderPushDispatcher(_client).notifyStatusChanged(
          orderId,
          previousStatus: 'pending',
        ),
      );
      return;
    } catch (e, st) {
      debugPrint('mark_order_paid_visa RPC failed, trying update: $e\n$st');
    }
    try {
      await _client.from('orders').update({
        'payment_status': 'paid',
        'payment_method': 'visa',
        'status': 'preparing',
      }).eq('id', orderId);
      unawaited(
        OrderPushDispatcher(_client).notifyStatusChanged(
          orderId,
          previousStatus: 'pending',
        ),
      );
    } catch (e, st) {
      debugPrint('Direct order paid update failed: $e\n$st');
      throw PaymentFailure('Could not mark order paid: $e');
    }
  }

  Future<Subscription> fetchSubscription(String userId) async {
    final row = await _client
        .from('profiles')
        .select('subscription_plan, subscription_expiry')
        .eq('id', userId)
        .maybeSingle();
    return row == null ? Subscription.free : Subscription.fromJson(row);
  }

  static const _receiptsBucket = 'payment_receipts';

  /// Uploads an InstaPay transfer screenshot for a subscription upgrade.
  Future<String> uploadSubscriptionReceipt({
    required String userId,
    required Uint8List bytes,
    required String fileName,
    required String contentType,
  }) async {
    final safeName = fileName.replaceAll(RegExp(r'[^\w.\-]+'), '_');
    final path =
        '$userId/sub_${DateTime.now().millisecondsSinceEpoch}_$safeName';
    try {
      final storage = _client.storage.from(_receiptsBucket);
      await storage.uploadBinary(
        path,
        bytes,
        fileOptions: FileOptions(
          contentType: contentType,
          upsert: false,
        ),
      );
      return storage.getPublicUrl(path);
    } on StorageException catch (e) {
      throw PaymentFailure(e.message);
    } catch (e) {
      throw PaymentFailure('Could not upload receipt: $e');
    }
  }

  /// Marks the signed-in user's subscription as pending admin verification.
  Future<void> submitInstaPaySubscription({
    required PaidTier tier,
    required String receiptUrl,
  }) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) throw const PaymentFailure('Please sign in first.');
    final receipt = receiptUrl.trim();
    if (receipt.isEmpty) {
      throw const PaymentFailure('A payment receipt is required.');
    }
    final values = {
      'subscription_status': 'pending_verification',
      'subscription_receipt_url': receipt,
      'pending_subscription_tier': tier.value,
    };
    try {
      final updated = await _client
          .from('profiles')
          .update(values)
          .eq('id', userId)
          .select('id');
      if (updated.isEmpty) {
        await _client.from('profiles').insert({'id': userId, ...values});
      }
    } on PostgrestException catch (e) {
      throw PaymentFailure(e.message);
    } catch (e) {
      throw PaymentFailure('Could not submit subscription: $e');
    }
  }

  Future<List<PendingSubscriptionRequest>> listPendingSubscriptions() async {
    try {
      final rows = await _client.rpc('list_pending_subscriptions');
      if (rows is! List) return const [];
      return [
        for (final row in rows)
          if (row is Map<String, dynamic>)
            PendingSubscriptionRequest.fromJson(row)
          else if (row is Map)
            PendingSubscriptionRequest.fromJson(
              Map<String, dynamic>.from(row),
            ),
      ];
    } on PostgrestException catch (e) {
      throw PaymentFailure(e.message);
    } catch (e) {
      throw PaymentFailure('Could not load pending subscriptions: $e');
    }
  }

  Future<void> approveSubscriptionRequest(String userId) async {
    try {
      await _client.rpc('approve_subscription_request', params: {
        'p_user_id': userId,
      });
    } on PostgrestException catch (e) {
      throw PaymentFailure(e.message);
    } catch (e) {
      throw PaymentFailure('Could not approve subscription: $e');
    }
  }

  static Map<String, dynamic>? _asMap(Object? data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    return null;
  }
}

class PaymentFailure implements Exception {
  const PaymentFailure(this.message);

  final String message;

  @override
  String toString() => message;
}
