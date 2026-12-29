import 'package:get_it/get_it.dart';

import 'package:sonify/services/audio_storage_service.dart';
import 'package:sonify/services/model_downloader_service.dart';
import 'package:sonify/services/tts_engine.dart';
import 'package:sonify/services/tts_service.dart';

final sl = GetIt.instance;

/// Registers app-lifetime service singletons synchronously.
///
/// Ownership: `GetIt` (`sl`) owns the lifecycle of these singletons for the
/// lifetime of the application. `Provider` exposes `TTSService` and
/// `ModelDownloaderService` via `ChangeNotifierProvider.value` without taking
/// disposal ownership.
void initServiceLocatorSync() {
  if (!sl.isRegistered<AudioStorageService>()) {
    sl.registerLazySingleton<AudioStorageService>(() => AudioStorageService());
  }
  if (!sl.isRegistered<TtsEngine>()) {
    sl.registerLazySingleton<TtsEngine>(() => TtsEngine());
  }
  if (!sl.isRegistered<ModelDownloaderService>()) {
    sl.registerLazySingleton<ModelDownloaderService>(
      () => ModelDownloaderService(),
    );
  }
  if (!sl.isRegistered<TTSService>()) {
    sl.registerLazySingleton<TTSService>(
      () => TTSService(
        engine: sl(),
        storage: sl(),
      ),
    );
  }
}

/// Backwards-compatible async wrapper around [initServiceLocatorSync].
Future<void> initServiceLocator() async {
  initServiceLocatorSync();
}
