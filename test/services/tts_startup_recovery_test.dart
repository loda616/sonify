import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sonify/core/constants/constants.dart';
import 'package:sonify/core/constants/models_directory.dart';
import 'package:sonify/core/errors/exceptions.dart';
import 'package:sonify/services/audio_storage_service.dart';
import 'package:sonify/services/tts_engine.dart';
import 'package:sonify/services/tts_service.dart';
import 'package:sonify/services/tts_worker_isolate.dart';

class _Paths extends PathProviderPlatform {
  final Directory root;
  _Paths(this.root);
  @override
  Future<String> getApplicationSupportPath() async => root.path;
}

class _Backend extends Fake implements TtsSynthesisBackend {
  final File marker;
  _Backend(this.marker);
  int calls = 0;
  @override
  Future<void> disposeModel() async {}

  @override
  Future<int> initialize({
    required String modelPath,
    required String tokensPath,
    required String dataDir,
  }) async {
    calls++;
    expect(await marker.exists(), isTrue);
    final tokens = await File(tokensPath).readAsString();
    expect(tokens, startsWith('  3\n'));
    expect(tokens, contains('\n3 133\n'));
    expect(tokens, isNot(contains('\r')));
    expect(await File('$dataDir/fr_dict').length(), greaterThan(0));
    expect(await File('$dataDir/lang/sem/ar').length(), greaterThan(0));
    return 1;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Windows token rows preserve space ID 3 and digit 3 ID 133', () async {
    final root = await Directory.systemTemp.createTemp('sonify_tokens_');
    addTearDown(() => root.delete(recursive: true));
    final tokens = File('${root.path}/tokens.txt');
    await tokens.writeAsString('  3\r\n! 4\r\n3 133\r\n');
    await TtsEngine.preparePiperTokens(tokens);
    expect(await tokens.readAsString(), '  3\n! 4\n3 133\n');
  });

  test('duplicate tokens are rejected before reaching Sherpa', () async {
    final root = await Directory.systemTemp.createTemp('sonify_duplicate_');
    addTearDown(() => root.delete(recursive: true));
    final tokens = File('${root.path}/tokens.txt');
    await tokens.writeAsString('  3\n3 0\n3 133\n');
    await expectLater(
      TtsEngine.preparePiperTokens(tokens),
      throwsA(isA<TtsInitializationException>()),
    );
  });
  test(
    'Interrupted native startup waits for Retry and repairs the bundled voice',
    () async {
      final old = PathProviderPlatform.instance;
      final root = await Directory.systemTemp.createTemp('sonify_recovery_');
      addTearDown(() async {
        PathProviderPlatform.instance = old;
        await root.delete(recursive: true);
      });
      PathProviderPlatform.instance = _Paths(root);
      final marker = File('${root.path}/.sonify_native_init_v3');
      final backend = _Backend(marker);
      TTSService service() => TTSService(
        engine: TtsEngine(backend: backend),
        storage: AudioStorageService(),
        autoLoadDefaultModel: false,
      );
      SharedPreferences.setMockInitialValues({});
      await service().ensureInitialized();
      expect(await marker.exists(), isFalse);

      final phonemes = File('${root.path}/espeak-ng-data/phontab');
      final original = await phonemes.readAsBytes();
      await phonemes.writeAsBytes(List.filled(original.length, 0));
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        AppConstants.storageKeyDefaultModelId,
        'en_US-lessac-medium',
      );
      await marker.writeAsString('interrupted');
      final retry = service();
      await expectLater(
        retry.ensureInitialized(),
        throwsA(isA<TtsInitializationException>()),
      );
      expect(backend.calls, 1);
      expect(await marker.exists(), isTrue);
      await retry.reinitialize();
      expect(backend.calls, 2);
      expect(await marker.exists(), isFalse);
      expect(await phonemes.readAsBytes(), original);
      expect(
        prefs.getString(AppConstants.storageKeyDefaultModelId),
        ModelsDirectory.defaultBundledModel.id,
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test(
    'Incomplete eSpeak directory fails before native initialization',
    () async {
      const dir = 'assets/tts-model/vits-piper-ar_JO-kareem-medium';
      await expectLater(
        TtsEngine.validateVoiceFiles(
          modelPath: '$dir/ar_JO-kareem-medium.onnx',
          tokensPath: '$dir/tokens.txt',
          dataDir: dir,
          arabic: true,
        ),
        throwsA(
          isA<TtsInitializationException>().having(
            (e) => e.message,
            'message',
            contains('phondata'),
          ),
        ),
      );
    },
  );
}
