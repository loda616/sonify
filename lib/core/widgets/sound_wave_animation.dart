import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../themes/theme_config.dart';
import 'wave_paths.dart';

/// The logo's three overlapping bands, shared by splash, generation and playback.
class SoundWaveAnimation extends StatefulWidget {
  const SoundWaveAnimation({
    super.key,
    this.width = 112,
    this.color,
    this.isAnimating = false,
    this.calm = false,
    this.formation = 1,
    this.progress,
    this.flatline = false,
  });

  final double width;
  final Color? color;
  final bool isAnimating, calm, flatline;
  final double formation;
  final double? progress;

  @override
  State<SoundWaveAnimation> createState() => _SoundWaveAnimationState();
}

class _SoundWaveAnimationState extends State<SoundWaveAnimation>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(vsync: this);

  void _update() {
    if (widget.isAnimating &&
        !widget.flatline &&
        !MediaQuery.disableAnimationsOf(context)) {
      final period = Duration(milliseconds: widget.calm ? 3200 : 1800);
      if (!_pulse.isAnimating || _pulse.duration != period) {
        _pulse.duration = period;
        _pulse.repeat();
      }
    } else {
      _pulse.stop();
      _pulse.value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _update();
  }

  @override
  void didUpdateWidget(SoundWaveAnimation oldWidget) {
    super.didUpdateWidget(oldWidget);
    _update();
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    final color =
        widget.color ??
        (Theme.of(context).brightness == Brightness.dark
            ? sonifyCyan
            : sonifyBlue);
    return TweenAnimationBuilder<double>(
      tween: Tween(end: widget.flatline ? 0 : 1),
      duration: Duration(milliseconds: reduced ? 0 : 320),
      curve: Curves.easeInOutCubic,
      builder:
          (_, alive, __) => AnimatedBuilder(
            animation: _pulse,
            builder: (_, __) {
              final breath = (1 - math.cos(_pulse.value * 2 * math.pi)) / 2;
              return Transform.scale(
                scale: 1 + breath * (widget.calm ? .01 : .03),
                child: CustomPaint(
                  size: Size(
                    widget.width,
                    widget.width * waveHeight / waveWidth,
                  ),
                  painter: SonifyWavePainter(
                    color: color,
                    rtl: Directionality.of(context) == TextDirection.rtl,
                    progress: widget.flatline ? null : widget.progress,
                    formation: reduced ? 1 : widget.formation,
                    alive: alive,
                  ),
                ),
              );
            },
          ),
    );
  }
}

class SonifyWavePainter extends CustomPainter {
  const SonifyWavePainter({
    required this.color,
    this.rtl = false,
    this.progress,
    this.formation = 1,
    this.alive = 1,
  });

  final Color color;
  final bool rtl;
  final double? progress;
  final double formation, alive;

  static final _bands =
      waveContours.map((contours) {
        final path = Path()..fillType = PathFillType.evenOdd;
        for (final points in contours) {
          path.moveTo((points[0] + points[2]) / 2, (points[1] + points[3]) / 2);
          for (int i = 2; i <= points.length; i += 2) {
            final j = i % points.length, k = (i + 2) % points.length;
            path.quadraticBezierTo(
              points[j],
              points[j + 1],
              (points[j] + points[k]) / 2,
              (points[j + 1] + points[k + 1]) / 2,
            );
          }
          path.close();
        }
        return path;
      }).toList();

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    Rect portion(double start, double end) => Rect.fromLTRB(
      size.width * (rtl ? 1 - end : start),
      -4,
      size.width * (rtl ? 1 - start : end),
      size.height + 4,
    );
    final shape = formation * alive;
    final line =
        Paint()
          ..strokeCap = StrokeCap.round
          ..strokeWidth = math.min(3.0, size.height * .13)
          ..color = color.withValues(
            alpha: color.a * (.4 + .6 * alive) * (1 - shape),
          );
    if (shape < 1) {
      canvas.drawLine(
        Offset(0, size.height / 2),
        Offset(size.width, size.height / 2),
        line,
      );
    }
    if (shape <= 0) return;
    // Use a single opacity layer so overlaps in the unfilled area stay dim.
    void draw(double start, double end, double strength) {
      if (end <= start) return;
      canvas.save();
      canvas.clipRect(portion(start, end));
      final opacity = strength * color.a * alive;
      if (opacity < 1) {
        canvas.saveLayer(
          null,
          Paint()..color = Colors.white.withValues(alpha: opacity),
        );
      }
      canvas.translate(0, size.height / 2);
      canvas.scale(size.width / waveWidth, size.height / waveHeight * shape);
      canvas.translate(0, -waveHeight / 2);
      final offset = 3 * math.sin(math.pi * shape);
      for (var i = 0; i < _bands.length; i++) {
        canvas.save();
        canvas.translate(0, (i - 1) * offset);
        canvas.drawPath(
          _bands[i],
          Paint()..color = color.withValues(alpha: const [.32, .55, 1.0][i]),
        );
        canvas.restore();
      }
      if (opacity < 1) canvas.restore();
      canvas.restore();
    }

    final fill = (progress ?? 1).clamp(0.0, 1.0);
    draw(0, math.min(fill, formation), 1);
    draw(fill, formation, .25);
  }

  @override
  bool shouldRepaint(SonifyWavePainter old) =>
      color != old.color ||
      rtl != old.rtl ||
      progress != old.progress ||
      formation != old.formation ||
      alive != old.alive;
}
