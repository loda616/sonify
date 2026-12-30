import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:sonify/core/di/service_locator.dart';
import 'package:sonify/l10n/app_localizations.dart';
import 'package:sonify/services/audio_storage_service.dart';
import 'package:sonify/services/model_downloader_service.dart';
import 'package:sonify/services/tts_service.dart';
import 'home_screen.dart';

enum _SplashStatus { loading, preparing, ready, failed }

/// Identifies which startup stage failed so the user gets a plain-language message.
enum StartupFailureStage { assetCopy, engineInit, downloader }

class SplashScreen extends StatefulWidget {
  final Future<void> Function()? onInitializeOverride;
  final TTSService? ttsServiceOverride;
  final ModelDownloaderService? downloaderOverride;
  final WidgetBuilder? homeBuilder;

  const SplashScreen({
    super.key,
    this.onInitializeOverride,
    this.ttsServiceOverride,
    this.downloaderOverride,
    this.homeBuilder,
  });

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _animationController;
  late Animation<double> _fadeInAnimation;
  late Animation<double> _scaleAnimation;
  _SplashStatus _status = _SplashStatus.loading;
  StartupFailureStage? _failedStage;
  bool _hasError = false;
  bool _isInitializing = false;
  TTSService? _ttsService;

  @override
  void initState() {
    super.initState();

    _animationController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    );

    _fadeInAnimation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _animationController,
        curve: const Interval(0.0, 0.5, curve: Curves.easeIn),
      ),
    );

    _scaleAnimation = Tween<double>(begin: 0.8, end: 1.0).animate(
      CurvedAnimation(
        parent: _animationController,
        curve: const Interval(0.2, 0.8, curve: Curves.easeOutBack),
      ),
    );

    _animationController.forward();
    unawaited(_initializeApp(isRetry: false));
  }

  /// Single-flight startup & retry routine.
  ///
  /// Routes all TTS initialization strictly through [TTSService]'s serialized
  /// queue (`ensureInitialized` on cold start, `reinitialize` on retry) — never
  /// touches `TtsEngine` directly.
  Future<void> _initializeApp({required bool isRetry}) async {
    if (_isInitializing) return;
    _isInitializing = true;

    if (mounted) {
      setState(() {
        _status = _SplashStatus.preparing;
        _hasError = false;
        _failedStage = null;
      });
    }

    try {
      if (widget.onInitializeOverride != null) {
        await widget.onInitializeOverride!();
      } else {
        if (widget.ttsServiceOverride == null ||
            widget.downloaderOverride == null) {
          initServiceLocatorSync();
        }

        final downloader =
            widget.downloaderOverride ?? sl<ModelDownloaderService>();
        final ttsService = widget.ttsServiceOverride ?? sl<TTSService>();

        if (mounted) {
          setState(() => _ttsService = ttsService);
        }

        // Model downloader init failure must NOT block the bundled voice.
        try {
          if (isRetry) {
            await downloader.reinitialize();
          } else {
            await downloader.initialize();
          }
        } catch (e) {
          if (kDebugMode) {
            debugPrint('ModelDownloaderService init failed (non-fatal): $e');
          }
        }

        // Intentional fire-and-forget temp file cleanup with error handling.
        if (sl.isRegistered<AudioStorageService>()) {
          unawaited(
            sl<AudioStorageService>().cleanupTempFiles().catchError((Object e) {
              if (kDebugMode) debugPrint('Temp cleanup failed: $e');
            }),
          );
        }

        // Route model initialization through TTSService's serialized queue.
        if (isRetry) {
          await ttsService.reinitialize();
        } else {
          await ttsService.ensureInitialized();
        }
      }

      if (mounted) {
        setState(() => _status = _SplashStatus.ready);
      }
      await Future.delayed(const Duration(milliseconds: 500));

      if (mounted) {
        Navigator.of(context).pushReplacement(
          PageRouteBuilder(
            pageBuilder: (ctx, __, ___) => widget.homeBuilder != null
                ? widget.homeBuilder!(ctx)
                : const HomeScreen(),
            transitionsBuilder: (_, animation, __, child) {
              return FadeTransition(opacity: animation, child: child);
            },
            transitionDuration: const Duration(milliseconds: 400),
          ),
        );
      }
    } catch (e) {
      if (kDebugMode) debugPrint('App initialization failed: $e');
      final stage = _classifyFailureStage(e);
      if (mounted) {
        _animationController.stop();
        setState(() {
          _status = _SplashStatus.failed;
          _failedStage = stage;
          _hasError = true;
        });
      }
    } finally {
      _isInitializing = false;
    }
  }

  StartupFailureStage _classifyFailureStage(Object error) {
    if (error is FileSystemException) {
      return StartupFailureStage.assetCopy;
    }
    final msg = error.toString().toLowerCase();
    if (msg.contains('asset') || msg.contains('copy') || msg.contains('manifest')) {
      return StartupFailureStage.assetCopy;
    }
    return StartupFailureStage.engineInit;
  }

  void _onRetryPressed() {
    if (_isInitializing) return;
    _animationController.forward(from: 0.0);
    unawaited(_initializeApp(isRetry: true));
  }

  @override
  void dispose() {
    _animationController.dispose();
    super.dispose();
  }

  String _resolveStatusText(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (l10n == null) return '';
    switch (_status) {
      case _SplashStatus.loading:
        return l10n.splashLoading;
      case _SplashStatus.preparing:
        return l10n.splashPreparing;
      case _SplashStatus.ready:
        return l10n.splashReady;
      case _SplashStatus.failed:
        switch (_failedStage) {
          case StartupFailureStage.assetCopy:
            return l10n.splashErrorAssetCopy;
          case StartupFailureStage.downloader:
            return l10n.splashErrorDownloader;
          case StartupFailureStage.engineInit:
          case null:
            return l10n.splashErrorEngineInit;
        }
    }
  }

  Widget _buildLogo() {
    return Container(
      width: 180,
      height: 180,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(36),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.3),
            blurRadius: 24,
            spreadRadius: 2,
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(36),
        child: Image.asset(
          'assets/images/sonify-logo.png',
          fit: BoxFit.cover,
        ),
      ),
    );
  }

  Widget _buildProgressOrError(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (_hasError) {
      return ElevatedButton.icon(
        onPressed: _isInitializing ? null : _onRetryPressed,
        icon: const Icon(Icons.refresh),
        label: Text(l10n?.splashRetry ?? 'Retry'),
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.white,
          foregroundColor: const Color(0xFF1A3684),
        ),
      );
    }

    final ttsService = _ttsService;
    if (ttsService != null) {
      return ValueListenableBuilder<double?>(
        valueListenable: ttsService.copyProgress,
        builder: (context, progress, _) {
          return SizedBox(
            width: 140,
            child: LinearProgressIndicator(
              value: progress,
              backgroundColor: Colors.white.withValues(alpha: 0.15),
              valueColor: const AlwaysStoppedAnimation<Color>(
                Color(0xFF00D8FF),
              ),
              minHeight: 4,
              borderRadius: BorderRadius.circular(2),
            ),
          );
        },
      );
    }

    return SizedBox(
      width: 140,
      child: LinearProgressIndicator(
        backgroundColor: Colors.white.withValues(alpha: 0.15),
        valueColor: const AlwaysStoppedAnimation<Color>(
          Color(0xFF00D8FF),
        ),
        minHeight: 4,
        borderRadius: BorderRadius.circular(2),
      ),
    );
  }

  Widget _buildStatusText(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 32),
      child: Text(
        _resolveStatusText(context),
        textAlign: TextAlign.center,
        style: const TextStyle(
          color: Colors.white70,
          fontSize: 14,
          letterSpacing: 0.3,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const Color bgColor = Color(0xFF1A3684);

    return Scaffold(
      backgroundColor: bgColor,
      body: Center(
        child: AnimatedBuilder(
          animation: _animationController,
          builder: (context, child) {
            return FadeTransition(
              opacity: _fadeInAnimation,
              child: ScaleTransition(
                scale: _scaleAnimation,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _buildLogo(),
                    const SizedBox(height: 48),
                    _buildProgressOrError(context),
                    const SizedBox(height: 24),
                    _buildStatusText(context),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
