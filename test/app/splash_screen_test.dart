import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sonify/app/splash_screen.dart';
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
  }) async =>
      true;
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
      'SplashScreen shows stage-specific error, single-flight retry calls reinitialize and navigates home',
      (tester) async {
    final engine = _ControllableEngine()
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

    // Asset copy stage error message shown
    expect(
      find.text('Could not prepare voice files on device storage. Tap Retry.'),
      findsOneWidget,
    );
    expect(find.text('Retry'), findsOneWidget);
    expect(engine.setModelCalls, 1);
    expect(downloader.initCalls, 1);

    // Block retry to verify single-flight behavior
    final retryBlocker = Completer<void>();
    engine.blockNextSetModel = retryBlocker;

    await tester.tap(find.text('Retry'));
    await tester.pump();
    // Retry button disappears while in-flight, and only 1 reinitialize is queued
    expect(find.text('Retry'), findsNothing);
    expect(downloader.reinitCalls, 1);
    expect(engine.setModelCalls, 2);

    retryBlocker.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('HOME_READY'), findsOneWidget);
    expect(ttsService.isEngineInitialized, isTrue);

    ttsService.dispose();
    downloader.dispose();
  });
}
