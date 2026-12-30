import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sonify/services/asset_copy_manager.dart';

ByteData _toByteData(List<int> bytes) {
  final list = Uint8List.fromList(bytes);
  return ByteData.view(list.buffer, list.offsetInBytes, list.lengthInBytes);
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('sonify_asset_copy_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('deriveVersion is stable for identical inputs and changes when manifest changes', () {
    const map1 = {
      'assets/espeak-ng-data/ar_dict': 'espeak-ng-data/ar_dict',
      'assets/espeak-ng-data/en_dict': 'espeak-ng-data/en_dict',
    };
    const map2 = {
      'assets/espeak-ng-data/en_dict': 'espeak-ng-data/en_dict',
      'assets/espeak-ng-data/ar_dict': 'espeak-ng-data/ar_dict',
    };
    const map3 = {
      'assets/espeak-ng-data/ar_dict': 'espeak-ng-data/ar_dict',
    };

    final v1 = AssetCopyManager.deriveVersion(
      appVersion: '1.0.0',
      assetToRelativePath: map1,
    );
    final v2 = AssetCopyManager.deriveVersion(
      appVersion: '1.0.0',
      assetToRelativePath: map2,
    );
    final v3 = AssetCopyManager.deriveVersion(
      appVersion: '1.0.0',
      assetToRelativePath: map3,
    );
    final v4 = AssetCopyManager.deriveVersion(
      appVersion: '1.0.1',
      assetToRelativePath: map1,
    );

    expect(v1, v2); // order-independent
    expect(v1, isNot(v3)); // manifest changed
    expect(v1, isNot(v4)); // appVersion changed
  });

  test('chunked slice copy produces byte-identical model file with byte progress and no .tmp files', () async {
    // Simulate a multi-slice .onnx file (10 KB with 3 KB slices -> 4 slices)
    final modelBytes = List<int>.generate(10240, (i) => i % 251);
    final tokensBytes = 'a 0\nb 1\n'.codeUnits;

    final assets = <String, List<int>>{
      'assets/tts-model/kareem/model.onnx': modelBytes,
      'assets/tts-model/kareem/tokens.txt': tokensBytes,
    };

    final progressValues = <double>[];
    final manager = AssetCopyManager(
      appVersion: '1.0.0',
      sliceBytes: 3072,
      loadAssetData: (path) async => _toByteData(assets[path]!),
    );

    final result = await manager.syncAssets(
      targetRootDir: tempDir.path,
      scope: 'model_kareem',
      assetToRelativePath: {
        'assets/tts-model/kareem/model.onnx': 'kareem/model.onnx',
        'assets/tts-model/kareem/tokens.txt': 'kareem/tokens.txt',
      },
      onProgress: progressValues.add,
    );

    expect(result.copiedCount, 2);
    expect(result.skippedCount, 0);
    expect(progressValues.length, greaterThan(3)); // intermediate byte progress
    expect(progressValues.last, 1.0);

    final copiedBytes =
        await File(p.join(tempDir.path, 'kareem/model.onnx')).readAsBytes();
    expect(copiedBytes, modelBytes);

    final allFiles = await tempDir
        .list(recursive: true)
        .where((e) => e is File)
        .cast<File>()
        .toList();
    expect(allFiles.any((f) => f.path.endsWith('.tmp')), isFalse);
  });

  test('migrates legacy integer manifest without re-copying unchanged files', () async {
    final aFile = File(p.join(tempDir.path, 'a.bin'));
    final bFile = File(p.join(tempDir.path, 'b.bin'));
    await aFile.writeAsBytes([1, 2, 3, 4]);
    await bFile.writeAsBytes([10, 20, 30]);

    // Write legacy manifest format (`version: 1`)
    final legacyManifest = File(p.join(tempDir.path, '.sonify_manifest_legacy.json'));
    await legacyManifest.writeAsString(
      jsonEncode({
        'version': 1,
        'files': {'a.bin': 4, 'b.bin': 3},
      }),
    );

    int loadCalls = 0;
    final manager = AssetCopyManager(
      appVersion: '1.0.0',
      loadAssetData: (path) async {
        loadCalls++;
        return _toByteData([0]);
      },
    );

    final result = await manager.syncAssets(
      targetRootDir: tempDir.path,
      scope: 'legacy',
      assetToRelativePath: {'assets/a.bin': 'a.bin', 'assets/b.bin': 'b.bin'},
    );

    expect(result.copiedCount, 0);
    expect(result.skippedCount, 2);
    expect(loadCalls, 0);

    // Manifest should now be upgraded to derivedVersion format
    final upgraded = jsonDecode(await legacyManifest.readAsString()) as Map<String, dynamic>;
    expect(upgraded['derivedVersion'], isA<String>());
    expect((upgraded['derivedVersion'] as String).isNotEmpty, isTrue);
  });

  test('removes orphaned files on device when assets are trimmed', () async {
    final assetsV1 = <String, List<int>>{
      'assets/espeak-ng-data/ar_dict': [1, 2, 3],
      'assets/espeak-ng-data/en_dict': [4, 5, 6],
      'assets/espeak-ng-data/ru_dict': [7, 8, 9, 10],
    };

    final manager = AssetCopyManager(
      appVersion: '1.0.0',
      loadAssetData: (path) async => _toByteData(assetsV1[path]!),
    );

    await manager.syncAssets(
      targetRootDir: tempDir.path,
      scope: 'espeak',
      assetToRelativePath: {
        'assets/espeak-ng-data/ar_dict': 'espeak-ng-data/ar_dict',
        'assets/espeak-ng-data/en_dict': 'espeak-ng-data/en_dict',
        'assets/espeak-ng-data/ru_dict': 'espeak-ng-data/ru_dict',
      },
    );
    expect(
      await File(p.join(tempDir.path, 'espeak-ng-data/ru_dict')).exists(),
      isTrue,
    );

    // Trim ru_dict from manifest -> orphan must be deleted on sync
    final trimmedResult = await manager.syncAssets(
      targetRootDir: tempDir.path,
      scope: 'espeak',
      assetToRelativePath: {
        'assets/espeak-ng-data/ar_dict': 'espeak-ng-data/ar_dict',
        'assets/espeak-ng-data/en_dict': 'espeak-ng-data/en_dict',
      },
      knownSizes: {
        'espeak-ng-data/ar_dict': 3,
        'espeak-ng-data/en_dict': 3,
      },
    );

    expect(trimmedResult.removedOrphansCount, 1);
    expect(trimmedResult.copiedCount, 0);
    expect(trimmedResult.skippedCount, 2);
    expect(
      await File(p.join(tempDir.path, 'espeak-ng-data/ru_dict')).exists(),
      isFalse,
    );
  });
}
