import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../../core/constants/models_directory.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/models/remote_model.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../../services/model_downloader_service.dart';
import '../../../../services/tts_service.dart';
import '../../../theme/presentation/providers/theme_provider.dart';

class ModelManagerScreen extends StatefulWidget {
  const ModelManagerScreen({super.key});

  @override
  State<ModelManagerScreen> createState() => _ModelManagerScreenState();
}

class _ModelManagerScreenState extends State<ModelManagerScreen> {
  late final TTSService _ttsService;
  Map<String, List<RemoteModel>>? _cachedGroupedModels;

  @override
  void initState() {
    super.initState();
    _ttsService = sl<TTSService>();
  }

  Future<void> _setActiveModel(RemoteModel model) async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    try {
      await _ttsService.setActiveModel(model);
      if (mounted) {
        Navigator.pop(context);
        final l10n = AppLocalizations.of(context)!;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.modelActivated(model.name)),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppLocalizations.of(context)!.modelActivateFailed),
            backgroundColor: Colors.red,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Future<void> _confirmDeleteModel(
    ModelDownloaderService downloader,
    RemoteModel model,
    bool isActive,
  ) async {
    final l10n = AppLocalizations.of(context)!;
    if (model.isBundled) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(l10n.modelCannotDeleteDefault),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.modelDeleteTitle),
        content: Text(l10n.modelDeleteConfirm(model.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.genericCancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: Text(l10n.genericDelete),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    try {
      if (isActive) {
        await _ttsService.setActiveModel(ModelsDirectory.defaultBundledModel);
      }
      await downloader.deleteModel(model);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.modelDeleted),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.modelDeleteFailed),
            backgroundColor: Colors.red,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final downloader = context.watch<ModelDownloaderService>();
    final allModels = downloader.allModels;

    // Memoize grouped models - only recalculate when allModels changes
    final totalCachedCount =
        _cachedGroupedModels?.values.fold<int>(0, (sum, l) => sum + l.length);
    if (_cachedGroupedModels == null || totalCachedCount != allModels.length) {
      _cachedGroupedModels = {};
      for (var model in allModels) {
        _cachedGroupedModels!.putIfAbsent(model.language, () => []).add(model);
      }
    }

    final isDarkMode = context.select<ThemeProvider, bool>((p) => p.isDarkMode);
    final activeColor = Theme.of(context).colorScheme.primary;
    final isLoading = downloader.isLoadingModels;
    // Use context.select to get active model ID - prevents full rebuilds
    final activeModelId = context.select<TTSService, String>(
      (s) => s.activeModel.id,
    );

    return Scaffold(
      appBar: AppBar(
        title: Text(AppLocalizations.of(context)!.modelManagerTitle),
        centerTitle: true,
        elevation: 0,
      ),
      body: isLoading
          ? const Center(child: CircularProgressIndicator())
          : CustomScrollView(
              slivers: [
                if (downloader.initError != null)
                  SliverToBoxAdapter(
                    child: Container(
                      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.red.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: Colors.red.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.warning_amber_rounded,
                            color: Colors.red,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              downloader.initError!,
                              style: const TextStyle(
                                color: Colors.red,
                                fontSize: 13,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ..._cachedGroupedModels!.entries.map((entry) {
                  final language = entry.key;
                  final models = entry.value;

                  return SliverMainAxisGroup(
                    slivers: [
                      SliverPersistentHeader(
                        pinned: true,
                        delegate: _LanguageHeaderDelegate(
                          language: language,
                          isDarkMode: isDarkMode,
                          themeColor: Theme.of(context).scaffoldBackgroundColor,
                        ),
                      ),
                      SliverList(
                        delegate: SliverChildBuilderDelegate((context, index) {
                          final model = models[index];
                          return _buildModelCard(
                            downloader,
                            model,
                            activeColor,
                            isDarkMode,
                            activeModelId,
                          );
                        }, childCount: models.length),
                      ),
                    ],
                  );
                }),
                const SliverPadding(padding: EdgeInsets.only(bottom: 20)),
              ],
            ),
    );
  }

  Widget _buildModelCard(
    ModelDownloaderService downloader,
    RemoteModel model,
    Color activeColor,
    bool isDarkMode,
    String activeModelId,
  ) {
    final l10n = AppLocalizations.of(context)!;
    final isActive = activeModelId == model.id;
    final status = downloader.statusFor(model.id);
    final isDownloaded = downloader.isDownloaded(model.id);
    final progress = downloader.progressFor(model.id);
    final error = downloader.errorFor(model.id);

    final cardColor = isDarkMode ? const Color(0xFF1E1E1E) : Colors.white;
    final borderColor = isActive
        ? activeColor
        : (isDarkMode ? Colors.grey[800]! : Colors.grey[200]!);

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor, width: isActive ? 2 : 1),
        boxShadow: [
          if (!isDarkMode)
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () {
            if (isDownloaded) {
              if (!isActive) {
                _setActiveModel(model);
              }
            } else if (status == ModelDownloadStatus.notDownloaded ||
                status == ModelDownloadStatus.error) {
              downloader.downloadModel(model);
            }
          },
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: isActive
                            ? activeColor.withValues(alpha: 0.15)
                            : (isDarkMode
                                ? Colors.grey[800]
                                : Colors.grey[100]),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.record_voice_over_rounded,
                        color: isActive
                            ? activeColor
                            : (isDarkMode
                                ? Colors.grey[400]
                                : Colors.grey[600]),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            model.name,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: isDarkMode
                                      ? Colors.grey[800]
                                      : Colors.grey[200],
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  l10n.modelQuality(model.quality),
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                    color: isDarkMode
                                        ? Colors.grey[300]
                                        : Colors.grey[700],
                                  ),
                                ),
                              ),
                              if (model.isBundled)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isDarkMode
                                        ? Colors.green.withValues(alpha: 0.15)
                                        : Colors.green.withValues(alpha: 0.08),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    l10n.modelBundled,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w500,
                                      color: isDarkMode
                                          ? Colors.green[300]
                                          : Colors.green[700],
                                    ),
                                  ),
                                )
                              else if (model.sizeBytes > 0)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isDarkMode
                                        ? Colors.blueGrey.withValues(alpha: 0.2)
                                        : Colors.blueGrey
                                            .withValues(alpha: 0.1),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    l10n.modelStorageSize(
                                      model.sizeMb.toStringAsFixed(1),
                                    ),
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w500,
                                      color: isDarkMode
                                          ? Colors.blueGrey[200]
                                          : Colors.blueGrey[700],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    _buildTrailingAction(
                      downloader,
                      model,
                      isActive,
                      status,
                      progress,
                    ),
                  ],
                ),
                if (status == ModelDownloadStatus.downloading) ...[
                  const SizedBox(height: 12),
                  LinearProgressIndicator(
                    value: progress > 0 ? progress : null,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    l10n.modelDownloading((progress * 100).round().toString()),
                    style: TextStyle(
                      fontSize: 12,
                      color: isDarkMode ? Colors.grey[400] : Colors.grey[600],
                    ),
                  ),
                ] else if (status == ModelDownloadStatus.installing) ...[
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(),
                  const SizedBox(height: 4),
                  Text(
                    l10n.modelInstalling,
                    style: TextStyle(
                      fontSize: 12,
                      color: isDarkMode ? Colors.grey[400] : Colors.grey[600],
                    ),
                  ),
                ] else if (status == ModelDownloadStatus.error &&
                    error != null) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      const Icon(
                        Icons.error_outline,
                        size: 16,
                        color: Colors.red,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          error.message,
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.red,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTrailingAction(
    ModelDownloaderService downloader,
    RemoteModel model,
    bool isActive,
    ModelDownloadStatus status,
    double progress,
  ) {
    final l10n = AppLocalizations.of(context)!;

    if (status == ModelDownloadStatus.downloading) {
      return IconButton(
        tooltip: l10n.modelCancelDownload,
        icon: const Icon(Icons.close_rounded),
        onPressed: () => downloader.cancelDownload(model),
      );
    }

    if (status == ModelDownloadStatus.installing) {
      return const SizedBox(
        width: 24,
        height: 24,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }

    if (status == ModelDownloadStatus.notDownloaded ||
        status == ModelDownloadStatus.error) {
      return IconButton(
        tooltip: l10n.modelDownloadVoice,
        icon: Icon(
          status == ModelDownloadStatus.error
              ? Icons.refresh_rounded
              : Icons.download_rounded,
          color: Theme.of(context).colorScheme.primary,
        ),
        onPressed: () => downloader.downloadModel(model),
      );
    }

    // Downloaded or bundled
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isActive)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.green.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: Colors.green.withValues(alpha: 0.5),
                width: 1.5,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.check_circle_rounded,
                  size: 16,
                  color: Colors.green,
                ),
                const SizedBox(width: 4),
                Text(
                  l10n.modelActive,
                  style: const TextStyle(
                    color: Colors.green,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        if (!model.isBundled)
          IconButton(
            tooltip: l10n.modelDeleteVoice,
            icon: const Icon(Icons.delete_outline_rounded, color: Colors.red),
            onPressed: () => _confirmDeleteModel(downloader, model, isActive),
          ),
      ],
    );
  }
}

class _LanguageHeaderDelegate extends SliverPersistentHeaderDelegate {
  final String language;
  final bool isDarkMode;
  final Color themeColor;

  _LanguageHeaderDelegate({
    required this.language,
    required this.isDarkMode,
    required this.themeColor,
  });

  @override
  double get minExtent => 50.0;

  @override
  double get maxExtent => 50.0;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return Container(
      color: themeColor.withValues(alpha: 0.98),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      alignment: Alignment.centerLeft,
      child: Text(
        language,
        style: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.5,
          color: isDarkMode ? Colors.white : Colors.black87,
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(_LanguageHeaderDelegate oldDelegate) {
    return oldDelegate.language != language ||
        oldDelegate.isDarkMode != isDarkMode ||
        oldDelegate.themeColor != themeColor;
  }
}
