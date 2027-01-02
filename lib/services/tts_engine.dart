import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sonify/core/constants/constants.dart';
import 'package:sonify/core/errors/exceptions.dart';
import 'package:sonify/core/utils/text_chunker.dart';
import 'package:sonify/services/asset_copy_manager.dart';
import 'package:sonify/services/tts_worker_isolate.dart';

class TtsEngine {
  final TtsSynthesisBackend _backend;

  /// Progress (0.0 to 1.0) of first-launch bundled asset copy, or `null` when idle.
  final ValueNotifier<double?> copyProgress = ValueNotifier<double?>(null);

  bool _isInitialized = false;
  bool _assetsCopied = false;
  bool _repairRequested = false;
  bool _interrupted = false;
  bool get interruptedInitialization => _interrupted;

  /// Only the serialized, user-initiated retry should bypass the marker.
  void requestAssetRepair() {
    _repairRequested = true;
  }

  int _numSpeakers = 0;

  /// Lock to prevent concurrent initialization — replaces busy-wait polling
  Completer<void>? _initLock;

  // ──── Cached paths for faster subsequent initializations ────
  String? _cachedModelPath;
  String? _cachedTokensPath;
  String? _cachedDataDir;

  // ──── Cached asset manifest ────
  static AssetManifest? _cachedAssetManifest;
  static final Map<String, List<String>> _cachedModelAssets = {};

  // ──── Model Configuration ────
  static const String _tokensFile = 'tokens.txt';
  static const String _espeakDataDir = 'espeak-ng-data';
  static const String _assetPrefix = 'assets/tts-model';
  static const String _sharedEspeakPath = 'assets/espeak-ng-data';

  String _currentModelDir = 'vits-piper-ar_JO-kareem-medium';
  bool _isCurrentModelBundled = true;

  TtsEngine({TtsSynthesisBackend? backend})
    : _backend = backend ?? IsolateTtsBackend();

  bool get isInitialized => _isInitialized;
  int get numSpeakers => _numSpeakers;

  /// Changes the active model. If [isBundled] is true, expects it in assets/.
  /// Otherwise expects it in downloaded_models directory.
  /// Callers should serialize this against [generateSpeech] (see [TTSService]).
  Future<void> setModel(String directoryName, {required bool isBundled}) async {
    if (_currentModelDir == directoryName &&
        _isCurrentModelBundled == isBundled &&
        _isInitialized) {
      return;
    }

    final previousModelDir = _currentModelDir;
    final previousBundled = _isCurrentModelBundled;
    final previousAssetsCopied = _assetsCopied;

    _currentModelDir = directoryName;
    _isCurrentModelBundled = isBundled;
    _assetsCopied = false;
    _cachedModelPath = null;
    _cachedTokensPath = null;
    _cachedDataDir = null;

    await dispose();
    try {
      await initialize();
    } catch (_) {
      // Restore previous model metadata so subsequent operations can recover.
      _currentModelDir = previousModelDir;
      _isCurrentModelBundled = previousBundled;
      _assetsCopied = previousAssetsCopied;
      _cachedModelPath = null;
      _cachedTokensPath = null;
      _cachedDataDir = null;
      rethrow;
    }
  }

  /// Initialize the engine. Safe to call multiple times.
  /// First call copies model assets to disk (~3-10 sec on first launch).
  Future<void> initialize() async {
    if (_isInitialized) return;

    if (_initLock != null) {
      await _initLock!.future;
      return;
    }

    _initLock = Completer<void>();
    try {
      final appDir = await getApplicationSupportDirectory();
      final marker = File(p.join(appDir.path, '.sonify_native_init_v3'));
      final repair = _repairRequested;
      _repairRequested = false;
      // Native exit(-1) terminates all isolates without running finally.
      if (!repair && await marker.exists()) {
        _interrupted = true;
        throw const TtsInitializationException(
          'Speech startup was interrupted',
        );
      }
      if (repair) {
        _assetsCopied = false;
        _cachedModelPath = _cachedTokensPath = _cachedDataDir = null;
      }
      if (_cachedModelPath != null &&
          _cachedTokensPath != null &&
          _cachedDataDir != null) {
        if (kDebugMode) {
          debugPrint('Using cached paths for model: $_currentModelDir');
        }
      } else {
        String modelRootPath;
        if (_isCurrentModelBundled) {
          if (!_assetsCopied) {
            await _copyModelAssets(_currentModelDir, forceCopy: repair);
            _assetsCopied = true;
          }
          modelRootPath = p.join(appDir.path, _currentModelDir);
        } else {
          try {
            await _ensureSharedEspeakData(appDir.path, forceCopy: repair);
          } finally {
            copyProgress.value = null;
          }
          modelRootPath = p.join(
            appDir.path,
            'downloaded_models',
            _currentModelDir,
          );
        }

        final modelDir = Directory(modelRootPath);
        if (!await modelDir.exists()) {
          throw ModelNotFoundException(
            'Model directory not found at: $modelRootPath',
          );
        }

        final allFiles = await modelDir.list(recursive: true).toList();
        final onnxFiles =
            allFiles
                .whereType<File>()
                .where((f) => f.path.endsWith('.onnx'))
                .toList();
        if (onnxFiles.isEmpty) {
          throw ModelNotFoundException(
            'No .onnx model file found in: $modelRootPath',
          );
        }
        final modelPath = onnxFiles.first.path;
        final modelFileDir = Directory(p.dirname(modelPath));

        _cachedModelPath = modelPath;
        _cachedTokensPath = p.join(modelFileDir.path, _tokensFile);
        // A partial directory in a downloaded archive must not shadow the
        // shared eSpeak bundle used by all supported voices.
        _cachedDataDir = p.join(appDir.path, _espeakDataDir);
      }

      await validateVoiceFiles(
        modelPath: _cachedModelPath!,
        tokensPath: _cachedTokensPath!,
        dataDir: _cachedDataDir!,
        arabic: _isCurrentModelBundled,
      );
      await marker.writeAsString(_currentModelDir, flush: true);
      try {
        _numSpeakers = await _backend.initialize(
          modelPath: _cachedModelPath!,
          tokensPath: _cachedTokensPath!,
          dataDir: _cachedDataDir!,
        );
      } finally {
        await marker.delete();
      }
      _interrupted = false;
      _isInitialized = true;
      if (kDebugMode) {
        debugPrint('TTS Engine ready: $_numSpeakers speaker(s)');
      }
    } catch (e) {
      _isInitialized = false;
      if (kDebugMode) debugPrint('TTS Engine init failed: $e');
      if (e is SonifyException) rethrow;
      throw TtsInitializationException('$e');
    } finally {
      _initLock?.complete();
      _initLock = null;
    }
  }

  /// Generate speech audio from [text] on the background worker isolate.
  /// Long text is split into sentence/paragraph chunks with optional progress
  /// reporting and cooperative cancellation via [cancelToken].
  /// Returns the file path of the generated WAV file.
  Future<String> generateSpeech(
    String text, {
    int speakerId = 0,
    double speed = 1.0,
    void Function(int currentChunk, int totalChunks)? onChunkProgress,
    CancellationToken? cancelToken,
  }) async {
    await initialize();

    if (!_isInitialized) {
      throw const TtsInitializationException('Engine not available');
    }

    final chunks = splitIntoChunks(text);
    if (chunks.isEmpty) {
      throw const TtsGenerationException('Text cannot be empty');
    }

    try {
      final int validSpeakerId = speakerId.clamp(
        0,
        max<int>(0, _numSpeakers - 1),
      );

      final chunkSamples = <Float32List>[];
      int sampleRate = 0;

      for (int i = 0; i < chunks.length; i++) {
        if (cancelToken?.isCancelled == true) {
          throw const TtsCancelledException();
        }

        onChunkProgress?.call(i + 1, chunks.length);

        final audio = await _backend.generateChunk(
          text: chunks[i],
          speakerId: validSpeakerId,
          speed: speed,
        );

        // Discard mid-chunk result if cancelled while native call was running.
        if (cancelToken?.isCancelled == true) {
          throw const TtsCancelledException();
        }

        if (audio.samples.isNotEmpty) {
          chunkSamples.add(audio.samples);
          sampleRate = audio.sampleRate;
        }
      }

      if (chunkSamples.isEmpty || sampleRate <= 0) {
        throw const TtsGenerationException('No audio generated');
      }

      if (cancelToken?.isCancelled == true) {
        throw const TtsCancelledException();
      }

      final combinedSamples = _combineSamples(chunkSamples, sampleRate);

      final tempDir = await getTemporaryDirectory();
      final outputPath = p.join(tempDir.path, 'sonify_${_newId()}.wav');

      final ok = await _backend.writeWave(
        filename: outputPath,
        samples: combinedSamples,
        sampleRate: sampleRate,
      );

      if (cancelToken?.isCancelled == true) {
        try {
          final file = File(outputPath);
          if (await file.exists()) await file.delete();
        } catch (_) {}
        throw const TtsCancelledException();
      }

      if (!ok) {
        throw const TtsGenerationException('Failed to write WAV file');
      }

      return outputPath;
    } catch (e) {
      if (e is SonifyException) rethrow;
      throw TtsGenerationException('Generation failed: $e');
    }
  }

  Float32List _combineSamples(List<Float32List> parts, int sampleRate) {
    if (parts.length == 1) return parts.first;
    // Insert a brief 120ms pause between chunks so sentences sound natural.
    final pauseSamples = (sampleRate * 0.12).round();
    int totalLength = 0;
    for (int i = 0; i < parts.length; i++) {
      totalLength += parts[i].length;
      if (i < parts.length - 1) totalLength += pauseSamples;
    }
    final result = Float32List(totalLength);
    int offset = 0;
    for (int i = 0; i < parts.length; i++) {
      result.setRange(offset, offset + parts[i].length, parts[i]);
      offset += parts[i].length;
      if (i < parts.length - 1) offset += pauseSamples;
    }
    return result;
  }

  static Future<void> validateVoiceFiles({
    required String modelPath,
    required String tokensPath,
    required String dataDir,
    required bool arabic,
  }) async {
    final model = File(modelPath);
    if (!await model.exists() || await model.length() <= 10 * 1024 * 1024) {
      throw const TtsInitializationException(
        'Missing or truncated model asset',
      );
    }
    final tokens = File(tokensPath);
    await preparePiperTokens(tokens);
    for (final name in [
      'phondata',
      'phonindex',
      'phontab',
      'intonations',
      'en_dict',
      'lang/gmw/en',
      'lang/gmw/en-US',
      if (arabic) ...['ar_dict', 'lang/sem/ar'],
    ]) {
      final file = File(p.join(dataDir, name));
      if (!await file.exists() || await file.length() == 0) {
        throw TtsInitializationException('Missing eSpeak asset: $name');
      }
    }
  }

  /// Android's stream parser treats a trailing CR on the space row as
  /// another field, so "  3" becomes a duplicate of the digit in "3 133".
  /// Preserve leading spaces and only normalize the line endings.
  static Future<void> preparePiperTokens(File file) async {
    if (!await file.exists()) {
      throw const TtsInitializationException('Missing token asset');
    }
    final raw = await file.readAsString();
    final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final seen = <String>{};
    final rows = normalized.split('\n');
    if (rows.last.isEmpty) rows.removeLast();
    for (final row in rows) {
      final separator = row.lastIndexOf(' ');
      final token = separator > 0 ? row.substring(0, separator) : '';
      final id = int.tryParse(row.substring(separator + 1));
      if (id == null ||
          id < 0 ||
          token.isEmpty ||
          (token != ' ' && RegExp(r'\s').hasMatch(token)) ||
          !seen.add(token)) {
        throw const TtsInitializationException(
          'Invalid or duplicate token asset',
        );
      }
    }
    if (!seen.contains(' ')) {
      throw const TtsInitializationException('Missing space token asset');
    }
    if (normalized != raw) {
      final temp = File('${file.path}.lf.tmp');
      await temp.writeAsString(normalized, flush: true);
      await temp.rename(file.path);
    }
  }

  AssetCopyManager _createCopyManager() => AssetCopyManager(
    // Refresh even same-sized files once after upgrading the speech bundle.
    appVersion: '${AppConstants.appVersion}-piper-lf-v3',
    loadAssetData: (assetPath) => rootBundle.load(assetPath),
  );

  Future<void> _copyModelAssets(
    String modelFolder, {
    required bool forceCopy,
  }) async {
    _cachedAssetManifest ??= await AssetManifest.loadFromAssetBundle(
      rootBundle,
    );

    _cachedModelAssets.putIfAbsent(modelFolder, () {
      final allAssets = _cachedAssetManifest!.listAssets();
      return allAssets
          .where((a) => a.startsWith('$_assetPrefix/$modelFolder/'))
          .toList();
    });

    final modelAssets = _cachedModelAssets[modelFolder]!;

    if (modelAssets.isEmpty) {
      throw ModelNotFoundException(
        'No model assets found for $modelFolder in bundle.',
      );
    }

    final appDir = await getApplicationSupportDirectory();
    final copyManager = _createCopyManager();

    try {
      // Keep both copy stages on one continuous scale. These are stage
      // fractions, not byte percentages or estimates of time remaining.
      await _ensureSharedEspeakData(
        appDir.path,
        forceCopy: forceCopy,
        bundled: true,
      );

      final assetMap = <String, String>{
        for (final assetPath in modelAssets)
          assetPath: assetPath.substring('$_assetPrefix/'.length),
      };

      final result = await copyManager.syncAssets(
        targetRootDir: appDir.path,
        scope: 'model_$modelFolder',
        assetToRelativePath: assetMap,
        forceCopy: forceCopy,
        reuseLegacyFiles: false,
        onProgress: (progress) {
          copyProgress.value = .5 + progress / 2;
        },
      );

      if (kDebugMode) {
        debugPrint(
          'Synced ${result.copiedCount}/${modelAssets.length} model files (${result.skippedCount} skipped)',
        );
      }
    } finally {
      copyProgress.value = null;
    }
  }

  Future<void> _ensureSharedEspeakData(
    String appDirPath, {
    required bool forceCopy,
    bool bundled = false,
  }) async {
    _cachedAssetManifest ??= await AssetManifest.loadFromAssetBundle(
      rootBundle,
    );

    final allAssets = _cachedAssetManifest!.listAssets();
    final espeakAssets =
        allAssets.where((a) => a.startsWith('$_sharedEspeakPath/')).toList();

    if (espeakAssets.isEmpty) {
      throw const TtsInitializationException('Missing eSpeak assets');
    }

    final copyManager = _createCopyManager();
    final assetMap = <String, String>{
      for (final assetPath in espeakAssets)
        assetPath: assetPath.substring('assets/'.length),
    };

    final result = await copyManager.syncAssets(
      targetRootDir: appDirPath,
      scope: 'espeak_ng_data',
      assetToRelativePath: assetMap,
      forceCopy: forceCopy,
      reuseLegacyFiles: false,
      onProgress: (progress) {
        copyProgress.value = bundled ? progress / 2 : progress;
      },
    );

    if (kDebugMode &&
        (result.copiedCount > 0 || result.removedOrphansCount > 0)) {
      debugPrint(
        'Synced shared espeak-ng-data (${result.copiedCount} copied, ${result.skippedCount} skipped, ${result.removedOrphansCount} orphans removed)',
      );
    }
  }

  String _newId() =>
      '${DateTime.now().microsecondsSinceEpoch}-${Random().nextInt(1 << 32).toRadixString(16)}';

  /// Release native model resources inside the worker isolate.
  Future<void> dispose() async {
    await _backend.disposeModel();
    _isInitialized = false;
    _numSpeakers = 0;
  }

  /// Terminate the background worker isolate completely.
  Future<void> shutdown() async {
    await _backend.shutdown();
    _isInitialized = false;
    _numSpeakers = 0;
  }
}
