import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sonify/services/asset_copy_manager.dart';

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

  test('copies assets atomically with bounded concurrency and writes manifest', () async {
    final assets = <String, Uint8List>{
      'assets/espeak-ng-data/phondata': Uint8List.fromList([1, 2, 3, 4]),
      'assets/espeak-ng-data/lang/ar': Uint8List.fromList([5, 6, 7]),
      'assets/espeak-ng-data/lang/en': Uint8List.fromList([8, 9]),
    };

    int activeLoads = 0;
    int maxObservedConcurrency = 0;

    final manager = AssetCopyManager(
      assetVersion: 1,
      maxConcurrency: 2,
      loadAssetBytes: (path) async {
        activeLoads++;
        if (activeLoads > maxObservedConcurrency) {
          maxObservedConcurrency = activeLoads;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
        activeLoads--;
        return assets[path]!;
      },
    );

    final progressSteps = <String>[];
    final result = await manager.syncAssets(
      targetRootDir: tempDir.path,
      scope: 'espeak',
      assetToRelativePath: {
        'assets/espeak-ng-data/phondata': 'espeak-ng-data/phondata',
        'assets/espeak-ng-data/lang/ar': 'espeak-ng-data/lang/ar',
        'assets/espeak-ng-data/lang/en': 'espeak-ng-data/lang/en',
      },
      onProgress: (done, total) => progressSteps.add('$done/$total'),
    );

    expect(result.copiedCount, 3);
    expect(result.skippedCount, 0);
    expect(maxObservedConcurrency, lessThanOrEqualTo(2));
    expect(progressSteps.last, '3/3');

    // No leftover .tmp files
    final allFiles = await tempDir
        .list(recursive: true)
        .where((e) => e is File)
        .cast<File>()
        .toList();
    expect(allFiles.any((f) => f.path.endsWith('.tmp')), isFalse);

    // Second run with same version skips all 3 files
    final secondResult = await manager.syncAssets(
      targetRootDir: tempDir.path,
      scope: 'espeak',
      assetToRelativePath: {
        'assets/espeak-ng-data/phondata': 'espeak-ng-data/phondata',
        'assets/espeak-ng-data/lang/ar': 'espeak-ng-data/lang/ar',
        'assets/espeak-ng-data/lang/en': 'espeak-ng-data/lang/en',
      },
    );
    expect(secondResult.copiedCount, 0);
    expect(secondResult.skippedCount, 3);
  });

  test('re-copies only corrupted/missing file when version matches, and all when bumped', () async {
    final assets = <String, Uint8List>{
      'assets/a.bin': Uint8List.fromList([1, 2, 3, 4]),
      'assets/b.bin': Uint8List.fromList([10, 20, 30]),
    };

    final v1 = AssetCopyManager(
      assetVersion: 1,
      loadAssetBytes: (path) async => assets[path]!,
    );

    await v1.syncAssets(
      targetRootDir: tempDir.path,
      scope: 'test',
      assetToRelativePath: {'assets/a.bin': 'a.bin', 'assets/b.bin': 'b.bin'},
    );

    // Truncate a.bin to simulate a corrupted file
    await File(p.join(tempDir.path, 'a.bin')).writeAsBytes([1]);

    final repairResult = await v1.syncAssets(
      targetRootDir: tempDir.path,
      scope: 'test',
      assetToRelativePath: {'assets/a.bin': 'a.bin', 'assets/b.bin': 'b.bin'},
    );
    expect(repairResult.copiedCount, 1);
    expect(repairResult.skippedCount, 1);
    expect(
      await File(p.join(tempDir.path, 'a.bin')).readAsBytes(),
      [1, 2, 3, 4],
    );

    // Bumping version forces re-copy of all assets even with same sizes
    final v2 = AssetCopyManager(
      assetVersion: 2,
      loadAssetBytes: (path) async => assets[path]!,
    );
    final bumpResult = await v2.syncAssets(
      targetRootDir: tempDir.path,
      scope: 'test',
      assetToRelativePath: {'assets/a.bin': 'a.bin', 'assets/b.bin': 'b.bin'},
    );
    expect(bumpResult.copiedCount, 2);
    expect(bumpResult.skippedCount, 0);
  });
}
