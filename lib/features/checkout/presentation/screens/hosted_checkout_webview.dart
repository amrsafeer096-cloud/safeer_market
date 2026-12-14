import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../../../core/theme/app_palette.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../subscriptions/domain/subscription.dart';

/// Result popped from [HostedCheckoutWebView].
class HostedCheckoutResult {
  const HostedCheckoutResult({
    required this.completed,
    this.resultIndicator,
    this.cancelled = false,
  });

  final bool completed;
  final String? resultIndicator;
  final bool cancelled;
}

/// Loads MPGS Hosted Checkout (`Checkout.showPaymentPage`) inside a WebView
/// and intercepts the return URL for [resultIndicator].
class HostedCheckoutWebView extends StatefulWidget {
  const HostedCheckoutWebView({
    super.key,
    required this.checkout,
  });

  final OnlineCardCheckout checkout;

  @override
  State<HostedCheckoutWebView> createState() => _HostedCheckoutWebViewState();
}

class _HostedCheckoutWebViewState extends State<HostedCheckoutWebView> {
  late final WebViewController _controller;
  var _loading = true;
  var _finished = false;

  @override
  void initState() {
    super.initState();
    final html = _hostedCheckoutHtml(widget.checkout);
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (request) {
            if (_handleReturnUrl(request.url)) {
              return NavigationDecision.prevent;
            }
            return NavigationDecision.navigate;
          },
          onPageStarted: (url) {
            if (_handleReturnUrl(url)) return;
            if (mounted) setState(() => _loading = true);
          },
          onPageFinished: (url) {
            if (_handleReturnUrl(url)) return;
            if (mounted) setState(() => _loading = false);
          },
          onWebResourceError: (error) {
            final url = error.url;
            if (url != null && _handleReturnUrl(url)) return;
          },
        ),
      )
      ..loadHtmlString(html, baseUrl: widget.checkout.gatewayUrl);
  }

  bool _handleReturnUrl(String rawUrl) {
    if (_finished) return true;
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return false;

    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final path = uri.path.toLowerCase();
    final full = rawUrl.toLowerCase();
    final isCustomScheme = scheme != 'http' &&
        scheme != 'https' &&
        scheme != 'about' &&
        scheme != 'data' &&
        scheme.isNotEmpty;
    final isPaymentResult = scheme == 'io.supabase.safeermarket' ||
        host == 'payment-result' ||
        path.contains('payment-result') ||
        full.contains('payment-result') ||
        uri.queryParameters.containsKey('resultIndicator') ||
        uri.queryParameters.containsKey('resultindicator');

    if (!isCustomScheme && !isPaymentResult) return false;

    final params = <String, String>{
      for (final e in uri.queryParameters.entries)
        e.key.toLowerCase(): e.value,
    };
    final status = (params['status'] ?? '').toLowerCase();
    if (status == 'cancelled' || status == 'cancel') {
      _finish(HostedCheckoutResult(completed: false, cancelled: true));
      return true;
    }

    final indicator =
        params['resultindicator'] ?? params['result_indicator'];
    final successRaw = (params['success'] ?? params['status'] ?? '').toLowerCase();
    final explicitFail = successRaw == 'false' ||
        successRaw == 'failed' ||
        successRaw == '0' ||
        successRaw == 'declined';

    if (explicitFail && (indicator == null || indicator.isEmpty)) {
      _finish(const HostedCheckoutResult(completed: false));
      return true;
    }

    _finish(HostedCheckoutResult(
      completed: true,
      resultIndicator: indicator,
    ));
    return true;
  }

  void _finish(HostedCheckoutResult result) {
    if (_finished || !mounted) return;
    _finished = true;
    Navigator.of(context).pop(result);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      backgroundColor: context.palette.surface,
      appBar: AppBar(
        title: Text(l10n.paymentCardTitle),
        leading: IconButton(
          tooltip: l10n.close,
          icon: const Icon(Icons.close_rounded),
          onPressed: () => _finish(
            const HostedCheckoutResult(completed: false, cancelled: true),
          ),
        ),
      ),
      body: Stack(
        children: [
          WebViewWidget(controller: _controller),
          if (_loading) const Center(child: CircularProgressIndicator()),
        ],
      ),
    );
  }
}

String _hostedCheckoutHtml(OnlineCardCheckout checkout) {
  final jsUrl = checkout.checkoutJsUrl
      .replaceAll('\\', '\\\\')
      .replaceAll("'", r"\'");
  final sessionId = checkout.sessionId
      .replaceAll('\\', '\\\\')
      .replaceAll("'", r"\'");
  final txId = checkout.transactionId
      .replaceAll('\\', '\\\\')
      .replaceAll("'", r"\'");
  final returnBase = 'https://safeer-market.web.app/payment-result';

  return '''
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Card payment</title>
  <script
    src="$jsUrl"
    data-error="errorCallback"
    data-cancel="cancelCallback"
    data-complete="completeCallback"></script>
  <script>
    function go(params) {
      var q = [];
      q.push('transaction_id=' + encodeURIComponent('$txId'));
      for (var k in params) {
        if (params.hasOwnProperty(k) && params[k] != null) {
          q.push(encodeURIComponent(k) + '=' + encodeURIComponent(params[k]));
        }
      }
      window.location.href = '$returnBase?' + q.join('&');
    }
    function errorCallback(error) {
      go({ status: 'failed', success: 'false' });
    }
    function cancelCallback() {
      go({ status: 'cancelled' });
    }
    function completeCallback(resultIndicator) {
      go({ resultIndicator: resultIndicator, success: 'true' });
    }
    function start() {
      try {
        Checkout.configure({ session: { id: '$sessionId' } });
        Checkout.showPaymentPage();
      } catch (e) {
        errorCallback(e);
      }
    }
    if (document.readyState === 'complete') start();
    else window.addEventListener('load', start);
  </script>
</head>
<body style="font-family: sans-serif; text-align: center; padding: 48px;">
  <p>جاري التحويل إلى صفحة الدفع…</p>
</body>
</html>
''';
}
