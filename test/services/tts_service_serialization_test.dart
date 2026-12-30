import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sonify/core/constants/constants.dart';
import 'package:sonify/core/constants/models_directory.dart';
import 'package:sonify/core/errors/exceptions.dart';
import 'package:sonify/core/utils/text_chunker.dart';
import 'package:sonify/services/audio_storage_service.dart';
import 'package:sonify/services/tts_engine.dart';
import 'package:sonify/services/tts_service.dart';

class FakeTtsEngine extends TtsEngine {
  final List<String> events = [];
  bool _initialized = false;
  bool failNextSetModel = false;
  String? failForModelDir;
  Completer<void>? blockGenerateCompleter;
  Completer<void>? blockSetModelCompleter;
  int chunksToEmit = 3;
  int setModelCalls = 0;
  int generateCalls = 0;

  @override
  bool get isInitialized => _initialized;

  @override
  int get numSpeakers => 1;

  @override
  Future<void> initialize() async {
    events.add('init');
    _initialized = true;
  }

  @override
  Future<void> dispose() async {
    events.add('dispose');
    _initialized = false;
  }

  @override
  Future<void> setModel(String directoryName, {required bool isBundled}) async {
    setModelCalls++;
    events.add('setModel:start:$directoryName');
    if (blockSetModelCompleter != null) {
      await blockSetModelCompleter!.future;
    }
    if (failNextSetModel || failForModelDir == directoryName) {
      failNextSetModel = false;
      events.add('setModel:fail:$directoryName');
      throw ModelNotFoundException('Missing model $directoryName');
    }
    _initialized = true;
    events.add('setModel:done:$directoryName');
  }

  @override
  Future<String> generateSpeech(
    String text, {
    int speakerId = 0,
    double speed = 1.0,
    void Function(int currentChunk, int totalChunks)? onChunkProgress,
    CancellationToken? cancelToken,
  }) async {
    generateCalls++;
    events.add('generate:start:$text');
    for (int i = 1; i <= chunksToEmit; i++) {
      if (cancelToken?.isCancelled == true) {
        events.add('generate:cancelled:$text');
        throw const TtsCancelledException();
      }
      onChunkProgress?.call(i, chunksToEmit);
      if (i == 1 && blockGenerateCompleter != null) {
        final c = blockGenerateCompleter!;
        blockGenerateCompleter = null;
        await c.future;
      } else {
        await Future<void>.delayed(Duration.zero);
      }
      if (cancelToken?.isCancelled == true) {
        events.add('generate:cancelled:$text');
        throw const TtsCancelledException();
      }
    }
    events.add('generate:done:$text');
    return '/tmp/fake_$text.wav';
  }

  @override
  Future<void> shutdown() async {}
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('TTSService token cancellation & stale finally (Task 21)', () {
    test('reports chunk progress and returns to idle on completion', () async {
      final engine = FakeTtsEngine()..chunksToEmit = 3;
      final service = TTSService(
        engine: engine,
        storage: AudioStorageService(),
        autoLoadDefaultModel: false,
      );

      final seenProgress = <String>[];
      service.addListener(() {
        if (service.isGenerating && service.totalChunks > 0) {
          seenProgress.add('${service.currentChunk}/${service.totalChunks}');
        }
      });

      final path = await service.generateSpeech('Hello');
      expect(path, '/tmp/fake_Hello.wav');
      expect(seenProgress, ['1/3', '2/3', '3/3']);
      expect(service.isGenerating, isFalse);
      expect(service.currentChunk, 0);
      expect(service.totalChunks, 0);
      service.dispose();
    });

    test('queued-cancelled generation never executes native generation', () async {
      final switchBlocker = Completer<void>();
      final engine = FakeTtsEngine()..blockSetModelCompleter = switchBlocker;
      final service = TTSService(
        engine: engine,
        storage: AudioStorageService(),
        autoLoadDefaultModel: false,
      );

      final kareem = ModelsDirectory.defaultBundledModel;
      final switchFuture = service.setActiveModel(kareem);
      await Future<void>.delayed(Duration.zero);

      // Enqueue generation A behind the blocked switch, then immediately stop A
      final genAFuture = service.generateSpeech('QueuedA');
      await service.stop();

      // Unblock the switch so the queue reaches A
      switchBlocker.complete();
      await switchFuture;

      await expectLater(genAFuture, throwsA(isA<TtsCancelledException>()));
      expect(engine.generateCalls, 0);
      expect(engine.events, isNot(contains('generate:start:QueuedA')));
      expect(service.isGenerating, isFalse);
      service.dispose();
    });

    test('stop A then immediately start B: stale finally of A never clears B state', () async {
      final blockA = Completer<void>();
      final engine = FakeTtsEngine()
        ..chunksToEmit = 2
        ..blockGenerateCompleter = blockA;
      final service = TTSService(
        engine: engine,
        storage: AudioStorageService(),
        autoLoadDefaultModel: false,
      );

      final genAFuture = service.generateSpeech('GenA');
      await Future<void>.delayed(Duration.zero);
      expect(service.isGenerating, isTrue);

      // Stop A and immediately start B while A is still finishing its blocked chunk
      await service.stop();
      final blockB = Completer<void>();
      engine.blockGenerateCompleter = blockB;
      final genBFuture = service.generateSpeech('GenB');
      expect(service.isGenerating, isTrue);

      // Let A unwind and run its finally block
      blockA.complete();
      await expectLater(genAFuture, throwsA(isA<TtsCancelledException>()));

      // B MUST still be marked generating! A's late finally must not touch B!
      expect(service.isGenerating, isTrue);

      blockB.complete();
      final resultB = await genBFuture;
      expect(resultB, '/tmp/fake_GenB.wav');
      expect(service.isGenerating, isFalse);
      service.dispose();
    });
  });

  group('TTSService serialization & queued initialize (Tasks 15 & 22)', () {
    test('initialize queued before generate runs first and duplicate initialize is a no-op', () async {
      final engine = FakeTtsEngine();
      final service = TTSService(
        engine: engine,
        storage: AudioStorageService(),
        autoLoadDefaultModel: false,
      );

      await Future.wait([
        service.ensureInitialized(),
        service.ensureInitialized(),
        service.generateSpeech('First'),
      ]);

      // Second ensureInitialized coalesced / no-op: only 1 setModel call
      expect(engine.setModelCalls, 1);
      final initDone = engine.events.indexWhere((e) => e.startsWith('setModel:done:'));
      final genStart = engine.events.indexOf('generate:start:First');
      expect(initDone, greaterThanOrEqualTo(0));
      expect(genStart, greaterThan(initDone));

      // Calling ensureInitialized again after already loaded is a no-op
      await service.ensureInitialized();
      expect(engine.setModelCalls, 1);
      service.dispose();
    });

    test('initialize-after-switch loads the switched model', () async {
      final engine = FakeTtsEngine();
      final service = TTSService(
        engine: engine,
        storage: AudioStorageService(),
        autoLoadDefaultModel: false,
      );

      final lessac = ModelsDirectory.catalog[1];
      await service.setActiveModel(lessac);
      await service.ensureInitialized();

      expect(service.activeModel.id, lessac.id);
      expect(engine.setModelCalls, 1);
      service.dispose();
    });

    test('concurrent setActiveModel calls resolve strictly in order and end on last model', () async {
      final engine = FakeTtsEngine();
      final service = TTSService(
        engine: engine,
        storage: AudioStorageService(),
        autoLoadDefaultModel: false,
      );

      final kareem = ModelsDirectory.catalog[0];
      final lessac = ModelsDirectory.catalog[1];
      final ryan = ModelsDirectory.catalog[2];

      await Future.wait([
        service.setActiveModel(lessac),
        service.setActiveModel(ryan),
        service.setActiveModel(kareem),
      ]);

      expect(service.activeModel.id, kareem.id);
      expect(engine.events, [
        'setModel:start:${lessac.directoryName}',
        'setModel:done:${lessac.directoryName}',
        'setModel:start:${ryan.directoryName}',
        'setModel:done:${ryan.directoryName}',
        'setModel:start:${kareem.directoryName}',
        'setModel:done:${kareem.directoryName}',
      ]);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AppConstants.storageKeyDefaultModelId), kareem.id);
      service.dispose();
    });

    test('failed setActiveModel leaves previous model and prefs unchanged', () async {
      final engine = FakeTtsEngine();
      final service = TTSService(
        engine: engine,
        storage: AudioStorageService(),
        autoLoadDefaultModel: false,
      );

      final kareem = ModelsDirectory.defaultBundledModel;
      final lessac = ModelsDirectory.catalog[1];

      await service.setActiveModel(kareem);
      engine.failForModelDir = lessac.directoryName;

      await expectLater(
        service.setActiveModel(lessac),
        throwsA(isA<ModelNotFoundException>()),
      );

      expect(service.activeModel.id, kareem.id);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(AppConstants.storageKeyDefaultModelId), kareem.id);

      final output = await service.generateSpeech('StillWorks');
      expect(output, '/tmp/fake_StillWorks.wav');
      service.dispose();
    });
  });
}
