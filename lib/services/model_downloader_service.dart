import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/constants/models_directory.dart';
import '../core/models/remote_model.dart';

enum ModelDownloadStatus {
  notDownloaded,
  downloading,
  installing,
  downloaded,
  error,
}

enum ModelDownloadErrorType {
  noNetwork,
  interrupted,
  unpackFailed,
  insufficientStorage,
  corrupted,
}

class ModelDownloadError {
  final ModelDownloadErrorType type;
  final String message;

  const ModelDownloadError({required this.type, required this.message});
}

/// Event emitted by [ModelDownloadAdapter] for a download task.
class ModelDownloadEvent {
  final String modelId;
  final TaskStatus? status;
  final double? progress;
  final TaskException? exception;

  const ModelDownloadEvent({
    required this.modelId,
    this.status,
    this.progress,
    this.exception,
  });
}

/// Abstraction over [FileDownloader] so downloading can be mocked in unit tests.
abstract class ModelDownloadAdapter {
  Stream<ModelDownloadEvent> get events;

  Future<void> configureNotifications();

  Future<void> requestNotificationPermissionIfNeeded();

  Future<bool> enqueue({
    required RemoteModel model,
    required String directory,
  });

  Future<void> cancel(String modelId);

  Future<Set<String>> activeModelIds();
}

/// Real adapter backed by `background_downloader`.
class BackgroundDownloaderAdapter implements ModelDownloadAdapter {
  final FileDownloader _downloader;
  final StreamController<ModelDownloadEvent> _controller =
      StreamController<ModelDownloadEvent>.broadcast();
  StreamSubscription<TaskUpdate>? _subscription;
  bool _notificationsConfigured = false;
  bool _permissionRequested = false;

  BackgroundDownloaderAdapter([FileDownloader? downloader])
      : _downloader = downloader ?? FileDownloader() {
    _subscription = _downloader.updates.listen((update) {
      if (update is TaskProgressUpdate) {
        _controller.add(
          ModelDownloadEvent(
            modelId: update.task.taskId,
            progress: update.progress,
          ),
        );
      } else if (update is TaskStatusUpdate) {
        _controller.add(
          ModelDownloadEvent(
            modelId: update.task.taskId,
            status: update.status,
            exception: update.exception,
          ),
        );
      }
    });
  }

  @override
  Stream<ModelDownloadEvent> get events => _controller.stream;

  @override
  Future<void> configureNotifications() async {
    if (_notificationsConfigured) return;
    _notificationsConfigured = true;
    _downloader.configureNotification(
      running: const TaskNotification(
        'Downloading voice',
        '{displayName} ({progress})',
      ),
      complete: const TaskNotification(
        'Voice ready',
        '{displayName} downloaded',
      ),
      error: const TaskNotification(
        'Download failed',
        '{displayName} could not be downloaded',
      ),
      progressBar: true,
    );
  }

  @override
  Future<void> requestNotificationPermissionIfNeeded() async {
    if (_permissionRequested) return;
    _permissionRequested = true;
    try {
      final status = await _downloader.permissions.status(
        PermissionType.notifications,
      );
      if (status != PermissionStatus.granted) {
        await _downloader.permissions.request(PermissionType.notifications);
      }
    } catch (_) {
      // Ignore permission request errors on platforms without notification permissions.
    }
  }

  @override
  Future<bool> enqueue({
    required RemoteModel model,
    required String directory,
  }) async {
    final task = DownloadTask(
      taskId: model.id,
      url: model.downloadUrl,
      filename: model.filename,
      directory: directory,
      baseDirectory: BaseDirectory.applicationSupport,
      updates: Updates.statusAndProgress,
      displayName: model.name,
      allowPause: false,
    );
    return _downloader.enqueue(task);
  }

  @override
  Future<void> cancel(String modelId) async {
    await _downloader.cancelTaskWithId(modelId);
  }

  @override
  Future<Set<String>> activeModelIds() async {
    try {
      final tasks = await _downloader.allTasks();
      return tasks.map((t) => t.taskId).toSet();
    } catch (_) {
      return {};
    }
  }

  void dispose() {
    _subscription?.cancel();
    _controller.close();
  }
}

class ModelDownloaderService extends ChangeNotifier {
  static const String downloadedModelsSubdir = 'downloaded_models';
  static const int minOnnxSizeBytes = 10 * 1024 * 1024; // 10 MB

  final ModelDownloadAdapter _adapter;
  final Future<Directory> Function() _baseDirProvider;
  final int _minOnnxSizeBytes;
  final List<RemoteModel> _catalog;

  bool _initialized = false;
  bool _disposed = false;
  String? _initError;
  final Set<String> _bundledModelIds = {};
  final Set<String> _downloadedModelIds = {};
  final Set<String> _downloadingModelIds = {};
  final Set<String> _installingModelIds = {};
  final Map<String, double> _progressByModelId = {};
  final Map<String, ModelDownloadError> _errorsByModelId = {};

  final StreamController<Map<String, double>> _progressStreamController =
      StreamController<Map<String, double>>.broadcast();
  StreamSubscription<ModelDownloadEvent>? _eventSubscription;

  ModelDownloaderService({
    ModelDownloadAdapter? adapter,
    Future<Directory> Function()? baseDirProvider,
    int minOnnxSizeBytes = ModelDownloaderService.minOnnxSizeBytes,
    List<RemoteModel>? catalog,
  })  : _adapter = adapter ?? BackgroundDownloaderAdapter(),
        _baseDirProvider = baseDirProvider ?? getApplicationSupportDirectory,
        _minOnnxSizeBytes = minOnnxSizeBytes,
        _catalog = catalog ?? ModelsDirectory.catalog;

  List<RemoteModel> get allModels => _catalog;

  bool get isLoadingModels => !_initialized && _initError == null;

  String? get initError => _initError;

  /// Broadcast stream of download progress (0.0 to 1.0) keyed by model id.
  Stream<Map<String, double>> get progressStream =>
      _progressStreamController.stream;

  bool isBundled(String modelId) => _bundledModelIds.contains(modelId);

  bool isDownloaded(String modelId) =>
      _bundledModelIds.contains(modelId) ||
      _downloadedModelIds.contains(modelId);

  bool isDownloading(String modelId) => _downloadingModelIds.contains(modelId);

  bool isInstalling(String modelId) => _installingModelIds.contains(modelId);

  double progressFor(String modelId) => _progressByModelId[modelId] ?? 0.0;

  ModelDownloadError? errorFor(String modelId) => _errorsByModelId[modelId];

  ModelDownloadStatus statusFor(String modelId) {
    if (isDownloaded(modelId)) return ModelDownloadStatus.downloaded;
    if (isInstalling(modelId)) return ModelDownloadStatus.installing;
    if (isDownloading(modelId)) return ModelDownloadStatus.downloading;
    if (_errorsByModelId.containsKey(modelId)) return ModelDownloadStatus.error;
    return ModelDownloadStatus.notDownloaded;
  }

  Future<Directory> _downloadedModelsRoot() async {
    final baseDir = await _baseDirProvider();
    return Directory(p.join(baseDir.path, downloadedModelsSubdir));
  }

  Future<Directory> modelDirectoryFor(RemoteModel model) async {
    final root = await _downloadedModelsRoot();
    return Directory(p.join(root.path, model.directoryName));
  }

  Future<File> archiveFileFor(RemoteModel model) async {
    final root = await _downloadedModelsRoot();
    return File(p.join(root.path, model.filename));
  }

  /// Verifies that [dir] contains a `.onnx` file strictly larger than
  /// [minOnnxBytes] and a `tokens.txt` file.
  static Future<bool> verifyModelDirectory(
    Directory dir, {
    int minOnnxBytes = minOnnxSizeBytes,
  }) async {
    if (!await dir.exists()) return false;

    File? onnxFile;
    File? tokensFile;

    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path).toLowerCase();
      if (name.endsWith('.onnx')) {
        onnxFile ??= entity;
      } else if (name == 'tokens.txt') {
        tokensFile ??= entity;
      }
    }

    if (onnxFile == null || tokensFile == null) return false;
    final onnxSize = await onnxFile.length();
    return onnxSize > minOnnxBytes;
  }

  Future<void> initialize() async {
    if (_initialized) return;

    // Always register bundled models immediately so the bundled voice works
    // even if background downloader initialization fails.
    for (final model in _catalog) {
      if (model.isBundled) {
        _bundledModelIds.add(model.id);
      }
    }

    _initError = null;
    try {
      _eventSubscription ??= _adapter.events.listen(_handleDownloadEvent);

      final activeTasks = await _adapter.activeModelIds();

      for (final model in _catalog) {
        if (model.isBundled) continue;

        final voiceDir = await modelDirectoryFor(model);
        if (await verifyModelDirectory(
          voiceDir,
          minOnnxBytes: _minOnnxSizeBytes,
        )) {
          _downloadedModelIds.add(model.id);
        } else {
          // Clean up any partial or broken leftover directory from an interrupted install.
          if (await voiceDir.exists()) {
            await _safeDeleteDir(voiceDir);
          }
          if (activeTasks.contains(model.id)) {
            _downloadingModelIds.add(model.id);
            _progressByModelId[model.id] = 0.0;
          }
        }
      }

      _initialized = true;
      _safeNotifyListeners();
    } catch (e) {
      _initError = 'Voice downloads could not be initialized. Bundled voice still works.';
      _initialized = true;
      _safeNotifyListeners();
      rethrow;
    }
  }

  /// Resets initialization state and re-attempts downloader recovery (Task 23).
  Future<void> reinitialize() async {
    _initialized = false;
    _initError = null;
    await initialize();
  }

  Future<void> downloadModel(RemoteModel model) async {
    if (model.isBundled || isDownloaded(model.id)) return;
    if (isDownloading(model.id) || isInstalling(model.id)) return;

    await _adapter.configureNotifications();
    await _adapter.requestNotificationPermissionIfNeeded();

    _errorsByModelId.remove(model.id);
    _downloadingModelIds.add(model.id);
    _progressByModelId[model.id] = 0.0;
    _emitProgress();
    notifyListeners();

    try {
      final root = await _downloadedModelsRoot();
      if (!await root.exists()) {
        await root.create(recursive: true);
      }

      final enqueued = await _adapter.enqueue(
        model: model,
        directory: downloadedModelsSubdir,
      );
      if (!enqueued) {
        _failModel(
          model.id,
          const ModelDownloadError(
            type: ModelDownloadErrorType.interrupted,
            message: 'Could not start download. Tap to retry.',
          ),
        );
      }
    } on SocketException {
      _failModel(
        model.id,
        const ModelDownloadError(
          type: ModelDownloadErrorType.noNetwork,
          message: 'No internet connection. Check your network and try again.',
        ),
      );
    } on FileSystemException catch (e) {
      _failModel(model.id, _classifyFileSystemError(e));
    } catch (_) {
      _failModel(
        model.id,
        const ModelDownloadError(
          type: ModelDownloadErrorType.interrupted,
          message: 'Download was interrupted. Tap to retry.',
        ),
      );
    }
  }

  Future<void> cancelDownload(RemoteModel model) async {
    if (!isDownloading(model.id)) return;
    await _adapter.cancel(model.id);
    _downloadingModelIds.remove(model.id);
    _progressByModelId.remove(model.id);
    await _cleanupModelFiles(model);
    _emitProgress();
    _safeNotifyListeners();
  }

  Future<bool> deleteModel(RemoteModel model) async {
    if (model.isBundled) {
      throw const DownloadException('Cannot delete the default bundled model.');
    }

    if (isDownloading(model.id)) {
      await cancelDownload(model);
    }

    final voiceDir = await modelDirectoryFor(model);
    final archiveFile = await archiveFileFor(model);

    if (await voiceDir.exists()) {
      await voiceDir.delete(recursive: true);
    }
    if (await archiveFile.exists()) {
      await archiveFile.delete();
    }

    _downloadedModelIds.remove(model.id);
    _progressByModelId.remove(model.id);
    _errorsByModelId.remove(model.id);
    _emitProgress();
    notifyListeners();
    return true;
  }

  Future<void> _handleDownloadEvent(ModelDownloadEvent event) async {
    final model = _findModel(event.modelId);
    if (model == null || model.isBundled) return;

    if (event.progress != null && event.progress! >= 0) {
      _progressByModelId[model.id] = event.progress!.clamp(0.0, 1.0);
      _emitProgress();
      notifyListeners();
    }

    final status = event.status;
    if (status == null) return;

    switch (status) {
      case TaskStatus.enqueued:
      case TaskStatus.running:
        _errorsByModelId.remove(model.id);
        _downloadingModelIds.add(model.id);
        notifyListeners();
      case TaskStatus.complete:
        _downloadingModelIds.remove(model.id);
        _progressByModelId[model.id] = 1.0;
        _installingModelIds.add(model.id);
        _emitProgress();
        notifyListeners();
        await _unpackAndVerify(model);
      case TaskStatus.canceled:
        await _cleanupModelFiles(model);
        _failModel(
          model.id,
          const ModelDownloadError(
            type: ModelDownloadErrorType.interrupted,
            message: 'Download was interrupted. Tap to retry.',
          ),
        );
      case TaskStatus.failed:
      case TaskStatus.notFound:
        await _cleanupModelFiles(model);
        _failModel(model.id, _classifyTaskException(event.exception));
      case TaskStatus.paused:
      case TaskStatus.waitingToRetry:
        notifyListeners();
    }
  }

  Future<void> _unpackAndVerify(RemoteModel model) async {
    final archiveFile = await archiveFileFor(model);
    final voiceDir = await modelDirectoryFor(model);

    try {
      if (!await archiveFile.exists()) {
        throw const FormatException('Downloaded archive file is missing.');
      }

      // Clear any previous partial directory before extracting.
      if (await voiceDir.exists()) {
        await voiceDir.delete(recursive: true);
      }
      await voiceDir.create(recursive: true);

      await Isolate.run(
        () => _extractTarBz2(
          archiveFile.path,
          voiceDir.path,
          model.directoryName,
        ),
      );

      final isValid = await verifyModelDirectory(
        voiceDir,
        minOnnxBytes: _minOnnxSizeBytes,
      );
      if (!isValid) {
        await _safeDeleteDir(voiceDir);
        _failModel(
          model.id,
          const ModelDownloadError(
            type: ModelDownloadErrorType.corrupted,
            message:
                'Installation failed — model files are missing or corrupted. Please try again.',
          ),
        );
        return;
      }

      _installingModelIds.remove(model.id);
      _progressByModelId.remove(model.id);
      _errorsByModelId.remove(model.id);
      _downloadedModelIds.add(model.id);
      _emitProgress();
      notifyListeners();
    } on FileSystemException catch (e) {
      await _safeDeleteDir(voiceDir);
      _failModel(model.id, _classifyFileSystemError(e));
    } catch (_) {
      await _safeDeleteDir(voiceDir);
      _failModel(
        model.id,
        const ModelDownloadError(
          type: ModelDownloadErrorType.unpackFailed,
          message: 'Failed to unpack voice model. Tap to retry.',
        ),
      );
    } finally {
      if (await archiveFile.exists()) {
        try {
          await archiveFile.delete();
        } catch (_) {}
      }
    }
  }

  static void _extractTarBz2(
    String archivePath,
    String targetDirPath,
    String expectedRootFolder,
  ) {
    final compressed = File(archivePath).readAsBytesSync();
    final tarBytes = BZip2Decoder().decodeBytes(compressed);
    final archive = TarDecoder().decodeBytes(tarBytes);

    final normalizedTarget = p.normalize(p.absolute(targetDirPath));

    for (final entry in archive) {
      var entryName = entry.name.replaceAll('\\', '/');
      while (entryName.startsWith('./')) {
        entryName = entryName.substring(2);
      }
      if (entryName == '$expectedRootFolder/' ||
          entryName == expectedRootFolder) {
        continue;
      }
      if (entryName.startsWith('$expectedRootFolder/')) {
        entryName = entryName.substring(expectedRootFolder.length + 1);
      }
      if (entryName.isEmpty) continue;

      final outPath = p.normalize(p.join(normalizedTarget, entryName));
      if (!p.isWithin(normalizedTarget, outPath)) {
        throw const FormatException('Archive contains unsafe path.');
      }

      if (entry.isFile) {
        final outFile = File(outPath);
        outFile.parent.createSync(recursive: true);
        outFile.writeAsBytesSync(entry.content as List<int>);
      } else {
        Directory(outPath).createSync(recursive: true);
      }
    }
  }

  ModelDownloadError _classifyTaskException(TaskException? exception) {
    if (exception is TaskConnectionException) {
      return const ModelDownloadError(
        type: ModelDownloadErrorType.noNetwork,
        message: 'No internet connection. Check your network and try again.',
      );
    }
    if (exception is TaskFileSystemException) {
      final desc = exception.description.toLowerCase();
      if (desc.contains('space') ||
          desc.contains('enospc') ||
          desc.contains('full')) {
        return const ModelDownloadError(
          type: ModelDownloadErrorType.insufficientStorage,
          message: 'Not enough storage space to install this voice.',
        );
      }
    }
    final desc = exception?.description.toLowerCase() ?? '';
    if (desc.contains('network') ||
        desc.contains('socket') ||
        desc.contains('host') ||
        desc.contains('offline') ||
        desc.contains('connection')) {
      return const ModelDownloadError(
        type: ModelDownloadErrorType.noNetwork,
        message: 'No internet connection. Check your network and try again.',
      );
    }
    return const ModelDownloadError(
      type: ModelDownloadErrorType.interrupted,
      message: 'Download was interrupted. Tap to retry.',
    );
  }

  ModelDownloadError _classifyFileSystemError(FileSystemException e) {
    final code = e.osError?.errorCode;
    final msg = '${e.message} ${e.osError?.message ?? ''}'.toLowerCase();
    // ENOSPC is 28 on POSIX/Android, ERROR_DISK_FULL is 112 on Windows.
    if (code == 28 ||
        code == 112 ||
        msg.contains('no space') ||
        msg.contains('enospc') ||
        msg.contains('disk full')) {
      return const ModelDownloadError(
        type: ModelDownloadErrorType.insufficientStorage,
        message: 'Not enough storage space to install this voice.',
      );
    }
    return const ModelDownloadError(
      type: ModelDownloadErrorType.unpackFailed,
      message: 'Failed to unpack voice model. Tap to retry.',
    );
  }

  void _failModel(String modelId, ModelDownloadError error) {
    _downloadingModelIds.remove(modelId);
    _installingModelIds.remove(modelId);
    _downloadedModelIds.remove(modelId);
    _progressByModelId.remove(modelId);
    _errorsByModelId[modelId] = error;
    _emitProgress();
    _safeNotifyListeners();
  }

  Future<void> _cleanupModelFiles(RemoteModel model) async {
    final voiceDir = await modelDirectoryFor(model);
    final archiveFile = await archiveFileFor(model);
    await _safeDeleteDir(voiceDir);
    if (await archiveFile.exists()) {
      try {
        await archiveFile.delete();
      } catch (_) {}
    }
  }

  Future<void> _safeDeleteDir(Directory dir) async {
    if (await dir.exists()) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  }

  RemoteModel? _findModel(String id) {
    for (final m in _catalog) {
      if (m.id == id) return m;
    }
    return null;
  }

  void _emitProgress() {
    if (!_progressStreamController.isClosed) {
      _progressStreamController.add(Map.unmodifiable(_progressByModelId));
    }
  }

  void _safeNotifyListeners() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _eventSubscription?.cancel();
    _progressStreamController.close();
    super.dispose();
  }
}

class DownloadException implements Exception {
  final String message;
  const DownloadException(this.message);
  @override
  String toString() => message;
}
