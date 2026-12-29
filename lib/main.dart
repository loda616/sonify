import 'dart:async';
import 'dart:ui';

import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'app/splash_screen.dart';
import 'core/di/service_locator.dart';
import 'core/themes/theme_config.dart';
import 'features/settings/presentation/screens/model_manager_screen.dart';
import 'features/theme/presentation/providers/theme_provider.dart';
import 'l10n/app_localizations.dart';
import 'services/model_downloader_service.dart';
import 'services/tts_service.dart';

/// Global navigator key for deep navigation from notifications.
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

void main() {
  runZonedGuarded(
    () {
      WidgetsFlutterBinding.ensureInitialized();

      FlutterError.onError = (FlutterErrorDetails details) {
        FlutterError.presentError(details);
        debugPrint('FlutterError: ${details.exceptionAsString()}');
      };

      PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
        debugPrint('Uncaught platform error: $error');
        return true;
      };

      unawaited(
        SystemChrome.setEnabledSystemUIMode(
          SystemUiMode.manual,
          overlays: [SystemUiOverlay.top, SystemUiOverlay.bottom],
        ).catchError((Object e) {
          debugPrint('SystemChrome init error: $e');
        }),
      );

      // Register DI singletons synchronously (no heavy I/O before runApp).
      // Heavy initialization (TTS engine asset copy, model downloader recovery,
      // temp cleanup) runs behind SplashScreen with visible loading & retry UI.
      initServiceLocatorSync();

      // Ownership note: GetIt (`sl`) owns app-lifetime singletons (`TTSService`,
      // `ModelDownloaderService`); Provider exposes them with `.value` without
      // taking disposal ownership. `ThemeProvider` is created and owned by Provider.
      runApp(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
            ChangeNotifierProvider.value(value: sl<TTSService>()),
            ChangeNotifierProvider.value(value: sl<ModelDownloaderService>()),
          ],
          child: const MyApp(),
        ),
      );
    },
    (Object error, StackTrace stack) {
      // Log to debugPrint only (privacy policy promises no analytics/crash reporting).
      debugPrint('Uncaught zone error: $error');
    },
  );
}

class MyApp extends StatefulWidget {
  final Widget? home;

  const MyApp({super.key, this.home});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  @override
  void initState() {
    super.initState();
    try {
      FileDownloader().registerCallbacks(
        taskNotificationTapCallback: _onNotificationTap,
      );
    } catch (e) {
      debugPrint('Notification callback registration skipped: $e');
    }
  }

  void _onNotificationTap(Task task, NotificationType notificationType) {
    final navigator = navigatorKey.currentState;
    if (navigator != null) {
      navigator.push(
        MaterialPageRoute(builder: (_) => const ModelManagerScreen()),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<ThemeProvider>(
      builder: (context, themeProvider, child) {
        return MaterialApp(
          navigatorKey: navigatorKey,
          title: 'Sonify',
          debugShowCheckedModeBanner: false,
          theme: getLightTheme(),
          darkTheme: getDarkTheme(),
          themeMode:
              themeProvider.isDarkMode ? ThemeMode.dark : ThemeMode.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: widget.home ?? const SplashScreen(),
        );
      },
    );
  }
}
