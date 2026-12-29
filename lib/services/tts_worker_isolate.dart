import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

/// Result of synthesizing a single chunk of text.
class SynthesizedChunk {
  final Float32List samples;
  final int sampleRate;

  const SynthesizedChunk({required this.samples, required this.sampleRate});
}

/// Abstract synthesis backend so [TtsEngine] can run native FFI in a background
/// isolate in production and be mocked cleanly in unit tests.
abstract class TtsSynthesisBackend {
  Future<int> initialize({
    required String modelPath,
    required String tokensPath,
    required String dataDir,
  });

  Future<SynthesizedChunk> generateChunk({
    required String text,
    required int speakerId,
    required double speed,
  });

  Future<bool> writeWave({
    required String filename,
    required Float32List samples,
    required int sampleRate,
  });

  Future<void> disposeModel();

  Future<void> shutdown();
}

/// Dedicated background isolate backend that owns the native [sherpa_onnx.OfflineTts]
/// handle for its entire lifetime. The native pointer is created, used, and freed
/// exclusively inside this isolate and is never shared across isolates.
class IsolateTtsBackend implements TtsSynthesisBackend {
  Isolate? _isolate;
  SendPort? _workerSendPort;
  ReceivePort? _responsePort;
  StreamSubscription<dynamic>? _responseSub;
  final Map<int, Completer<Map<String, dynamic>>> _pending = {};
  int _nextRequestId = 1;
  Future<void>? _spawning;

  Future<void> _ensureWorker() async {
    if (_workerSendPort != null) return;
    if (_spawning != null) {
      await _spawning;
      return;
    }

    final completer = Completer<void>();
    _spawning = completer.future;

    try {
      final handshakePort = ReceivePort();
      _isolate = await Isolate.spawn(_workerEntryPoint, handshakePort.sendPort);

      final workerPort = await handshakePort.first as SendPort;
      handshakePort.close();

      _responsePort = ReceivePort();
      _responseSub = _responsePort!.listen((message) {
        if (message is Map<String, dynamic>) {
          final id = message['id'] as int?;
          if (id != null) {
            final pending = _pending.remove(id);
            pending?.complete(message);
          }
        }
      });

      _workerSendPort = workerPort;
      completer.complete();
    } catch (e, st) {
      completer.completeError(e, st);
      rethrow;
    } finally {
      _spawning = null;
    }
  }

  Future<Map<String, dynamic>> _send(Map<String, dynamic> payload) async {
    await _ensureWorker();
    final id = _nextRequestId++;
    final completer = Completer<Map<String, dynamic>>();
    _pending[id] = completer;

    _workerSendPort!.send({
      ...payload,
      'id': id,
      'replyTo': _responsePort!.sendPort,
    });

    final response = await completer.future;
    if (response['ok'] != true) {
      throw Exception(response['error'] ?? 'Unknown TTS isolate error');
    }
    return response;
  }

  @override
  Future<int> initialize({
    required String modelPath,
    required String tokensPath,
    required String dataDir,
  }) async {
    final res = await _send({
      'cmd': 'init',
      'modelPath': modelPath,
      'tokensPath': tokensPath,
      'dataDir': dataDir,
    });
    return res['numSpeakers'] as int? ?? 1;
  }

  @override
  Future<SynthesizedChunk> generateChunk({
    required String text,
    required int speakerId,
    required double speed,
  }) async {
    final res = await _send({
      'cmd': 'generate',
      'text': text,
      'speakerId': speakerId,
      'speed': speed,
    });
    final transferable = res['samples'] as TransferableTypedData;
    final bytes = transferable.materialize();
    final samples = bytes.asFloat32List();
    final sampleRate = res['sampleRate'] as int;
    return SynthesizedChunk(samples: samples, sampleRate: sampleRate);
  }

  @override
  Future<bool> writeWave({
    required String filename,
    required Float32List samples,
    required int sampleRate,
  }) async {
    final res = await _send({
      'cmd': 'writeWave',
      'filename': filename,
      'samples': TransferableTypedData.fromList([samples]),
      'sampleRate': sampleRate,
    });
    return res['written'] as bool? ?? false;
  }

  @override
  Future<void> disposeModel() async {
    if (_workerSendPort == null) return;
    try {
      await _send({'cmd': 'dispose'});
    } catch (_) {
      // Worker may already be shutting down.
    }
  }

  @override
  Future<void> shutdown() async {
    await disposeModel();
    await _responseSub?.cancel();
    _responseSub = null;
    _responsePort?.close();
    _responsePort = null;
    _workerSendPort = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    for (final c in _pending.values) {
      if (!c.isCompleted) {
        c.completeError(StateError('TTS worker shut down'));
      }
    }
    _pending.clear();
  }
}

void _workerEntryPoint(SendPort mainHandshakePort) {
  final receivePort = ReceivePort();
  mainHandshakePort.send(receivePort.sendPort);

  bool bindingsInitialized = false;
  sherpa_onnx.OfflineTts? tts;

  receivePort.listen((dynamic message) {
    if (message is! Map<String, dynamic>) return;
    final id = message['id'] as int;
    final replyTo = message['replyTo'] as SendPort;
    final cmd = message['cmd'] as String;

    try {
      switch (cmd) {
        case 'init':
          if (!bindingsInitialized) {
            sherpa_onnx.initBindings();
            bindingsInitialized = true;
          }
          tts?.free();
          tts = null;

          final vits = sherpa_onnx.OfflineTtsVitsModelConfig(
            model: message['modelPath'] as String,
            tokens: message['tokensPath'] as String,
            dataDir: message['dataDir'] as String,
            lexicon: '',
          );
          final modelConfig = sherpa_onnx.OfflineTtsModelConfig(
            vits: vits,
            kokoro: sherpa_onnx.OfflineTtsKokoroModelConfig(),
            numThreads: 2,
            debug: false,
            provider: 'cpu',
          );
          final config = sherpa_onnx.OfflineTtsConfig(
            model: modelConfig,
            maxNumSenetences: 2,
          );
          tts = sherpa_onnx.OfflineTts(config);
          replyTo.send({
            'id': id,
            'ok': true,
            'numSpeakers': tts!.numSpeakers,
          });

        case 'generate':
          if (tts == null) {
            throw StateError('TTS engine not initialized in worker isolate');
          }
          final text = message['text'] as String;
          final speakerId = message['speakerId'] as int;
          final speed = (message['speed'] as num).toDouble();
          final genConfig = sherpa_onnx.OfflineTtsGenerationConfig(
            sid: speakerId,
            speed: speed,
            silenceScale: 0.2,
          );
          final audio = tts!.generateWithConfig(text: text, config: genConfig);
          replyTo.send({
            'id': id,
            'ok': true,
            'samples': TransferableTypedData.fromList([audio.samples]),
            'sampleRate': audio.sampleRate,
          });

        case 'writeWave':
          if (!bindingsInitialized) {
            sherpa_onnx.initBindings();
            bindingsInitialized = true;
          }
          final filename = message['filename'] as String;
          final transferable = message['samples'] as TransferableTypedData;
          final samples = transferable.materialize().asFloat32List();
          final sampleRate = message['sampleRate'] as int;
          final ok = sherpa_onnx.writeWave(
            filename: filename,
            samples: samples,
            sampleRate: sampleRate,
          );
          replyTo.send({'id': id, 'ok': true, 'written': ok});

        case 'dispose':
          tts?.free();
          tts = null;
          replyTo.send({'id': id, 'ok': true});

        default:
          replyTo.send({'id': id, 'ok': false, 'error': 'Unknown command: $cmd'});
      }
    } catch (e) {
      replyTo.send({'id': id, 'ok': false, 'error': e.toString()});
    }
  });
}
