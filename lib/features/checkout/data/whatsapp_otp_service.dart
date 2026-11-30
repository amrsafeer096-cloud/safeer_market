import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../auth/domain/customer_phone.dart';

/// WhatsApp OTP via Supabase Edge Functions (`send-whatsapp-otp` /
/// `verify-whatsapp-otp`) + `verified_phones` lookup.
class WhatsAppOtpService {
  WhatsAppOtpService(this._client);

  final SupabaseClient _client;

  /// Canonical digits for OTP tables / WhatsApp `to` (no `+`), e.g. `2010…`.
  static String toWhatsAppDigits(String storageOrRaw) {
    final key = CustomerPhone.compareKey(storageOrRaw);
    if (key.isNotEmpty) return key;
    return storageOrRaw.replaceAll(RegExp(r'\D'), '');
  }

  /// True when [phone] already appears in `verified_phones` (any common form).
  Future<bool> isPhoneVerified(String storagePhone) async {
    final key = toWhatsAppDigits(storagePhone);
    if (key.isEmpty) return false;
    try {
      final candidates = <String>{
        key,
        '+$key',
        if (key.startsWith('20') && key.length == 12) '0${key.substring(2)}',
      };
      final row = await _client
          .from('verified_phones')
          .select('phone')
          .inFilter('phone', candidates.toList())
          .limit(1)
          .maybeSingle();
      return row != null;
    } on PostgrestException catch (error) {
      debugPrint('isPhoneVerified: ${error.message}');
      return false;
    } catch (error) {
      debugPrint('isPhoneVerified: $error');
      return false;
    }
  }

  Future<WhatsAppOtpSendResult> sendOtp(String storagePhone) async {
    final phone = toWhatsAppDigits(storagePhone);
    try {
      final response = await _client.functions.invoke(
        'send-whatsapp-otp',
        body: {'phone': phone},
      );
      final data = _asMap(response.data);
      if (response.status >= 200 && response.status < 300) {
        return WhatsAppOtpSendResult.ok(
          phone: phone,
          resendAfterSeconds: _int(data['resend_after_seconds'], 60),
          expiresInSeconds: _int(data['expires_in_seconds'], 900),
        );
      }
      return WhatsAppOtpSendResult.fail(
        code: '${data['error'] ?? 'send_failed'}',
        message: '${data['details'] ?? data['error'] ?? 'تعذر إرسال كود واتساب'}',
        retryAfterSeconds: _int(data['retry_after_seconds'], 0),
        status: response.status,
      );
    } on FunctionException catch (error) {
      final details = _asMap(error.details);
      return WhatsAppOtpSendResult.fail(
        code: '${details['error'] ?? 'function_error'}',
        message:
            '${details['details'] ?? error.reasonPhrase ?? 'تعذر إرسال كود واتساب'}',
        retryAfterSeconds: _int(details['retry_after_seconds'], 0),
        status: error.status,
      );
    } catch (error) {
      return WhatsAppOtpSendResult.fail(
        code: 'network_error',
        message: '$error',
      );
    }
  }

  Future<WhatsAppOtpVerifyResult> verifyOtp({
    required String storagePhone,
    required String code,
    String? userId,
  }) async {
    final phone = toWhatsAppDigits(storagePhone);
    final digits = code.replaceAll(RegExp(r'\D'), '');
    try {
      final response = await _client.functions.invoke(
        'verify-whatsapp-otp',
        body: {
          'phone': phone,
          'code': digits,
          if (userId != null && userId.isNotEmpty) 'user_id': userId,
        },
      );
      final data = _asMap(response.data);
      if (response.status >= 200 && response.status < 300) {
        return WhatsAppOtpVerifyResult.ok(phone: phone);
      }
      return WhatsAppOtpVerifyResult.fail(
        code: '${data['error'] ?? 'verify_failed'}',
        message: '${data['details'] ?? data['error'] ?? 'كود غير صحيح'}',
        attemptsLeft: data['attempts_left'] is num
            ? (data['attempts_left'] as num).toInt()
            : null,
      );
    } on FunctionException catch (error) {
      final details = _asMap(error.details);
      return WhatsAppOtpVerifyResult.fail(
        code: '${details['error'] ?? 'function_error'}',
        message:
            '${details['details'] ?? error.reasonPhrase ?? 'تعذر التحقق من الكود'}',
        attemptsLeft: details['attempts_left'] is num
            ? (details['attempts_left'] as num).toInt()
            : null,
      );
    } catch (error) {
      return WhatsAppOtpVerifyResult.fail(
        code: 'network_error',
        message: '$error',
      );
    }
  }

  static Map<String, dynamic> _asMap(Object? raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return {};
  }

  static int _int(Object? value, int fallback) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? fallback;
  }
}

class WhatsAppOtpSendResult {
  const WhatsAppOtpSendResult._({
    required this.ok,
    this.phone,
    this.message,
    this.code,
    this.resendAfterSeconds = 60,
    this.expiresInSeconds = 900,
    this.retryAfterSeconds = 0,
    this.status,
  });

  factory WhatsAppOtpSendResult.ok({
    required String phone,
    required int resendAfterSeconds,
    required int expiresInSeconds,
  }) =>
      WhatsAppOtpSendResult._(
        ok: true,
        phone: phone,
        resendAfterSeconds: resendAfterSeconds,
        expiresInSeconds: expiresInSeconds,
      );

  factory WhatsAppOtpSendResult.fail({
    required String code,
    required String message,
    int retryAfterSeconds = 0,
    int? status,
  }) =>
      WhatsAppOtpSendResult._(
        ok: false,
        code: code,
        message: message,
        retryAfterSeconds: retryAfterSeconds,
        status: status,
      );

  final bool ok;
  final String? phone;
  final String? message;
  final String? code;
  final int resendAfterSeconds;
  final int expiresInSeconds;
  final int retryAfterSeconds;
  final int? status;
}

class WhatsAppOtpVerifyResult {
  const WhatsAppOtpVerifyResult._({
    required this.ok,
    this.phone,
    this.message,
    this.code,
    this.attemptsLeft,
  });

  factory WhatsAppOtpVerifyResult.ok({required String phone}) =>
      WhatsAppOtpVerifyResult._(ok: true, phone: phone);

  factory WhatsAppOtpVerifyResult.fail({
    required String code,
    required String message,
    int? attemptsLeft,
  }) =>
      WhatsAppOtpVerifyResult._(
        ok: false,
        code: code,
        message: message,
        attemptsLeft: attemptsLeft,
      );

  final bool ok;
  final String? phone;
  final String? message;
  final String? code;
  final int? attemptsLeft;
}
