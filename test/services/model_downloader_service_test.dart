import 'dart:async';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sonify/core/constants/models_directory.dart';
import 'package:sonify/core/models/remote_model.dart';
import 'package:sonify/services/model_downloader_service.dart';

class FakeDownloadAdapter implements ModelDownloadAdapter {
  final StreamController<ModelDownloadEvent> _controller =
      StreamController<ModelDownloadEvent>.broadcast();

  bool enqueueResult = true;
  bool notificationsConfigured = false;
  int permissionRequests = 0;
  Set<String> initialActiveIds = {};
  final List<String> enqueuedModelIds = [];
  final List<String> cancelledModelIds = [];

  @override
  Stream<ModelDownloadEvent> get events => _controller.stream;

  void emit(ModelDownloadEvent event) => _controller.add(event);

  @override
  Future<void> configureNotifications() async {
    notificationsConfigured = true;
  }

  @override
  Future<void> requestNotificationPermissionIfNeeded() async {
    permissionRequests++;
  }

  @override
  Future<bool> enqueue({
    required RemoteModel model,
    required String directory,
  }) async {
    enqueuedModelIds.add(model.id);
    return enqueueResult;
  }

  @override
  Future<void> cancel(String modelId) async {
    cancelledModelIds.add(modelId);
  }

  @override
  Future<Set<String>> activeModelIds() async => initialActiveIds;

  void dispose() {
    _controller.close();
  }
}

/// Helper to build a `.tar.bz2` archive in memory for tests.
List<int> createTarBz2Bytes(Map<String, List<int>> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
  }
  final tarBytes = TarEncoder().encode(archive);
  return BZip2Encoder().encode(tarBytes);
}

void main() {
  group('ModelsDirectory catalog', () {
    test('bundles exactly one voice (Kareem) and marks Lessac/Ryan downloadable',
        () {
      final bundled =
          ModelsDirectory.catalog.where((m) => m.isBundled).toList();
      expect(bundled, hasLength(1));
      expect(bundled.single.id, 'ar_JO-kareem-medium');
      expect(ModelsDirectory.defaultBundledModel.id, 'ar_JO-kareem-medium');

      final downloadable =
          ModelsDirectory.catalog.where((m) => !m.isBundled).toList();
      expect(
        downloadable.map((m) => m.id),
        containsAll(['en_US-lessac-medium', 'en_US-ryan-medium']),
      );
      for (final model in downloadable) {
        expect(model.downloadUrl, startsWith('https://'));
        expect(model.downloadUrl, endsWith('.tar.bz2'));
        expect(model.sizeBytes, greaterThan(0));
      }
    });
  });

  group('ModelDownloaderService.verifyModelDirectory', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('sonify_verify_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('passes when .onnx exceeds threshold and tokens.txt exists', () async {
      await File(p.join(tempDir.path, 'model.onnx'))
          .writeAsBytes(List<int>.filled(1024, 1));
      await File(p.join(tempDir.path, 'tokens.txt')).writeAsString('a 0\nb 1');

      final valid = await ModelDownloaderService.verifyModelDirectory(
        tempDir,
        minOnnxBytes: 512,
      );
      expect(valid, isTrue);
    });

    test('fails when tokens.txt is missing', () async {
      await File(p.join(tempDir.path, 'model.onnx'))
          .writeAsBytes(List<int>.filled(1024, 1));

      final valid = await ModelDownloaderService.verifyModelDirectory(
        tempDir,
        minOnnxBytes: 512,
      );
      expect(valid, isFalse);
    });

    test('fails when .onnx is at or below minimum size', () async {
      await File(p.join(tempDir.path, 'model.onnx'))
          .writeAsBytes(List<int>.filled(512, 1));
      await File(p.join(tempDir.path, 'tokens.txt')).writeAsString('a 0');

      final valid = await ModelDownloaderService.verifyModelDirectory(
        tempDir,
        minOnnxBytes: 512,
      );
      expect(valid, isFalse);
    });

    test('fails when directory does not exist', () async {
      final missing = Directory(p.join(tempDir.path, 'nonexistent'));
      final valid = await ModelDownloaderService.verifyModelDirectory(
        missing,
        minOnnxBytes: 512,
      );
      expect(valid, isFalse);
    });
  });

  group('ModelDownloaderService lifecycle', () {
    late Directory tempBaseDir;
    late FakeDownloadAdapter adapter;
    late ModelDownloaderService service;
    late RemoteModel kareem;
    late RemoteModel lessac;

    setUp(() async {
      tempBaseDir = await Directory.systemTemp.createTemp('sonify_dl_test_');
      adapter = FakeDownloadAdapter();
      service = ModelDownloaderService(
        adapter: adapter,
        baseDirProvider: () async => tempBaseDir,
        minOnnxSizeBytes: 512,
      );
      kareem = ModelsDirectory.catalog
          .firstWhere((m) => m.id == 'ar_JO-kareem-medium');
      lessac = ModelsDirectory.catalog
          .firstWhere((m) => m.id == 'en_US-lessac-medium');
    });

    tearDown(() async {
      service.dispose();
      adapter.dispose();
      if (await tempBaseDir.exists()) {
        await tempBaseDir.delete(recursive: true);
      }
    });

    test('initialize marks Kareem downloaded and does not request permissions',
        () async {
      await service.initialize();

      expect(service.isDownloaded(kareem.id), isTrue);
      expect(service.isDownloaded(lessac.id), isFalse);
      expect(adapter.permissionRequests, 0);
    });

    test('download, progress, unpack, verify, and delete downloaded voice',
        () async {
      await service.initialize();

      final progressEvents = <double>[];
      final sub = service.progressStream.listen((map) {
        if (map.containsKey(lessac.id)) {
          progressEvents.add(map[lessac.id]!);
        }
      });

      await service.downloadModel(lessac);
      expect(adapter.permissionRequests, 1);
      expect(service.statusFor(lessac.id), ModelDownloadStatus.downloading);

      adapter.emit(ModelDownloadEvent(modelId: lessac.id, progress: 0.5));
      await Future<void>.delayed(Duration.zero);
      expect(service.progressFor(lessac.id), 0.5);

      // Write a valid .tar.bz2 archive where background_downloader would place it
      final archiveFile = await service.archiveFileFor(lessac);
      await archiveFile.parent.create(recursive: true);
      await archiveFile.writeAsBytes(
        createTarBz2Bytes({
          '${lessac.directoryName}/en_US-lessac-medium.onnx':
              List<int>.filled(1024, 7),
          '${lessac.directoryName}/tokens.txt': 'a 0\nb 1\n'.codeUnits,
        }),
      );

      adapter.emit(
        ModelDownloadEvent(modelId: lessac.id, status: TaskStatus.complete),
      );

      // Wait for Isolate unpack + verification
      for (int i = 0; i < 40 && !service.isDownloaded(lessac.id); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      expect(service.isDownloaded(lessac.id), isTrue);
      expect(service.statusFor(lessac.id), ModelDownloadStatus.downloaded);
      expect(await archiveFile.exists(), isFalse);
      expect(progressEvents, contains(0.5));

      final voiceDir = await service.modelDirectoryFor(lessac);
      expect(await voiceDir.exists(), isTrue);

      // Delete downloaded voice
      final deleted = await service.deleteModel(lessac);
      expect(deleted, isTrue);
      expect(service.isDownloaded(lessac.id), isFalse);
      expect(service.statusFor(lessac.id), ModelDownloadStatus.notDownloaded);
      expect(await voiceDir.exists(), isFalse);

      await sub.cancel();
    });

    test('bundled Kareem can never be deleted', () async {
      await service.initialize();

      await expectLater(
        () => service.deleteModel(kareem),
        throwsA(isA<DownloadException>()),
      );
      expect(service.isDownloaded(kareem.id), isTrue);
    });

    test('corrupted unpacked model deletes partial folder and surfaces error',
        () async {
      await service.initialize();
      await service.downloadModel(lessac);

      final archiveFile = await service.archiveFileFor(lessac);
      await archiveFile.parent.create(recursive: true);
      // Missing tokens.txt and too-small .onnx
      await archiveFile.writeAsBytes(
        createTarBz2Bytes({
          '${lessac.directoryName}/en_US-lessac-medium.onnx': [1, 2, 3],
        }),
      );

      adapter.emit(
        ModelDownloadEvent(modelId: lessac.id, status: TaskStatus.complete),
      );

      for (int i = 0;
          i < 40 && service.statusFor(lessac.id) != ModelDownloadStatus.error;
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      expect(service.isDownloaded(lessac.id), isFalse);
      expect(service.statusFor(lessac.id), ModelDownloadStatus.error);
      expect(
        service.errorFor(lessac.id)?.type,
        ModelDownloadErrorType.corrupted,
      );
      expect(await (await service.modelDirectoryFor(lessac)).exists(), isFalse);
      expect(await archiveFile.exists(), isFalse);
    });

    test('no-network and interrupted errors leave model retryable', () async {
      await service.initialize();
      await service.downloadModel(lessac);

      adapter.emit(
        ModelDownloadEvent(
          modelId: lessac.id,
          status: TaskStatus.failed,
          exception: TaskConnectionException('No internet'),
        ),
      );
      for (int i = 0;
          i < 20 && service.statusFor(lessac.id) != ModelDownloadStatus.error;
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      expect(service.isDownloaded(lessac.id), isFalse);
      expect(
        service.errorFor(lessac.id)?.type,
        ModelDownloadErrorType.noNetwork,
      );

      // Retry after error
      await service.downloadModel(lessac);
      expect(service.statusFor(lessac.id), ModelDownloadStatus.downloading);

      adapter.emit(
        ModelDownloadEvent(modelId: lessac.id, status: TaskStatus.canceled),
      );
      for (int i = 0;
          i < 20 && service.statusFor(lessac.id) != ModelDownloadStatus.error;
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(
        service.errorFor(lessac.id)?.type,
        ModelDownloadErrorType.interrupted,
      );
    });

    test('initialize cleans up partial leftover directory from killed app',
        () async {
      final partialDir = await service.modelDirectoryFor(lessac);
      await partialDir.create(recursive: true);
      await File(p.join(partialDir.path, 'partial.onnx')).writeAsBytes([1, 2]);

      await service.initialize();

      expect(service.isDownloaded(lessac.id), isFalse);
      expect(await partialDir.exists(), isFalse);
    });

    test('initialize restores downloading state when background task is alive',
        () async {
      adapter.initialActiveIds = {lessac.id};
      await service.initialize();

      expect(service.statusFor(lessac.id), ModelDownloadStatus.downloading);
      expect(service.isDownloaded(lessac.id), isFalse);
    });
  });
}
