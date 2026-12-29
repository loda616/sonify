import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// Function signature for loading an asset's bytes (abstracted for testing).
typedef AssetByteLoader = Future<Uint8List> Function(String assetPath);

/// Manages first-launch copying of bundled Flutter assets to disk with:
/// - Bounded concurrency (default 4) so peak memory stays low
/// - Atomic writes (write to `.tmp` in the same directory, then `rename`)
/// - Versioned manifest validation using async `File.length()` (no `lengthSync`)
class AssetCopyManager {
  static const int defaultAssetVersion = 1;
  static const int defaultConcurrency = 4;

  final int assetVersion;
  final int maxConcurrency;
  final AssetByteLoader loadAssetBytes;

  const AssetCopyManager({
    required this.loadAssetBytes,
    this.assetVersion = defaultAssetVersion,
    this.maxConcurrency = defaultConcurrency,
  });

  File _manifestFile(String targetRootDir, String scope) =>
      File(p.join(targetRootDir, '.sonify_manifest_$scope.json'));

  /// Ensures all [assetToRelativePath] entries exist under [targetRootDir]
  /// matching [assetVersion]. Re-copies only missing or mismatched files when
  /// the version matches, or re-copies all files when [assetVersion] is bumped.
  Future<AssetCopyResult> syncAssets({
    required String targetRootDir,
    required String scope,
    required Map<String, String> assetToRelativePath,
    void Function(int completed, int total)? onProgress,
  }) async {
    final total = assetToRelativePath.length;
    if (total == 0) {
      return const AssetCopyResult(copiedCount: 0, skippedCount: 0);
    }

    final manifestFile = _manifestFile(targetRootDir, scope);
    final existingManifest = await _readManifest(manifestFile);
    final versionMatches =
        existingManifest != null && existingManifest.version == assetVersion;

    final entriesToCopy = <MapEntry<String, String>>[];
    final recordedSizes = <String, int>{};
    int skippedCount = 0;

    if (versionMatches) {
      for (final entry in assetToRelativePath.entries) {
        final relPath = entry.value;
        final expectedSize = existingManifest.files[relPath];
        final targetFile = File(p.join(targetRootDir, relPath));

        if (expectedSize != null && await targetFile.exists()) {
          final actualSize = await targetFile.length();
          if (actualSize == expectedSize) {
            recordedSizes[relPath] = actualSize;
            skippedCount++;
            continue;
          }
        }
        entriesToCopy.add(entry);
      }
    } else {
      entriesToCopy.addAll(assetToRelativePath.entries);
    }

    int completed = skippedCount;
    onProgress?.call(completed, total);

    if (entriesToCopy.isNotEmpty) {
      int nextIndex = 0;
      final workerCount = maxConcurrency.clamp(1, entriesToCopy.length);

      Future<void> worker() async {
        while (true) {
          final idx = nextIndex++;
          if (idx >= entriesToCopy.length) return;

          final entry = entriesToCopy[idx];
          final targetPath = p.join(targetRootDir, entry.value);
          final size = await _copyAtomically(entry.key, targetPath);
          recordedSizes[entry.value] = size;

          completed++;
          onProgress?.call(completed, total);
        }
      }

      await Future.wait(List.generate(workerCount, (_) => worker()));
    }

    // Write manifest atomically only after every asset is in place.
    await _writeManifestAtomically(
      manifestFile,
      _AssetManifestRecord(version: assetVersion, files: recordedSizes),
    );

    return AssetCopyResult(
      copiedCount: entriesToCopy.length,
      skippedCount: skippedCount,
    );
  }

  /// Writes asset bytes to a sibling `.tmp` file, then atomically renames to
  /// [targetPath]. Cleans up the `.tmp` file if any step fails.
  Future<int> _copyAtomically(String assetPath, String targetPath) async {
    final targetFile = File(targetPath);
    await targetFile.parent.create(recursive: true);

    final tempFile = File('$targetPath.tmp');
    try {
      final bytes = await loadAssetBytes(assetPath);
      final sink = tempFile.openWrite();
      sink.add(bytes);
      await sink.flush();
      await sink.close();

      await tempFile.rename(targetPath);
      return bytes.length;
    } catch (_) {
      if (await tempFile.exists()) {
        try {
          await tempFile.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  Future<_AssetManifestRecord?> _readManifest(File file) async {
    try {
      if (!await file.exists()) return null;
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final version = decoded['version'] as int?;
      final filesMap = decoded['files'] as Map<String, dynamic>?;
      if (version == null || filesMap == null) return null;
      return _AssetManifestRecord(
        version: version,
        files: filesMap.map((k, v) => MapEntry(k, (v as num).toInt())),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeManifestAtomically(
    File manifestFile,
    _AssetManifestRecord record,
  ) async {
    await manifestFile.parent.create(recursive: true);
    final tempFile = File('${manifestFile.path}.tmp');
    try {
      await tempFile.writeAsString(jsonEncode(record.toJson()), flush: true);
      await tempFile.rename(manifestFile.path);
    } catch (_) {
      if (await tempFile.exists()) {
        try {
          await tempFile.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }
}

class AssetCopyResult {
  final int copiedCount;
  final int skippedCount;

  const AssetCopyResult({
    required this.copiedCount,
    required this.skippedCount,
  });
}

class _AssetManifestRecord {
  final int version;
  final Map<String, int> files;

  const _AssetManifestRecord({required this.version, required this.files});

  Map<String, dynamic> toJson() => {'version': version, 'files': files};
}
