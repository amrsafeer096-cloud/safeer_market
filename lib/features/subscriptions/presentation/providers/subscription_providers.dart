import 'package:app_links/app_links.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/network/supabase_providers.dart';
import '../../../auth/presentation/providers/auth_providers.dart';
import '../../../profile/presentation/providers/profile_providers.dart';
import '../../data/online_card_payment_service.dart';
import '../../domain/subscription.dart';

final onlineCardPaymentServiceProvider =
    Provider<OnlineCardPaymentService>((ref) {
  return OnlineCardPaymentService(ref.watch(supabaseClientProvider));
});

/// The signed-in user's plan, from `profiles`; free for guests. Kept alive at
/// the app root ([subscriptionAutoRefreshProvider]), so it is read on start,
/// on every sign-in, and again whenever the app comes back to the foreground.
final subscriptionProvider = FutureProvider<Subscription>((ref) async {
  final userId = ref.watch(currentUserProvider.select((user) => user?.id));
  if (userId == null) return Subscription.free;
  return ref.watch(onlineCardPaymentServiceProvider).fetchSubscription(userId);
});

/// Whether the plan in memory is an active paid one (Prime or Pro/VIP).
/// False while it loads, for guests, and when it can't be read.
final hasPaidPlanProvider = Provider<bool>((ref) {
  return ref.watch(subscriptionProvider).valueOrNull?.isFree() == false;
});

/// Re-reads the plan when the app returns to the foreground — e.g. from the
/// card checkout WebView, after settlement may have changed it. Watch once at
/// the app root.
final subscriptionAutoRefreshProvider = Provider<void>((ref) {
  final listener = AppLifecycleListener(
    onResume: () => ref.invalidate(subscriptionProvider),
  );
  ref.onDispose(listener.dispose);
});

/// Reads the plan again from `profiles` (and the profile with it), e.g.
/// right after a payment.
Future<Subscription> refreshSubscription(WidgetRef ref) {
  ref.invalidate(userProfileProvider);
  return ref.refresh(subscriptionProvider.future);
}

/// Whether the signed-in user has an active paid plan. When the plan in
/// memory is free it is read once more first, so a plan settlement set since
/// the last read still counts. False when it can't be read.
Future<bool> hasActivePaidPlan(WidgetRef ref) async {
  try {
    final cached = await ref.read(subscriptionProvider.future);
    if (!cached.isFree()) return true;
    if (!ref.read(isSignedInProvider)) return false;
    return !(await refreshSubscription(ref)).isFree();
  } catch (error) {
    debugPrint('Reading the subscription failed: $error');
    return false;
  }
}

/// Host of the deep link / return URL after Hosted Checkout:
/// io.supabase.safeermarket://payment-result?… or
/// https://safeer-market.web.app/payment-result?…
const paymentReturnHost = 'payment-result';

/// Deep links back from online card checkout.
final paymentReturnLinksProvider = StreamProvider<Uri>((ref) {
  return AppLinks().uriLinkStream.where((uri) =>
      uri.host == paymentReturnHost ||
      uri.path.contains(paymentReturnHost));
});

final paymentPageProvider = Provider<PaymentPage>((ref) => const PaymentPage());

/// Optional in-app browser helper (kept for non-card flows if needed).
class PaymentPage {
  const PaymentPage();

  Future<bool> open(Uri url) {
    final scheme = url.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      return Future<bool>.value(false);
    }
    return launchUrl(url, mode: LaunchMode.inAppBrowserView);
  }

  Future<void> close() async {
    try {
      await closeInAppWebView();
    } catch (_) {}
  }
}
