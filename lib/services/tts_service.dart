import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sonify/core/models/audio_file.dart';
import 'package:sonify/core/models/remote_model.dart';
import 'package:sonify/core/constants/models_directory.dart';
import 'package:sonify/core/constants/constants.dart';
import 'package:sonify/core/errors/exceptions.dart';
import 'package:sonify/core/utils/text_chunker.dart';
import 'package:sonify/services/tts_engine.dart';
import 'package:sonify/services/audio_storage_service.dart';

/// Facade that combines TTS generation and audio storage.
///
/// Concurrency & state contract:
/// - All engine operations (`initialize`, `setActiveModel`, `generateSpeech`)
///   execute through a single FIFO serialized queue (`_enqueue`), so the native
///   TTS handle is never mutated or freed while synthesis is in flight.
/// - Calling [setActiveModel] while speech generation is in flight cancels the
///   in-flight generation first via [stop], then queues the model switch behind
///   it so the old model is freed only after the worker finishes/discards the
///   current chunk.
/// - Generation progress ([isGenerating], [currentChunk], [totalChunks]) is
///   exposed via [ChangeNotifier] so UI listeners update per chunk.
class TTSService extends ChangeNotifier {
  final TtsEngine engine;
  final AudioStorageService storage;

  RemoteModel _activeModel = ModelsDirectory.defaultBundledModel;
  RemoteModel get activeModel => _activeModel;

  final Completer<void> _initCompleter = Completer<void>();

  /// Completes when the persisted default model has been loaded.
  Future<void> get initialized => _initCompleter.future;

  // ──── Serialized FIFO operation queue (Task 15) ────
  Future<void> _opQueue = Future<void>.value();

  // ──── Generation progress & cancellation state (Task 14) ────
  CancellationToken? _activeCancelToken;
  bool _isGenerating = false;
  int _currentChunk = 0;
  int _totalChunks = 0;
  bool _disposed = false;

  bool get isGenerating => _isGenerating;
  int get currentChunk => _currentChunk;
  int get totalChunks => _totalChunks;

  TTSService({
    required this.engine,
    required this.storage,
    bool autoLoadDefaultModel = true,
  }) {
    if (autoLoadDefaultModel) {
      _loadDefaultModel();
    } else {
      _initCompleter.complete();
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

  Future<void> _loadDefaultModel() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final modelId = prefs.getString(AppConstants.storageKeyDefaultModelId);
      final defaultModel = ModelsDirectory.defaultBundledModel;
      if (modelId != null) {
        final model = ModelsDirectory.catalog.firstWhere(
          (m) => m.id == modelId,
          orElse: () => defaultModel,
        );
        try {
          await setActiveModel(model);
        } catch (_) {
          // Persisted downloaded voice was removed or unavailable; fall back to bundled voice.
          if (model.id != defaultModel.id) {
            await setActiveModel(defaultModel);
          } else {
            rethrow;
          }
        }
      } else {
        await setActiveModel(defaultModel);
      }
      if (!_initCompleter.isCompleted) _initCompleter.complete();
    } catch (e) {
      if (kDebugMode) debugPrint('Failed to load default model: $e');
      if (!_initCompleter.isCompleted) _initCompleter.completeError(e);
    }
  }

  /// Switches the active TTS model.
  ///
  /// If a generation is currently in flight, it is cancelled first via [stop],
  /// and the switch executes in FIFO order on the serialized operation queue.
  /// If switching fails, [_activeModel] and persisted preferences stay unchanged.
  Future<void> setActiveModel(RemoteModel model) async {
    if (_isGenerating) {
      await stop();
    }

    return _enqueue(() async {
      await engine.setModel(model.directoryName, isBundled: model.isBundled);

      // Persist only after the switch actually succeeded.
      _activeModel = model;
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
    try {
      await initialized;
    } catch (_) {
      if (kDebugMode) {
        debugPrint(
          'Default model init had failed, attempting generation anyway',
        );
      }
    }

    final token = CancellationToken();

    return _enqueue(() async {
      if (token.isCancelled) {
        throw const TtsCancelledException();
      }

      _activeCancelToken = token;
      _isGenerating = true;
      _currentChunk = 0;
      _totalChunks = 0;
      _safeNotifyListeners();

      try {
        int speakerId = 0;
        if (voice != 'Default') {
          final match = RegExp(r'Speaker (\d+)').firstMatch(voice);
          if (match != null) {
            speakerId = (int.tryParse(match.group(1)!) ?? 1) - 1;
          }
        }
        final maxSpeaker = max(0, engine.numSpeakers - 1);
        speakerId = speakerId.clamp(0, maxSpeaker);

        return await engine.generateSpeech(
          text,
          speakerId: speakerId,
          speed: speed,
          cancelToken: token,
          onChunkProgress: (current, total) {
            _currentChunk = current;
            _totalChunks = total;
            _safeNotifyListeners();
          },
        );
      } finally {
        if (identical(_activeCancelToken, token)) {
          _activeCancelToken = null;
          _isGenerating = false;
          _currentChunk = 0;
          _totalChunks = 0;
          _safeNotifyListeners();
        }
      }
    });
  }

  /// Cancels any in-flight speech generation, discards mid-chunk results, and
  /// returns generation state to idle.
  Future<void> stop() async {
    _activeCancelToken?.cancel();
    if (_isGenerating || _currentChunk != 0 || _totalChunks != 0) {
      _isGenerating = false;
      _currentChunk = 0;
      _totalChunks = 0;
      _safeNotifyListeners();
    }
  }

  Future<List<String>> getAvailableVoices() async {
    try {
      await initialized;
    } catch (_) {
      if (kDebugMode) {
        debugPrint(
          'Default model init had failed, attempting voice load anyway',
        );
      }
    }
    return _enqueue(() async {
      await engine.initialize();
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
    _activeCancelToken?.cancel();
    unawaited(engine.shutdown());
    super.dispose();
  }
}
