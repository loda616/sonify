import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sonify/core/errors/exceptions.dart';
import 'package:sonify/core/utils/text_chunker.dart';
import 'package:sonify/services/tts_worker_isolate.dart';

class TtsEngine {
  final TtsSynthesisBackend _backend;

  bool _isInitialized = false;
  bool _assetsCopied = false;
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
            await _copyModelAssets(_currentModelDir);
            _assetsCopied = true;
          }
          final appDir = await getApplicationSupportDirectory();
          modelRootPath = p.join(appDir.path, _currentModelDir);
        } else {
          final appDir = await getApplicationSupportDirectory();
          await _ensureSharedEspeakData(appDir.path);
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
        final onnxFiles = allFiles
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

        String tokensPath = p.join(modelFileDir.path, _tokensFile);
        if (!await File(tokensPath).exists()) {
          const preferredNames = ['tokens.txt', 'lexicon.txt', 'bpe.vocab'];
          final dirFiles = await modelFileDir.list().toList();
          final txtFiles = dirFiles
              .whereType<File>()
              .where(
                (f) => f.path.endsWith('.txt') || f.path.endsWith('.vocab'),
              )
              .toList();
          File? bestMatch;
          for (final name in preferredNames) {
            bestMatch = txtFiles.cast<File?>().firstWhere(
              (f) => f != null && p.basename(f.path).toLowerCase() == name,
              orElse: () => null,
            );
            if (bestMatch != null) break;
          }
          bestMatch ??= txtFiles.isNotEmpty ? txtFiles.first : null;
          if (bestMatch != null) {
            tokensPath = bestMatch.path;
          }
        }

        String dataDir = p.join(modelRootPath, _espeakDataDir);
        if (!await Directory(dataDir).exists()) {
          dataDir = p.join(modelFileDir.path, _espeakDataDir);
        }
        if (!await Directory(dataDir).exists()) {
          final appDir = await getApplicationSupportDirectory();
          final sharedEspeakDir = p.join(appDir.path, 'espeak-ng-data');
          if (await Directory(sharedEspeakDir).exists()) {
            dataDir = sharedEspeakDir;
          } else {
            if (kDebugMode) {
              debugPrint('WARNING: espeak-ng-data not found. TTS may fail.');
            }
          }
        }

        _cachedModelPath = modelPath;
        _cachedTokensPath = tokensPath;
        _cachedDataDir = dataDir;
      }

      try {
        _numSpeakers = await _backend.initialize(
          modelPath: _cachedModelPath!,
          tokensPath: _cachedTokensPath!,
          dataDir: _cachedDataDir!,
        );
      } catch (e) {
        if (_isCurrentModelBundled) {
          if (kDebugMode) {
            debugPrint('Model load failed, attempting re-copy: $e');
          }
          _assetsCopied = false;
          await _copyModelAssets(_currentModelDir);
          _numSpeakers = await _backend.initialize(
            modelPath: _cachedModelPath!,
            tokensPath: _cachedTokensPath!,
            dataDir: _cachedDataDir!,
          );
        } else {
          rethrow;
        }
      }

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
      final outputPath = p.join(
        tempDir.path,
        'sonify_${_newId()}.wav',
      );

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

  Future<void> _copyModelAssets(String modelFolder) async {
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
    int copiedCount = 0;
    int skippedCount = 0;

    await _ensureSharedEspeakData(appDir.path);

    final futures = <Future>[];
    for (final assetPath in modelAssets) {
      futures.add(
        _copySingleAsset(assetPath, appDir.path).then((copied) {
          if (copied) {
            copiedCount++;
          } else {
            skippedCount++;
          }
        }),
      );
    }
    await Future.wait(futures);

    if (kDebugMode) {
      debugPrint(
        'Copied $copiedCount/${modelAssets.length} model files ($skippedCount skipped)',
      );
    }
  }

  Future<void> _ensureSharedEspeakData(String appDirPath) async {
    final sharedEspeakDir = Directory(p.join(appDirPath, 'espeak-ng-data'));
    final sharedEspeakLangDir = Directory(
      p.join(appDirPath, 'espeak-ng-data', 'lang'),
    );
    if (!await sharedEspeakDir.exists() ||
        !await sharedEspeakLangDir.exists()) {
      if (kDebugMode) {
        debugPrint('Copying shared espeak-ng-data (missing or incomplete)...');
      }
      await _copySharedEspeakData(appDirPath);
    }
  }

  Future<void> _copySharedEspeakData(String appDirPath) async {
    _cachedAssetManifest ??= await AssetManifest.loadFromAssetBundle(
      rootBundle,
    );

    final allAssets = _cachedAssetManifest!.listAssets();
    final espeakAssets =
        allAssets.where((a) => a.startsWith('$_sharedEspeakPath/')).toList();

    if (espeakAssets.isEmpty) {
      if (kDebugMode) {
        debugPrint('WARNING: Shared espeak-ng-data not found in assets');
      }
      return;
    }

    final futures = <Future>[];
    for (final assetPath in espeakAssets) {
      final relativePath = assetPath.substring('assets/'.length);
      final targetPath = p.join(appDirPath, relativePath);
      final targetFile = File(targetPath);

      futures.add(
        rootBundle.load(assetPath).then((data) async {
          if (await targetFile.exists() &&
              targetFile.lengthSync() == data.lengthInBytes) {
            return;
          }
          final bytes = data.buffer.asUint8List();
          await targetFile.create(recursive: true);
          await targetFile.writeAsBytes(bytes);
        }),
      );
    }
    await Future.wait(futures);
    if (kDebugMode) {
      debugPrint('Copied shared espeak-ng-data (${espeakAssets.length} files)');
    }
  }

  Future<bool> _copySingleAsset(String assetPath, String appDirPath) async {
    final relativePath = assetPath.substring('$_assetPrefix/'.length);
    final targetPath = p.join(appDirPath, relativePath);
    final targetFile = File(targetPath);

    final data = await rootBundle.load(assetPath);

    if (await targetFile.exists() &&
        targetFile.lengthSync() == data.lengthInBytes) {
      return false;
    }

    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    await targetFile.create(recursive: true);
    await targetFile.writeAsBytes(bytes);
    return true;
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
