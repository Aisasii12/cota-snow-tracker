import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import '../theme/app_theme.dart';

/// Minimalist, non-intrusive ambient snowfall animation rendered behind or over
/// cards/screens when a resort has active snowfall.
class SnowfallAmbient extends StatefulWidget {
  final bool active;
  final int flakeCount;
  final int seed;
  final double maxOpacity;
  final double maxRadius;

  const SnowfallAmbient({
    super.key,
    required this.active,
    this.flakeCount = 16,
    this.seed = 42,
    this.maxOpacity = 0.26,
    this.maxRadius = 2.0,
  });

  @override
  State<SnowfallAmbient> createState() => _SnowfallAmbientState();
}

class _SnowFlake {
  final double xFrac;
  final double yPhase;
  final double speed; // integer cycles per loop for seamless wrap
  final double radius;
  final double opacity;
  final double driftAmp;
  final double driftPhase;

  const _SnowFlake({
    required this.xFrac,
    required this.yPhase,
    required this.speed,
    required this.radius,
    required this.opacity,
    required this.driftAmp,
    required this.driftPhase,
  });
}

class _SnowfallAmbientState extends State<SnowfallAmbient>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late List<_SnowFlake> _flakes;

  @override
  void initState() {
    super.initState();
    _flakes = _generateFlakes();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 9),
    );
    if (widget.active) {
      _ctrl.repeat();
    }
  }

  List<_SnowFlake> _generateFlakes() {
    final rng = math.Random(widget.seed);
    return List.generate(widget.flakeCount, (_) {
      final minR = math.max(0.8, widget.maxRadius * 0.45);
      final r = minR + rng.nextDouble() * (widget.maxRadius - minR);
      final minOp = widget.maxOpacity * 0.38;
      final op = minOp + rng.nextDouble() * (widget.maxOpacity - minOp);
      // Integer speeds (1 or 2 loops per cycle) ensure a perfectly seamless loop with zero jump
      final speed = rng.nextDouble() < 0.65 ? 1.0 : 2.0;
      return _SnowFlake(
        xFrac: rng.nextDouble(),
        yPhase: rng.nextDouble(),
        speed: speed,
        radius: r,
        opacity: op,
        driftAmp: 4.0 + rng.nextDouble() * 8.0,
        driftPhase: rng.nextDouble() * math.pi * 2,
      );
    });
  }

  @override
  void didUpdateWidget(covariant SnowfallAmbient oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.seed != widget.seed ||
        oldWidget.flakeCount != widget.flakeCount ||
        oldWidget.maxOpacity != widget.maxOpacity ||
        oldWidget.maxRadius != widget.maxRadius) {
      _flakes = _generateFlakes();
    }
    if (widget.active && !_ctrl.isAnimating) {
      _ctrl.repeat();
    } else if (!widget.active && _ctrl.isAnimating) {
      _ctrl.stop();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active) return const SizedBox.shrink();
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final isDark = context.cota.isDark;

    return IgnorePointer(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (context, _) => CustomPaint(
            painter: _SnowfallPainter(
              flakes: _flakes,
              progress: reduceMotion ? 0.35 : _ctrl.value,
              isDark: isDark,
            ),
            size: Size.infinite,
          ),
        ),
      ),
    );
  }
}

class _SnowfallPainter extends CustomPainter {
  final List<_SnowFlake> flakes;
  final double progress;
  final bool isDark;

  const _SnowfallPainter({
    required this.flakes,
    required this.progress,
    required this.isDark,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final baseColor = isDark ? const Color(0xFFFFFFFF) : const Color(0xFF60A5FA);
    final paint = Paint()..style = PaintingStyle.fill;

    for (final f in flakes) {
      final t = (f.yPhase + progress * f.speed) % 1.0;
      final y = t * (size.height + f.radius * 4) - f.radius * 2;
      final sway = math.sin(progress * math.pi * 2 + f.driftPhase) * f.driftAmp;
      final x = (f.xFrac * size.width + sway).clamp(-f.radius, size.width + f.radius);
      // Soft fade-in at top and fade-out at bottom edge
      final edgeFade = t < 0.12
          ? (t / 0.12)
          : (t > 0.85 ? ((1.0 - t) / 0.15).clamp(0.0, 1.0) : 1.0);
      paint.color = baseColor.withValues(alpha: (f.opacity * edgeFade).clamp(0.0, 1.0));
      canvas.drawCircle(Offset(x, y), f.radius, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _SnowfallPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.isDark != isDark;
}
