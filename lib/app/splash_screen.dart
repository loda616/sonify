import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/di/service_locator.dart';
import '../core/themes/theme_config.dart';
import '../core/widgets/sound_wave_animation.dart';
import '../l10n/app_localizations.dart';
import '../services/audio_storage_service.dart';
import '../services/model_downloader_service.dart';
import '../services/tts_service.dart';
import 'home_screen.dart';

enum _Phase { preparing, ready, failed }

class SplashScreen extends StatefulWidget {
  const SplashScreen({
    super.key,
    this.onInitializeOverride,
    this.ttsServiceOverride,
    this.downloaderOverride,
    this.homeBuilder,
  });

  final Future<void> Function()? onInitializeOverride;
  final TTSService? ttsServiceOverride;
  final ModelDownloaderService? downloaderOverride;
  final WidgetBuilder? homeBuilder;

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with TickerProviderStateMixin {
  static const _preparedKey = 'voice_prepared';
  static const _transition = Duration(milliseconds: 400);
  late final _intro = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1130),
  );
  late final _exit = AnimationController(vsync: this, duration: _transition);
  final _noProgress = ValueNotifier<double?>(null);
  TTSService? _tts;
  Timer? _slowTimer, _statusTimer;
  _Phase _phase = _Phase.preparing;
  bool _first = false;
  bool _slow = false;
  bool _visibleStatus = false;
  bool _reduced = false;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = MediaQuery.disableAnimationsOf(context);
    if (!_started) {
      _started = true;
      unawaited(_start(retry: false));
    } else if (_reduced) {
      _intro.value = 1;
    }
  }

  Future<void> _initialize(bool retry) async {
    if (widget.onInitializeOverride != null) {
      await widget.onInitializeOverride!();
      return;
    }
    if (widget.ttsServiceOverride == null ||
        widget.downloaderOverride == null) {
      initServiceLocatorSync();
    }
    final downloader =
        widget.downloaderOverride ?? sl<ModelDownloaderService>();
    final tts = _tts = widget.ttsServiceOverride ?? sl<TTSService>();
    // Download recovery must never block use of the bundled voice on failure.
    try {
      if (retry) {
        await downloader.reinitialize();
      } else {
        await downloader.initialize();
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Downloader recovery failed: $e');
    }
    if (sl.isRegistered<AudioStorageService>()) {
      unawaited(
        sl<AudioStorageService>().cleanupTempFiles().catchError((Object e) {
          if (kDebugMode) debugPrint('Temporary audio cleanup failed: $e');
        }),
      );
    }
    if (retry) {
      await tts.reinitialize();
    } else {
      await tts.ensureInitialized();
    }
  }

  Future<void> _start({required bool retry}) async {
    if (retry && _phase != _Phase.failed) return;
    setState(() {
      _phase = _Phase.preparing;
      _slow = false;
      _visibleStatus = false;
    });
    if (_reduced) {
      _intro.value = 1;
    } else {
      _intro.forward(from: retry ? .22 : 0);
    }
    _statusTimer = Timer(const Duration(milliseconds: 950), () {
      if (mounted) setState(() => _visibleStatus = true);
    });
    _slowTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _slow = true);
    });

    // The preference only changes the copy. Never wait on it to open Home.
    if (!retry && widget.onInitializeOverride == null) {
      unawaited(_readLaunchState());
    }
    try {
      await _initialize(retry);
      if (!mounted) return;
      if (widget.onInitializeOverride == null) unawaited(_markPrepared());
      setState(() {
        _visibleStatus = _visibleStatus || (_first && _intro.value >= .665);
        _phase = _Phase.ready;
      });
      _intro.stop();
      _exit.forward();
      Navigator.of(context).pushReplacement<void, void>(
        PageRouteBuilder<void>(
          transitionDuration:
              _reduced ? const Duration(milliseconds: 140) : _transition,
          pageBuilder:
              (ctx, _, __) =>
                  widget.homeBuilder?.call(ctx) ?? const HomeScreen(),
          transitionsBuilder:
              (_, animation, __, child) => FadeTransition(
                opacity: animation.drive(
                  CurveTween(curve: Curves.easeInOutCubic),
                ),
                child: child,
              ),
        ),
      );
    } catch (e) {
      if (kDebugMode) debugPrint('Voice startup failed: $e');
      if (mounted) {
        _intro.value = 1;
        setState(() => _phase = _Phase.failed);
      }
    } finally {
      _statusTimer?.cancel();
      _slowTimer?.cancel();
    }
  }

  Future<void> _readLaunchState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (mounted && _phase == _Phase.preparing) {
        setState(() => _first = !(prefs.getBool(_preparedKey) ?? false));
      }
    } catch (_) {
      // A missing preference must not prevent speech startup.
    }
  }

  Future<void> _markPrepared() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_preparedKey) != true) {
        await prefs.setBool(_preparedKey, true);
      }
    } catch (_) {
      // The next launch can still use the cached voice.
    }
  }

  @override
  void dispose() {
    _statusTimer?.cancel();
    _slowTimer?.cancel();
    _intro.dispose();
    _exit.dispose();
    _noProgress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AppLocalizations.of(context)!;
    final failed = _phase == _Phase.failed;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: sonifyNavy,
      ),
      child: Scaffold(
        backgroundColor: sonifyNavy,
        body: AnimatedBuilder(
          animation: Listenable.merge([_intro, _exit]),
          builder: (context, _) {
            final t = _intro.value * 1130;
            final exit = _reduced ? 0.0 : _exit.value;
            double reveal(double start, double duration) => Curves.easeOutCubic
                .transform(((t - start) / duration).clamp(0.0, 1.0));
            // A fast initialization finishes the drawing during the outgoing
            // transition, without holding the route for an animation timer.
            final finish = Curves.easeOutCubic.transform(
              (exit * 3).clamp(0.0, 1.0),
            );
            final shape = math.max(reveal(250, 500), finish);
            final pulse = math.sin(math.pi * (exit * 2).clamp(0.0, 1.0));
            final travel = Curves.easeInOutCubic.transform(exit);
            final name = math.max(reveal(750, 300), finish);
            final tagline = math.max(reveal(830, 300), finish);
            final status = switch (_phase) {
              _Phase.failed => strings.splashFailed,
              _Phase.ready => _visibleStatus ? strings.splashReady : '',
              _Phase.preparing when _slow => strings.splashSlow,
              _Phase.preparing when _first && t >= 750 =>
                strings.splashPreparing,
              _Phase.preparing when _visibleStatus => strings.splashLoading,
              _ => '',
            };
            return DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, -.32),
                  radius: .73,
                  colors: [
                    sonifyCyan.withValues(alpha: .12 + pulse * .07),
                    sonifyCyan.withValues(alpha: 0),
                  ],
                ),
              ),
              child: SafeArea(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final h = constraints.maxHeight;
                    final w = math.min(248.0, constraints.maxWidth * .76);
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        Positioned(
                          top: h * .06,
                          bottom: h * .27,
                          left: 12,
                          right: 12,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Transform.translate(
                                  offset: Offset(0, -travel * h * .21),
                                  child: Transform.scale(
                                    scale: 1 + .06 * pulse - travel * .64,
                                    child: Opacity(
                                      opacity: math.max(reveal(0, 250), finish),
                                      child: ValueListenableBuilder<double?>(
                                        valueListenable:
                                            _tts?.copyProgress ?? _noProgress,
                                        builder:
                                            (_, progress, __) =>
                                                SoundWaveAnimation(
                                                  width: w,
                                                  color: sonifyCyan,
                                                  formation: shape,
                                                  progress:
                                                      _phase == _Phase.preparing
                                                          ? progress
                                                          : null,
                                                  isAnimating:
                                                      _phase ==
                                                          _Phase.preparing &&
                                                      shape == 1,
                                                  calm: _slow,
                                                  flatline: failed,
                                                ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 22),
                                Opacity(
                                  opacity: name,
                                  child: Transform.translate(
                                    offset: Offset(0, 7 * (1 - name)),
                                    child: Text(
                                      strings.appTitle,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w800,
                                        fontSize: 38,
                                        height: 1.15,
                                        letterSpacing: .5,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Opacity(
                                  opacity: tagline,
                                  child: Text(
                                    strings.splashTagline,
                                    style: const TextStyle(
                                      color: sonifyMuted,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w400,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Positioned(
                          top: h * .73,
                          bottom: h * .025,
                          left: 20,
                          right: 20,
                          child: Column(
                            children: [
                              SizedBox(
                                height: h * .105,
                                child: Center(
                                  child: Semantics(
                                    liveRegion: true,
                                    child: FittedBox(
                                      fit: BoxFit.scaleDown,
                                      child: SizedBox(
                                        width: math.max(
                                          236.0 *
                                              MediaQuery.textScalerOf(
                                                context,
                                              ).scale(14) /
                                              14,
                                          constraints.maxWidth - 40,
                                        ),
                                        child: Text(
                                          status,
                                          textAlign: TextAlign.center,
                                          maxLines: 2,
                                          style: const TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w400,
                                            color: sonifyMuted,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              if (failed)
                                Flexible(
                                  child: FilledButton(
                                    style: FilledButton.styleFrom(
                                      backgroundColor: sonifyCyan,
                                      foregroundColor: sonifyNavy,
                                    ),
                                    onPressed: () => _start(retry: true),
                                    child: Text(strings.splashRetry),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
