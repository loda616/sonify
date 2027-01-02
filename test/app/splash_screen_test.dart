import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sonify/app/splash_screen.dart';
import 'package:sonify/core/widgets/sound_wave_animation.dart';
import 'package:sonify/core/themes/theme_config.dart';
import 'package:sonify/core/models/remote_model.dart';
import 'package:sonify/l10n/app_localizations.dart';
import 'package:sonify/services/audio_storage_service.dart';
import 'package:sonify/services/model_downloader_service.dart';
import 'package:sonify/services/tts_engine.dart';
import 'package:sonify/services/tts_service.dart';

class _NoopAdapter implements ModelDownloadAdapter {
  @override
  Stream<ModelDownloadEvent> get events => const Stream.empty();
  @override
  Future<void> configureNotifications() async {}
  @override
  Future<void> requestNotificationPermissionIfNeeded() async {}
  @override
  Future<bool> enqueue({
    required RemoteModel model,
    required String directory,
  }) async => true;
  @override
  Future<void> cancel(String modelId) async {}
  @override
  Future<Set<String>> activeModelIds() async => {};
}

class _InMemoryDownloader extends ModelDownloaderService {
  int initCalls = 0;
  int reinitCalls = 0;

  _InMemoryDownloader() : super(adapter: _NoopAdapter());

  @override
  Future<void> initialize() async {
    initCalls++;
  }

  @override
  Future<void> reinitialize() async {
    reinitCalls++;
  }
}

class _ControllableEngine extends TtsEngine {
  int setModelCalls = 0;
  Object? nextError;
  Completer<void>? blockNextSetModel;

  @override
  bool get isInitialized => setModelCalls > 0 && nextError == null;

  @override
  Future<void> dispose() async {}

  @override
  Future<void> setModel(String directoryName, {required bool isBundled}) async {
    setModelCalls++;
    if (blockNextSetModel != null) {
      final c = blockNextSetModel!;
      blockNextSetModel = null;
      await c.future;
    }
    if (nextError != null) {
      final err = nextError!;
      nextError = null;
      throw err;
    }
  }

  @override
  Future<void> shutdown() async {}
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    'SplashScreen shows plain-language error, single-flight retry calls reinitialize and navigates home',
    (tester) async {
      final engine =
          _ControllableEngine()
            ..nextError = const FileSystemException('Disk copy failed');
      final ttsService = TTSService(
        engine: engine,
        storage: AudioStorageService(),
        autoLoadDefaultModel: false,
      );
      final downloader = _InMemoryDownloader();

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SplashScreen(
            ttsServiceOverride: ttsService,
            downloaderOverride: downloader,
            homeBuilder: (_) => const Scaffold(body: Text('HOME_READY')),
          ),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Keep device details out of the user-facing message
      expect(find.text('Your voice could not start.'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(engine.setModelCalls, 1);
      expect(downloader.initCalls, 1);

      await tester.pump(const Duration(milliseconds: 350));
      expect(_wave(tester).alive, 0);
      // Block retry to verify single-flight behavior
      final retryBlocker = Completer<void>();
      engine.blockNextSetModel = retryBlocker;

      await tester.tap(find.text('Try again'));
      await tester.pump();
      // Retry button disappears while in-flight, and only 1 reinitialize is queued
      expect(find.text('Try again'), findsNothing);
      expect(downloader.reinitCalls, 1);
      expect(engine.setModelCalls, 2);

      await tester.pump(const Duration(milliseconds: 650));
      expect(_wave(tester).alive, 1);
      expect(_wave(tester).formation, 1);
      retryBlocker.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('HOME_READY'), findsOneWidget);
      expect(ttsService.isEngineInitialized, isTrue);

      ttsService.dispose();
      downloader.dispose();
    },
  );

  for (final dark in [false, true]) {
    testWidgets('fast launch opens Home immediately (dark: $dark)', (
      tester,
    ) async {
      final done = Completer<void>();
      await tester.pumpWidget(
        MaterialApp(
          theme: dark ? getDarkTheme() : getLightTheme(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SplashScreen(
            onInitializeOverride: () => done.future,
            homeBuilder: (_) => const Scaffold(body: Text('Home')),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 210));
      expect(_wave(tester).formation, 0);
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
        sonifyNavy,
      );
      done.complete();
      await tester.pump();
      await tester.pump();
      expect(find.text('Home'), findsOneWidget);
      expect(find.text('Ready'), findsNothing);
      await tester.pump(const Duration(milliseconds: 410));
      await tester.pump();
      expect(find.byType(SplashScreen), findsNothing);
      expect(
        Theme.of(tester.element(find.text('Home'))).brightness,
        dark ? Brightness.dark : Brightness.light,
      );
    });
  }

  for (final ar in [false, true]) {
    testWidgets('voice preparation, progress and slow startup (Arabic: $ar)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({'voice_prepared': !ar});
      final pending = Completer<void>();
      final engine = _ControllableEngine()..blockNextSetModel = pending;
      final service = TTSService(
        engine: engine,
        storage: AudioStorageService(),
        autoLoadDefaultModel: false,
      );
      final downloader = _InMemoryDownloader();
      addTearDown(service.dispose);
      addTearDown(downloader.dispose);
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(ar ? 'ar' : 'en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder:
              (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(2),
                  disableAnimations: ar,
                ),
                child: child!,
              ),
          home: SplashScreen(
            ttsServiceOverride: service,
            downloaderOverride: downloader,
            homeBuilder: (_) => const Scaffold(body: Text('Home')),
          ),
        ),
      );
      await tester.pump();
      engine.copyProgress.value = .37;
      await tester.pump(const Duration(milliseconds: 420));
      expect(_wave(tester).formation, ar ? equals(1) : inExclusiveRange(0, 1));
      expect(_wave(tester).progress, .37);
      expect(_wave(tester).rtl, ar);
      await tester.pump(const Duration(milliseconds: 800));
      expect(
        find.text(ar ? 'صوتك، من غير إنترنت.' : 'Your voice, offline.'),
        findsOneWidget,
      );
      expect(
        find.text(
          ar
              ? 'بنجهّز صوتك من غير إنترنت. ده بيحصل أول مرة بس.'
              : 'Preparing your voice…',
        ),
        findsOneWidget,
      );
      final center = tester.getCenter(find.text('Sonify'));
      if (ar) expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pump(const Duration(seconds: 3));
      expect(
        find.text(ar ? 'لسه بنجهّز صوتك…' : 'Still preparing your voice…'),
        findsOneWidget,
      );
      expect(tester.getCenter(find.text('Sonify')), center);
      expect(tester.takeException(), isNull);
      pending.complete();
      await tester.pump();
      await tester.pump();
      expect(find.text(ar ? 'جاهز' : 'Ready'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('Home'), findsOneWidget);
    });
  }
}

SonifyWavePainter _wave(WidgetTester tester) =>
    tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((w) => w.painter)
        .whereType<SonifyWavePainter>()
        .single;
