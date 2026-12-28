import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/audio/app_sound_service.dart';
import 'services/voice_notification_service.dart';
import 'core/l10n/l10n.dart';
import 'core/network/realtime_session.dart';
import 'core/notifications/fcm_token_sync.dart';
import 'core/notifications/system_alerts_service.dart';
import 'core/providers/locale_provider.dart';
import 'core/providers/settings_providers.dart';
import 'core/routing/app_router.dart';
import 'core/theme/app_scroll_behavior.dart';
import 'core/theme/app_theme.dart';
import 'features/notifications/presentation/providers/notifications_providers.dart';
import 'features/profile/presentation/providers/profile_providers.dart';
import 'features/subscriptions/presentation/providers/subscription_providers.dart';

class SafeerMarketApp extends ConsumerWidget {
  const SafeerMarketApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(appRouterProvider);
    final locale = ref.watch(localeProvider);
    final themeMode = ref.watch(themeModeProvider);
    L10n.setLocale(locale);
    ref
      ..watch(settingsPersistenceProvider)
      ..watch(completeOnboardingOnAuthProvider)
      // Keeps Realtime's JWT fresh on token refresh and tab/app resume.
      ..watch(realtimeAuthSyncProvider)
      ..watch(fcmTokenSyncProvider)
      ..watch(fcmSignOutCleanupProvider)
      ..watch(driverTopicSyncProvider)
      ..watch(profileSyncProvider)
      ..watch(subscriptionAutoRefreshProvider)
      ..watch(systemAlertsBootstrapProvider)
      ..watch(customerSystemAlertsProvider)
      // Reads the plan on start and on sign-in, without rebuilding the app
      // when it changes.
      ..listen(subscriptionProvider, (_, __) {});

    return Listener(
      behavior: HitTestBehavior.translucent,
      // Unlock Web Audio on the first tap/click anywhere in the app.
      onPointerDown: (_) {
        if (kIsWeb) {
          AppSoundService.instance.unlock();
          VoiceNotificationService.instance.unlock();
        }
      },
      child: MaterialApp.router(
        onGenerateTitle: (context) => AppLocalizations.of(context)!.appTitle,
        debugShowCheckedModeBanner: false,
        scrollBehavior: const AppScrollBehavior(),
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: themeMode,
        locale: locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        routerConfig: router,
      ),
    );
  }
}
