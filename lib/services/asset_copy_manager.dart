import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// Loads an asset's [ByteData] from Flutter's `AssetBundle` (or a fake in tests).
///
/// Note on SDK streaming: Flutter's `AssetBundle` only exposes `load(key)`
/// returning a `ByteData` view, not a chunked input stream. To keep peak memory
/// bounded to a single buffer (never duplicating a 63 MB model in memory),
/// [AssetCopyManager] writes zero-copy `Uint8List.view` slices (default 1 MB)
/// via [RandomAccessFile] and releases the `ByteData` reference immediately
/// after each file finishes.
typedef AssetByteDataLoader = Future<ByteData> Function(String assetPath);

/// Manages first-launch copying of bundled Flutter assets to disk with:
/// - Zero-copy 1 MB slice writes via [RandomAccessFile] (bounded peak memory)
/// - Bounded concurrency for small files (default 4) and sequential copying for
///   large files (>= 1 MB) so two large models are never in memory together
/// - Atomic writes (`.tmp` in same directory -> `flush` -> `close` -> `rename`)
/// - Derived asset version from `appVersion` + asset manifest paths/sizes
/// - Smooth migration from the legacy integer `version` manifest format
/// - Automatic cleanup of orphaned on-device files removed in newer releases
class AssetCopyManager {
  static const int defaultConcurrency = 4;
  static const int defaultSliceBytes = 1024 * 1024; // 1 MB slices

  final String appVersion;
  final int maxConcurrency;
  final int sliceBytes;
  final AssetByteDataLoader loadAssetData;

  const AssetCopyManager({
    required this.appVersion,
    required this.loadAssetData,
    this.maxConcurrency = defaultConcurrency,
    this.sliceBytes = defaultSliceBytes,
  });

  File _manifestFile(String targetRootDir, String scope) =>
      File(p.join(targetRootDir, '.sonify_manifest_$scope.json'));

  /// Derives a deterministic version token from [appVersion] and the sorted
  /// manifest entries (paths + optional known sizes). Any change to the app
  /// version or bundled asset set automatically changes the derived version.
  static String deriveVersion({
    required String appVersion,
    required Map<String, String> assetToRelativePath,
    Map<String, int>? knownSizes,
  }) {
    final sortedPaths = assetToRelativePath.values.toList()..sort();
    final buffer = StringBuffer(appVersion);
    for (final relPath in sortedPaths) {
      buffer.write('|');
      buffer.write(relPath);
      if (knownSizes != null && knownSizes.containsKey(relPath)) {
        buffer.write(':');
        buffer.write(knownSizes[relPath]);
      }
    }
    final hash = _fnv1a64Hex(utf8.encode(buffer.toString()));
    return '$appVersion-$hash';
  }

  static String _fnv1a64Hex(List<int> bytes) {
    // 64-bit FNV-1a (pure Dart, zero external dependencies).
    final BigInt mask = (BigInt.one << 64) - BigInt.one;
    BigInt hash = BigInt.parse('cbf29ce484222325', radix: 16);
    final BigInt prime = BigInt.parse('100000001b3', radix: 16);
    for (final b in bytes) {
      hash = (hash ^ BigInt.from(b)) & mask;
      hash = (hash * prime) & mask;
    }
    return hash.toRadixString(16).padLeft(16, '0');
  }

  /// Syncs [assetToRelativePath] under [targetRootDir].
  ///
  /// - Migrates legacy integer-version manifests without re-copying valid files.
  /// - Deletes orphaned files listed in the previous manifest that are no
  ///   longer in [assetToRelativePath].
  /// - Reports progress (0.0 to 1.0) reflecting bytes written during large-file
  ///   slice writes as well as file completion.
  Future<AssetCopyResult> syncAssets({
    required String targetRootDir,
    required String scope,
    required Map<String, String> assetToRelativePath,
    Map<String, int>? knownSizes,
    bool forceCopy = false,
    bool reuseLegacyFiles = true,
    void Function(double progress)? onProgress,
  }) async {
    final totalFiles = assetToRelativePath.length;
    if (totalFiles == 0) {
      return const AssetCopyResult(
        copiedCount: 0,
        skippedCount: 0,
        removedOrphansCount: 0,
        derivedVersion: '',
      );
    }

    final derivedVersion = deriveVersion(
      appVersion: appVersion,
      assetToRelativePath: assetToRelativePath,
      knownSizes: knownSizes,
    );

    final manifestFile = _manifestFile(targetRootDir, scope);
    final existingManifest = await _readManifest(manifestFile);

    // Clean up orphaned files from previous manifest that are no longer bundled
    // (e.g. trimmed eSpeak dictionaries from Task 26).
    int removedOrphans = 0;
    if (existingManifest != null) {
      final currentRelPaths = assetToRelativePath.values.toSet();
      for (final oldRelPath in existingManifest.files.keys) {
        if (!currentRelPaths.contains(oldRelPath)) {
          final orphanFile = File(p.join(targetRootDir, oldRelPath));
          if (await orphanFile.exists()) {
            try {
              await orphanFile.delete();
              removedOrphans++;
            } catch (_) {}
          }
        }
      }
    }

    final bool exactVersionMatch = existingManifest != null &&
        existingManifest.derivedVersion == derivedVersion;
    final bool isLegacyMigration = existingManifest != null &&
        existingManifest.isLegacyFormat;

    final entriesToCopy = <MapEntry<String, String>>[];
    final recordedSizes = <String, int>{};
    int skippedCount = 0;

    if (forceCopy) {
      entriesToCopy.addAll(assetToRelativePath.entries);
    } else if (exactVersionMatch || (reuseLegacyFiles && isLegacyMigration)) {
      for (final entry in assetToRelativePath.entries) {
        final relPath = entry.value;
        final expectedSize =
            knownSizes?[relPath] ?? existingManifest.files[relPath];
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
    } else if (existingManifest != null && knownSizes != null) {
      // Version changed (e.g. app upgrade with known sizes): re-copy only files
      // whose size changed or that are missing on disk.
      for (final entry in assetToRelativePath.entries) {
        final relPath = entry.value;
        final expectedSize = knownSizes[relPath];
        final previousSize = existingManifest.files[relPath];
        final targetFile = File(p.join(targetRootDir, relPath));

        if (expectedSize != null &&
            previousSize == expectedSize &&
            await targetFile.exists()) {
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

    if (entriesToCopy.isEmpty) {
      onProgress?.call(1.0);
      // Persist migrated/updated manifest if needed (e.g. legacy -> derivedVersion
      // or after orphan removal).
      if (!exactVersionMatch || removedOrphans > 0) {
        await _writeManifestAtomically(
          manifestFile,
          _AssetManifestRecord(
            derivedVersion: derivedVersion,
            files: recordedSizes,
          ),
        );
      }
      return AssetCopyResult(
        copiedCount: 0,
        skippedCount: skippedCount,
        removedOrphansCount: removedOrphans,
        derivedVersion: derivedVersion,
      );
    }

    // Separate large model files (.onnx) so they are copied sequentially with
    // byte-level progress, while small files copy with bounded concurrency.
    final largeEntries = <MapEntry<String, String>>[];
    final smallEntries = <MapEntry<String, String>>[];
    for (final e in entriesToCopy) {
      if (e.value.toLowerCase().endsWith('.onnx')) {
        largeEntries.add(e);
      } else {
        smallEntries.add(e);
      }
    }

    int completedFiles = skippedCount;
    onProgress?.call(completedFiles / totalFiles);

    // 1. Copy small files with bounded concurrency
    if (smallEntries.isNotEmpty) {
      int nextIndex = 0;
      final workerCount = maxConcurrency.clamp(1, smallEntries.length);

      Future<void> worker() async {
        while (true) {
          final idx = nextIndex++;
          if (idx >= smallEntries.length) return;

          final entry = smallEntries[idx];
          final targetPath = p.join(targetRootDir, entry.value);
          final size = await _copyAtomicallyInSlices(entry.key, targetPath);
          recordedSizes[entry.value] = size;

          completedFiles++;
          onProgress?.call((completedFiles / totalFiles).clamp(0.0, 1.0));
        }
      }

      await Future.wait(List.generate(workerCount, (_) => worker()));
    }

    // 2. Copy large files sequentially with byte-level progress
    for (final entry in largeEntries) {
      final targetPath = p.join(targetRootDir, entry.value);
      final baseCompleted = completedFiles;
      final size = await _copyAtomicallyInSlices(
        entry.key,
        targetPath,
        onFileProgress: (written, total) {
          if (total > 0) {
            final fractional = (baseCompleted + (written / total)) / totalFiles;
            onProgress?.call(fractional.clamp(0.0, 1.0));
          }
        },
      );
      recordedSizes[entry.value] = size;
      completedFiles++;
      onProgress?.call((completedFiles / totalFiles).clamp(0.0, 1.0));
    }

    await _writeManifestAtomically(
      manifestFile,
      _AssetManifestRecord(
        derivedVersion: derivedVersion,
        files: recordedSizes,
      ),
    );

    return AssetCopyResult(
      copiedCount: entriesToCopy.length,
      skippedCount: skippedCount,
      removedOrphansCount: removedOrphans,
      derivedVersion: derivedVersion,
    );
  }

  /// Writes [assetPath] into `<targetPath>.tmp` in zero-copy [sliceBytes] views
  /// via [RandomAccessFile], flushes, closes, and atomically renames to
  /// [targetPath].
  Future<int> _copyAtomicallyInSlices(
    String assetPath,
    String targetPath, {
    void Function(int bytesWritten, int totalBytes)? onFileProgress,
  }) async {
    final targetFile = File(targetPath);
    await targetFile.parent.create(recursive: true);

    final tempFile = File('$targetPath.tmp');
    RandomAccessFile? raf;
    try {
      final data = await loadAssetData(assetPath);
      final totalLength = data.lengthInBytes;
      final baseOffset = data.offsetInBytes;

      raf = await tempFile.open(mode: FileMode.write);
      int written = 0;
      while (written < totalLength) {
        final chunkLen = (totalLength - written < sliceBytes)
            ? (totalLength - written)
            : sliceBytes;
        // Zero-copy view into the existing ByteBuffer — never duplicates the full buffer.
        final view = Uint8List.view(data.buffer, baseOffset + written, chunkLen);
        await raf.writeFrom(view);
        written += chunkLen;
        onFileProgress?.call(written, totalLength);
      }

      await raf.flush();
      await raf.close();
      raf = null;

      await tempFile.rename(targetPath);
      return totalLength;
    } catch (_) {
      try {
        await raf?.close();
      } catch (_) {}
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
      final filesMap = decoded['files'] as Map<String, dynamic>?;
      if (filesMap == null) return null;

      final parsedFiles =
          filesMap.map((k, v) => MapEntry(k, (v as num).toInt()));

      final derivedVersion = decoded['derivedVersion'] as String?;
      if (derivedVersion != null && derivedVersion.isNotEmpty) {
        return _AssetManifestRecord(
          derivedVersion: derivedVersion,
          files: parsedFiles,
        );
      }

      // Legacy format from Task 17 (`version: 1`)
      if (decoded['version'] is int) {
        return _AssetManifestRecord(
          derivedVersion: '',
          files: parsedFiles,
          isLegacyFormat: true,
        );
      }

      return null;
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
  final int removedOrphansCount;
  final String derivedVersion;

  const AssetCopyResult({
    required this.copiedCount,
    required this.skippedCount,
    required this.removedOrphansCount,
    required this.derivedVersion,
  });
}

class _AssetManifestRecord {
  final String derivedVersion;
  final Map<String, int> files;
  final bool isLegacyFormat;

  const _AssetManifestRecord({
    required this.derivedVersion,
    required this.files,
    this.isLegacyFormat = false,
  });

  Map<String, dynamic> toJson() => {
        'derivedVersion': derivedVersion,
        'files': files,
      };
}
