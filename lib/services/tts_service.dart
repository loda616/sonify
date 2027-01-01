import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sonify/core/constants/constants.dart';
import 'package:sonify/core/constants/models_directory.dart';
import 'package:sonify/core/errors/exceptions.dart';
import 'package:sonify/core/models/audio_file.dart';
import 'package:sonify/core/models/remote_model.dart';
import 'package:sonify/core/utils/text_chunker.dart';
import 'package:sonify/services/audio_storage_service.dart';
import 'package:sonify/services/tts_engine.dart';

/// Facade that combines TTS generation and audio storage.
///
/// Concurrency, queue & token lifecycle:
/// - All engine operations (`ensureInitialized`, `reinitialize`,
///   `setActiveModel`, `generateSpeech`, `getAvailableVoices`) execute through
///   a single FIFO serialized queue (`_enqueue`), so the native TTS handle is
///   never mutated or freed while synthesis is in flight.
/// - Generation token lifecycle (Task 21):
///   1. Each `generateSpeech` call allocates a monotonically increasing integer
///      token (`++_generationTokenCounter`) and sets `_currentGenerationToken`
///      to that token along with its own [CancellationToken].
///   2. `stop()` cancels ONLY the token that is current at call time and resets
///      generation UI state through the same `token == _currentGenerationToken`
///      guard.
///   3. When the FIFO queue reaches a queued generation entry whose
///      [CancellationToken] is already cancelled, it skips native synthesis
///      entirely and completes with [TtsCancelledException].
///   4. Every state mutation (progress, completion, error, `finally` cleanup)
///      checks `token == _currentGenerationToken` and is a no-op for stale
///      tokens, so a late `finally` from generation A can never clear
///      generation B's in-progress state.
/// - Calling [setActiveModel] while speech generation is in flight cancels the
///   in-flight generation first via [stop], then queues the model switch behind
///   it so the old model is freed only after the worker finishes/discards the
///   current chunk.
class TTSService extends ChangeNotifier {
  final TtsEngine engine;
  final AudioStorageService storage;

  RemoteModel _activeModel = ModelsDirectory.defaultBundledModel;
  RemoteModel get activeModel => _activeModel;

  /// Progress (0.0 to 1.0) of first-launch bundled asset copy, or `null` when idle.
  ValueListenable<double?> get copyProgress => engine.copyProgress;

  // ──── Serialized FIFO operation queue (Tasks 15 & 22) ────
  Future<void> _opQueue = Future<void>.value();
  bool _isEngineInitialized = false;
  String? _loadedModelId;
  bool _hasExplicitModelSwitch = false;
  Future<void>? _inFlightInit;

  // ──── Generation token & cancellation state (Task 21) ────
  int _generationTokenCounter = 0;
  int _currentGenerationToken = 0;
  final Map<int, CancellationToken> _cancelTokens = {};
  bool _isGenerating = false;
  int _currentChunk = 0;
  int _totalChunks = 0;
  bool _disposed = false;

  bool get isGenerating => _isGenerating;
  int get currentChunk => _currentChunk;
  int get totalChunks => _totalChunks;
  bool get isEngineInitialized => _isEngineInitialized;

  /// Completes when the initial model load finishes.
  Future<void> get initialized => ensureInitialized();

  TTSService({
    required this.engine,
    required this.storage,
    bool autoLoadDefaultModel = true,
  }) {
    if (autoLoadDefaultModel) {
      unawaited(ensureInitialized().catchError((Object _) {}));
    }
  }

  /// Runs [action] strictly after all previously enqueued engine operations.
  Future<T> _enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _opQueue = _opQueue.then((_) async {
      try {
        final result = await action();
        if (!completer.isCompleted) completer.complete(result);
      } catch (e, st) {
        if (!completer.isCompleted) completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  void _safeNotifyListeners() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  void _resetGenerationStateIfCurrent(int token) {
    if (token != _currentGenerationToken) return;
    if (_isGenerating || _currentChunk != 0 || _totalChunks != 0) {
      _isGenerating = false;
      _currentChunk = 0;
      _totalChunks = 0;
      _safeNotifyListeners();
    }
  }

  /// Ensures the engine is initialized for the active (or persisted default)
  /// model through the serialized queue.
  ///
  /// Idempotent: if the active model is already loaded, completes immediately
  /// without reloading. Concurrent calls coalesce into the in-flight init.
  Future<void> ensureInitialized() {
    if (_isEngineInitialized &&
        _loadedModelId == _activeModel.id &&
        engine.isInitialized) {
      return Future<void>.value();
    }
    if (_inFlightInit != null) {
      return _inFlightInit!;
    }

    late final Future<void> initFuture;
    initFuture = _enqueue(() async {
      if (_isEngineInitialized &&
          _loadedModelId == _activeModel.id &&
          engine.isInitialized) {
        return;
      }

      RemoteModel targetModel = _activeModel;
      final defaultModel = ModelsDirectory.defaultBundledModel;

      if (!_hasExplicitModelSwitch) {
        final prefs = await SharedPreferences.getInstance();
        final savedId = prefs.getString(AppConstants.storageKeyDefaultModelId);
        if (savedId != null) {
          targetModel = ModelsDirectory.catalog.firstWhere(
            (m) => m.id == savedId,
            orElse: () => defaultModel,
          );
        }
      }

      try {
        await engine.setModel(
          targetModel.directoryName,
          isBundled: targetModel.isBundled,
        );
        _activeModel = targetModel;
        _loadedModelId = targetModel.id;
        _isEngineInitialized = true;
        _safeNotifyListeners();
      } catch (_) {
        if (engine.interruptedInitialization) rethrow;
        // Persisted downloaded voice unavailable — fall back to bundled default.
        if (targetModel.id != defaultModel.id) {
          await engine.setModel(
            defaultModel.directoryName,
            isBundled: defaultModel.isBundled,
          );
          _activeModel = defaultModel;
          _loadedModelId = defaultModel.id;
          _isEngineInitialized = true;
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(
            AppConstants.storageKeyDefaultModelId,
            defaultModel.id,
          );
          _safeNotifyListeners();
        } else {
          _isEngineInitialized = false;
          _loadedModelId = null;
          rethrow;
        }
      }
    }).whenComplete(() {
      if (identical(_inFlightInit, initFuture)) {
        _inFlightInit = null;
      }
    });

    _inFlightInit = initFuture;
    return initFuture;
  }

  /// Disposes any half-initialized engine and performs a fresh initialization
  /// through the serialized queue (used by startup retry in Task 23).
  Future<void> reinitialize() {
    if (_inFlightInit != null) {
      return _inFlightInit!;
    }

    late final Future<void> retryFuture;
    retryFuture = _enqueue(() async {
      await engine.dispose();
      final recovering = engine.interruptedInitialization;
      engine.requestAssetRepair();
      _isEngineInitialized = false;
      _loadedModelId = null;

      RemoteModel targetModel = _activeModel;
      final defaultModel = ModelsDirectory.defaultBundledModel;

      if (recovering) {
        targetModel = defaultModel;
      } else if (!_hasExplicitModelSwitch) {
        final prefs = await SharedPreferences.getInstance();
        final savedId = prefs.getString(AppConstants.storageKeyDefaultModelId);
        if (savedId != null) {
          targetModel = ModelsDirectory.catalog.firstWhere(
            (m) => m.id == savedId,
            orElse: () => defaultModel,
          );
        }
      }

      try {
        await engine.setModel(
          targetModel.directoryName,
          isBundled: targetModel.isBundled,
        );
        _activeModel = targetModel;
        _loadedModelId = targetModel.id;
        _isEngineInitialized = true;
        if (recovering) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(
            AppConstants.storageKeyDefaultModelId,
            defaultModel.id,
          );
        }
        _safeNotifyListeners();
      } catch (_) {
        if (targetModel.id != defaultModel.id) {
          await engine.setModel(
            defaultModel.directoryName,
            isBundled: defaultModel.isBundled,
          );
          _activeModel = defaultModel;
          _loadedModelId = defaultModel.id;
          _isEngineInitialized = true;
          _safeNotifyListeners();
        } else {
          await engine.dispose();
          _isEngineInitialized = false;
          _loadedModelId = null;
          rethrow;
        }
      }
    }).whenComplete(() {
      if (identical(_inFlightInit, retryFuture)) {
        _inFlightInit = null;
      }
    });

    _inFlightInit = retryFuture;
    return retryFuture;
  }

  /// Switches the active TTS model.
  ///
  /// If a generation is currently in flight or queued, it is cancelled first
  /// via [stop], and the switch executes in FIFO order on the serialized
  /// operation queue. If switching fails, [_activeModel] and persisted
  /// preferences stay unchanged.
  Future<void> setActiveModel(RemoteModel model) async {
    await stop();
    _hasExplicitModelSwitch = true;

    return _enqueue(() async {
      await engine.setModel(model.directoryName, isBundled: model.isBundled);

      // Persist only after the switch actually succeeded.
      _activeModel = model;
      _loadedModelId = model.id;
      _isEngineInitialized = true;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(AppConstants.storageKeyDefaultModelId, model.id);
      _safeNotifyListeners();
    });
  }

  Future<String> generateSpeech(
    String text, {
    String voice = 'Default',
    double speed = 1.0,
  }) async {
    // Allocate a new monotonically increasing token and supersede any older token.
    final int token = ++_generationTokenCounter;
    final cancelToken = CancellationToken();
    _cancelTokens[token] = cancelToken;
    _currentGenerationToken = token;

    _isGenerating = true;
    _currentChunk = 0;
    _totalChunks = 0;
    _safeNotifyListeners();

    return _enqueue(() async {
      try {
        // If cancelled while waiting in the queue, skip native generation completely.
        if (cancelToken.isCancelled || token != _currentGenerationToken) {
          throw const TtsCancelledException();
        }

        // Ensure the active model is initialized inside the same serialized queue.
        if (!_isEngineInitialized ||
            _loadedModelId != _activeModel.id ||
            !engine.isInitialized) {
          await engine.setModel(
            _activeModel.directoryName,
            isBundled: _activeModel.isBundled,
          );
          _loadedModelId = _activeModel.id;
          _isEngineInitialized = true;
        }

        if (cancelToken.isCancelled || token != _currentGenerationToken) {
          throw const TtsCancelledException();
        }

        int speakerId = 0;
        if (voice != 'Default') {
          final match = RegExp(r'Speaker (\d+)').firstMatch(voice);
          if (match != null) {
            speakerId = (int.tryParse(match.group(1)!) ?? 1) - 1;
          }
        }
        final maxSpeaker = max(0, engine.numSpeakers - 1);
        speakerId = speakerId.clamp(0, maxSpeaker);

        final outputPath = await engine.generateSpeech(
          text,
          speakerId: speakerId,
          speed: speed,
          cancelToken: cancelToken,
          onChunkProgress: (current, total) {
            if (token != _currentGenerationToken || cancelToken.isCancelled) {
              return;
            }
            _currentChunk = current;
            _totalChunks = total;
            _safeNotifyListeners();
          },
        );

        if (cancelToken.isCancelled || token != _currentGenerationToken) {
          throw const TtsCancelledException();
        }

        return outputPath;
      } finally {
        _cancelTokens.remove(token);
        // Only reset shared UI state if this token is still the active generation.
        _resetGenerationStateIfCurrent(token);
      }
    });
  }

  /// Cancels ONLY the generation token that is current at call time.
  ///
  /// - If the generation is still queued, it will be skipped when dequeued.
  /// - If it is mid-chunk, the current chunk finishes and its result is discarded.
  /// - Never resets state belonging to a newer generation started afterwards.
  Future<void> stop() async {
    final targetToken = _currentGenerationToken;
    if (targetToken == 0) return;

    _cancelTokens[targetToken]?.cancel();
    _resetGenerationStateIfCurrent(targetToken);
  }

  Future<List<String>> getAvailableVoices() async {
    await ensureInitialized();
    return _enqueue(() async {
      final count = engine.numSpeakers;
      if (count <= 1) return ['Default'];
      return ['Default', ...List.generate(count, (i) => 'Speaker ${i + 1}')];
    });
  }

  Future<bool> saveAudio(String path, String title) =>
      storage.saveAudio(path, title);
  Future<List<AudioFile>> getSavedAudios() => storage.getSavedAudios();
  Future<bool> deleteAudio(String id) => storage.deleteAudio(id);
  Future<bool> renameAudio(String id, String newTitle) =>
      storage.renameAudio(id, newTitle);
  Future<bool> clearAllSavedAudios() => storage.clearAllSavedAudios();
  Future<String> exportAllAudios() => storage.exportAllAudios();
  Future<void> shareAudio(String path, String title) =>
      storage.shareAudio(path, title);

  @override
  void dispose() {
    _disposed = true;
    for (final token in _cancelTokens.values) {
      token.cancel();
    }
    _cancelTokens.clear();
    unawaited(engine.shutdown());
    super.dispose();
  }
}
