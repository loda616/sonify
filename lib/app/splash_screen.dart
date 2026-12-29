import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:sonify/core/di/service_locator.dart';
import 'package:sonify/l10n/app_localizations.dart';
import 'package:sonify/services/audio_storage_service.dart';
import 'package:sonify/services/model_downloader_service.dart';
import 'package:sonify/services/tts_engine.dart';
import 'home_screen.dart';

enum _SplashStatus { loading, preparing, ready, failed }

class SplashScreen extends StatefulWidget {
  final Future<void> Function()? onInitializeOverride;

  const SplashScreen({super.key, this.onInitializeOverride});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _animationController;
  late Animation<double> _fadeInAnimation;
  late Animation<double> _scaleAnimation;
  _SplashStatus _status = _SplashStatus.loading;
  bool _hasError = false;
  TtsEngine? _engine;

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
    unawaited(_initializeApp());
  }

  Future<void> _initializeApp() async {
    try {
      if (mounted) {
        setState(() {
          _status = _SplashStatus.preparing;
          _hasError = false;
        });
      }

      if (widget.onInitializeOverride != null) {
        await widget.onInitializeOverride!();
      } else {
        // Ensure DI is registered even in standalone widget tests.
        initServiceLocatorSync();

        // Model downloader init failure must NOT block the bundled voice.
        try {
          await sl<ModelDownloaderService>().initialize();
        } catch (e) {
          if (kDebugMode) {
            debugPrint('ModelDownloaderService init failed (non-fatal): $e');
          }
        }

        // Intentional fire-and-forget temp file cleanup with error handling.
        unawaited(
          sl<AudioStorageService>().cleanupTempFiles().catchError((Object e) {
            if (kDebugMode) debugPrint('Temp cleanup failed: $e');
          }),
        );

        final engine = sl<TtsEngine>();
        if (mounted) {
          setState(() => _engine = engine);
        }
        await engine.initialize();
      }

      if (mounted) {
        setState(() => _status = _SplashStatus.ready);
      }
      await Future.delayed(const Duration(milliseconds: 500));

      if (mounted) {
        Navigator.of(context).pushReplacement(
          PageRouteBuilder(
            pageBuilder: (_, __, ___) => const HomeScreen(),
            transitionsBuilder: (_, animation, __, child) {
              return FadeTransition(opacity: animation, child: child);
            },
            transitionDuration: const Duration(milliseconds: 400),
          ),
        );
      }
    } catch (e) {
      if (kDebugMode) debugPrint('App initialization failed: $e');
      if (mounted) {
        _animationController.stop();
        setState(() {
          _status = _SplashStatus.failed;
          _hasError = true;
        });
      }
    }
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
        return l10n.splashFailed;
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

  Widget _buildProgressOrError() {
    if (_hasError) {
      return const Icon(
        Icons.refresh,
        color: Colors.white70,
        size: 32,
      );
    }

    final engine = _engine;
    if (engine != null) {
      return ValueListenableBuilder<double?>(
        valueListenable: engine.copyProgress,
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
    return Text(
      _resolveStatusText(context),
      style: const TextStyle(
        color: Colors.white70,
        fontSize: 14,
        letterSpacing: 0.3,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const Color bgColor = Color(0xFF1A3684);

    return Scaffold(
      backgroundColor: bgColor,
      body: GestureDetector(
        onTap: _hasError
            ? () {
                setState(() => _hasError = false);
                _animationController.forward(from: 0.0);
                unawaited(_initializeApp());
              }
            : null,
        child: Center(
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
                      _buildProgressOrError(),
                      const SizedBox(height: 24),
                      _buildStatusText(context),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
