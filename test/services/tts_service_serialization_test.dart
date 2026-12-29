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
  bool failNextSetModel = false;
  String? failForModelDir;
  Completer<void>? blockGenerateCompleter;
  Completer<void>? blockSetModelCompleter;
  int chunksToEmit = 3;

  @override
  bool get isInitialized => true;

  @override
  int get numSpeakers => 1;

  @override
  Future<void> initialize() async {
    events.add('init');
  }

  @override
  Future<void> setModel(String directoryName, {required bool isBundled}) async {
    events.add('setModel:start:$directoryName');
    if (blockSetModelCompleter != null) {
      await blockSetModelCompleter!.future;
    }
    if (failNextSetModel || failForModelDir == directoryName) {
      failNextSetModel = false;
      events.add('setModel:fail:$directoryName');
      throw ModelNotFoundException('Missing model $directoryName');
    }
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
    events.add('generate:start');
    for (int i = 1; i <= chunksToEmit; i++) {
      if (cancelToken?.isCancelled == true) {
        events.add('generate:cancelled');
        throw const TtsCancelledException();
      }
      onChunkProgress?.call(i, chunksToEmit);
      if (i == 1 && blockGenerateCompleter != null) {
        await blockGenerateCompleter!.future;
      } else {
        await Future<void>.delayed(Duration.zero);
      }
      if (cancelToken?.isCancelled == true) {
        events.add('generate:cancelled');
        throw const TtsCancelledException();
      }
    }
    events.add('generate:done');
    return '/tmp/fake_output.wav';
  }

  @override
  Future<void> shutdown() async {}
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('TTSService cancellation & progress (Task 14)', () {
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

      final path = await service.generateSpeech('Hello world');
      expect(path, '/tmp/fake_output.wav');
      expect(seenProgress, ['1/3', '2/3', '3/3']);
      expect(service.isGenerating, isFalse);
      expect(service.currentChunk, 0);
      expect(service.totalChunks, 0);
      service.dispose();
    });

    test('stop() cancels in-flight generation and returns UI state to idle', () async {
      final engine = FakeTtsEngine()
        ..chunksToEmit = 3
        ..blockGenerateCompleter = Completer<void>();
      final service = TTSService(
        engine: engine,
        storage: AudioStorageService(),
        autoLoadDefaultModel: false,
      );

      final genFuture = service.generateSpeech('Long text');
      await Future<void>.delayed(Duration.zero);
      expect(service.isGenerating, isTrue);

      await service.stop();
      expect(service.isGenerating, isFalse);

      engine.blockGenerateCompleter!.complete();
      await expectLater(genFuture, throwsA(isA<TtsCancelledException>()));
      expect(engine.events, contains('generate:cancelled'));
      service.dispose();
    });
  });

  group('TTSService serialization (Task 15)', () {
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

    test('setActiveModel during generation cancels generation and runs strictly after it', () async {
      final engine = FakeTtsEngine()
        ..blockGenerateCompleter = Completer<void>();
      final service = TTSService(
        engine: engine,
        storage: AudioStorageService(),
        autoLoadDefaultModel: false,
      );

      final lessac = ModelsDirectory.catalog[1];

      final genFuture = service.generateSpeech('Test serialization');
      await Future<void>.delayed(Duration.zero);

      final switchFuture = service.setActiveModel(lessac);
      // Unblock the in-flight chunk so cancellation completes
      engine.blockGenerateCompleter!.complete();

      await expectLater(genFuture, throwsA(isA<TtsCancelledException>()));
      await switchFuture;

      expect(service.activeModel.id, lessac.id);
      final cancelIdx = engine.events.indexOf('generate:cancelled');
      final switchStartIdx =
          engine.events.indexOf('setModel:start:${lessac.directoryName}');
      expect(cancelIdx, greaterThanOrEqualTo(0));
      expect(switchStartIdx, greaterThan(cancelIdx));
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

      // Previous model still generates cleanly
      final output = await service.generateSpeech('Still works');
      expect(output, '/tmp/fake_output.wav');
      service.dispose();
    });
  });
}
