import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/network/supabase_providers.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_palette.dart';
import '../../data/whatsapp_otp_service.dart';

/// Opens the WhatsApp OTP bottom sheet. Returns `true` when verified.
Future<bool> showWhatsAppOtpSheet(
  BuildContext context, {
  required String storagePhone,
  String? userId,
}) async {
  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    isDismissible: false,
    enableDrag: false,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
      child: _WhatsAppOtpSheet(
        storagePhone: storagePhone,
        userId: userId,
      ),
    ),
  );
  return result == true;
}

class _WhatsAppOtpSheet extends ConsumerStatefulWidget {
  const _WhatsAppOtpSheet({
    required this.storagePhone,
    this.userId,
  });

  final String storagePhone;
  final String? userId;

  @override
  ConsumerState<_WhatsAppOtpSheet> createState() => _WhatsAppOtpSheetState();
}

class _WhatsAppOtpSheetState extends ConsumerState<_WhatsAppOtpSheet> {
  final _codeController = TextEditingController();
  final _focus = FocusNode();
  Timer? _timer;
  var _secondsLeft = 0;
  var _sending = false;
  var _verifying = false;
  var _sentOnce = false;
  String? _error;
  String? _info;

  WhatsAppOtpService get _service =>
      WhatsAppOtpService(ref.read(supabaseClientProvider));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _sendCode(auto: true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _codeController.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _startCooldown(int seconds) {
    _timer?.cancel();
    setState(() => _secondsLeft = seconds);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_secondsLeft <= 1) {
        t.cancel();
        setState(() => _secondsLeft = 0);
      } else {
        setState(() => _secondsLeft -= 1);
      }
    });
  }

  Future<void> _sendCode({bool auto = false}) async {
    if (_sending || (_secondsLeft > 0 && !auto)) return;
    setState(() {
      _sending = true;
      _error = null;
      if (!auto) _info = null;
    });
    final result = await _service.sendOtp(widget.storagePhone);
    if (!mounted) return;
    setState(() => _sending = false);
    if (result.ok) {
      setState(() {
        _sentOnce = true;
        _info = 'تم إرسال كود التحقق عبر واتساب';
      });
      _startCooldown(result.resendAfterSeconds);
      _focus.requestFocus();
      return;
    }
    if (result.code == 'rate_limited' && result.retryAfterSeconds > 0) {
      _startCooldown(result.retryAfterSeconds);
      setState(() {
        _sentOnce = true;
        _error = result.message;
      });
      return;
    }
    setState(() => _error = result.message);
  }

  Future<void> _verify() async {
    final code = _codeController.text.replaceAll(RegExp(r'\D'), '');
    if (code.length != 6) {
      setState(() => _error = 'أدخل الكود المكوّن من 6 أرقام');
      return;
    }
    if (_verifying) return;
    setState(() {
      _verifying = true;
      _error = null;
    });
    final result = await _service.verifyOtp(
      storagePhone: widget.storagePhone,
      code: code,
      userId: widget.userId,
    );
    if (!mounted) return;
    setState(() => _verifying = false);
    if (result.ok) {
      Navigator.of(context).pop(true);
      return;
    }
    final left = result.attemptsLeft;
    setState(() {
      _error = left == null
          ? result.message
          : '${result.message} (متبقي $left محاولات)';
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final display = WhatsAppOtpService.toWhatsAppDigits(widget.storagePhone);
    final busy = _sending || _verifying;

    return Material(
      color: palette.card,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.black26,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                const Icon(Icons.chat_rounded, color: Color(0xFF25D366)),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'تأكيد رقم الواتساب',
                    style: TextStyle(fontWeight: FontWeight.w900, fontSize: 18),
                  ),
                ),
                IconButton(
                  tooltip: 'إلغاء',
                  onPressed: busy ? null : () => Navigator.pop(context, false),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              'أدخلنا الكود المرسل على واتساب إلى',
              style: TextStyle(color: palette.muted, height: 1.4),
            ),
            const SizedBox(height: 4),
            Text(
              '+$display',
              textDirection: TextDirection.ltr,
              style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const Key('whatsapp-otp-code'),
              controller: _codeController,
              focusNode: _focus,
              keyboardType: TextInputType.number,
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w900,
                letterSpacing: 8,
              ),
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(6),
              ],
              decoration: const InputDecoration(
                hintText: '••••••',
                counterText: '',
              ),
              maxLength: 6,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
                if (_codeController.text.replaceAll(RegExp(r'\D'), '').length ==
                    6) {
                  _verify();
                }
              },
              onSubmitted: (_) => _verify(),
            ),
            if (_info != null) ...[
              const SizedBox(height: 8),
              Text(
                _info!,
                style: const TextStyle(
                  color: AppColors.success,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: const TextStyle(
                  color: AppColors.secondary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton(
              key: const Key('whatsapp-otp-confirm'),
              onPressed: busy ? null : _verify,
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
                backgroundColor: const Color(0xFF128C7E),
              ),
              child: _verifying
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: Colors.white,
                      ),
                    )
                  : const Text(
                      'تأكيد الكود ومتابعة الطلب',
                      style: TextStyle(fontWeight: FontWeight.w900),
                    ),
            ),
            const SizedBox(height: 8),
            TextButton(
              key: const Key('whatsapp-otp-resend'),
              onPressed: (_sending || _secondsLeft > 0) ? null : () => _sendCode(),
              child: _sending
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(
                      _secondsLeft > 0
                          ? 'إعادة الإرسال بعد $_secondsLeft ث'
                          : (_sentOnce
                              ? 'إعادة إرسال الكود عبر واتساب'
                              : 'إرسال كود واتساب'),
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
