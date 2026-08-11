import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';

/// Layered, animated backdrop for the login surface.
///
/// Composited bottom to top:
///  1. `login_backdrop.png` - a baked aurora gradient, slowly Ken-Burns panned.
///  2. `login_contours.png` - a topographic line texture that drifts sideways.
///  3. Drifting colour orbs painted with a blur mask filter.
///  4. A field of rising particles ("blocks in flight").
///  5. A pulsing concentric shield ring, echoing the product's security story.
///  6. A dark scrim so foreground text always clears contrast requirements.
///
/// All motion derives from three long-period [AnimationController]s, so the
/// loop never visibly repeats. Everything is wrapped in a [RepaintBoundary] and
/// painted with `shouldRepaint` gated on the animation value.
class AnimatedLoginBackground extends StatefulWidget {
  const AnimatedLoginBackground({super.key, this.child});

  final Widget? child;

  @override
  State<AnimatedLoginBackground> createState() =>
      _AnimatedLoginBackgroundState();
}

class _AnimatedLoginBackgroundState extends State<AnimatedLoginBackground>
    with TickerProviderStateMixin {
  /// Slow master clock: orb drift and image panning.
  late final AnimationController _drift = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 42),
  )..repeat();

  /// Medium clock: particle travel.
  late final AnimationController _particles = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 18),
  )..repeat();

  /// Fast clock: shield ring pulse.
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 6),
  )..repeat();

  late final List<_Particle> _seeds = _Particle.generate(46);

  @override
  void dispose() {
    _drift.dispose();
    _particles.dispose();
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        // 1 + 2. Baked imagery, gently panned so the scene never sits still.
        RepaintBoundary(
          child: AnimatedBuilder(
            animation: _drift,
            builder: (BuildContext context, _) {
              final double t = _drift.value * 2 * math.pi;
              return Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  Transform.scale(
                    scale: 1.12 + 0.03 * math.sin(t),
                    child: Transform.translate(
                      offset: Offset(14 * math.sin(t), 10 * math.cos(t * 0.7)),
                      child: Image.asset(
                        'assets/images/login_backdrop.png',
                        fit: BoxFit.cover,
                        filterQuality: FilterQuality.medium,
                        errorBuilder: (_, _, _) =>
                            const ColoredBox(color: FortiColors.canvas),
                      ),
                    ),
                  ),
                  Opacity(
                    opacity: 0.30,
                    child: Transform.translate(
                      offset: Offset(
                        -26 * math.cos(t * 0.5),
                        18 * math.sin(t * 0.4),
                      ),
                      child: Transform.scale(
                        scale: 1.2,
                        child: Image.asset(
                          'assets/images/login_contours.png',
                          fit: BoxFit.cover,
                          filterQuality: FilterQuality.medium,
                          errorBuilder: (_, _, _) => const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),

        // 3. Drifting blurred orbs.
        RepaintBoundary(
          child: AnimatedBuilder(
            animation: _drift,
            builder: (BuildContext context, _) => CustomPaint(
              painter: _OrbPainter(_drift.value),
              isComplex: true,
            ),
          ),
        ),

        // 4. Rising particle field.
        RepaintBoundary(
          child: AnimatedBuilder(
            animation: _particles,
            builder: (BuildContext context, _) => CustomPaint(
              painter: _ParticlePainter(_particles.value, _seeds),
            ),
          ),
        ),

        // 5. Pulsing shield rings.
        RepaintBoundary(
          child: AnimatedBuilder(
            animation: _pulse,
            builder: (BuildContext context, _) =>
                CustomPaint(painter: _ShieldRingPainter(_pulse.value)),
          ),
        ),

        // 6. Contrast scrim.
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[Color(0x33050810), Color(0x99050810)],
            ),
          ),
        ),

        if (widget.child != null) widget.child!,
      ],
    );
  }
}

/// A single blurred colour blob following a Lissajous path.
class _Orb {
  const _Orb({
    required this.color,
    required this.radius,
    required this.center,
    required this.amplitude,
    required this.speed,
    required this.phase,
  });

  final Color color;

  /// Radius as a fraction of the shortest side.
  final double radius;

  /// Rest position in fractional (0-1) coordinates.
  final Offset center;

  /// Travel distance in fractional coordinates.
  final Offset amplitude;
  final double speed;
  final double phase;

  Offset positionAt(double t, Size size) {
    final double a = (t * speed + phase) * 2 * math.pi;
    return Offset(
      (center.dx + amplitude.dx * math.sin(a)) * size.width,
      (center.dy + amplitude.dy * math.cos(a * 0.83)) * size.height,
    );
  }
}

const List<_Orb> _orbs = <_Orb>[
  _Orb(
    color: Color(0x5900E5C7),
    radius: 0.34,
    center: Offset(0.20, 0.26),
    amplitude: Offset(0.07, 0.05),
    speed: 1.0,
    phase: 0.0,
  ),
  _Orb(
    color: Color(0x403D9CFF),
    radius: 0.30,
    center: Offset(0.80, 0.70),
    amplitude: Offset(0.06, 0.07),
    speed: 0.72,
    phase: 0.35,
  ),
  _Orb(
    color: Color(0x336E56FF),
    radius: 0.26,
    center: Offset(0.66, 0.14),
    amplitude: Offset(0.05, 0.04),
    speed: 1.31,
    phase: 0.62,
  ),
  _Orb(
    color: Color(0x2E0B6B60),
    radius: 0.28,
    center: Offset(0.12, 0.86),
    amplitude: Offset(0.08, 0.04),
    speed: 0.55,
    phase: 0.18,
  ),
];

class _OrbPainter extends CustomPainter {
  const _OrbPainter(this.t);

  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final double unit = size.shortestSide;
    for (final _Orb orb in _orbs) {
      final double r = orb.radius * unit;
      final Paint paint = Paint()
        ..color = orb.color
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, r * 0.55);
      canvas.drawCircle(orb.positionAt(t, size), r, paint);
    }
  }

  @override
  bool shouldRepaint(_OrbPainter old) => old.t != t;
}

/// One drifting mote in the particle field.
class _Particle {
  const _Particle({
    required this.x,
    required this.offset,
    required this.speed,
    required this.radius,
    required this.sway,
    required this.square,
    required this.opacity,
  });

  /// Horizontal position, fractional.
  final double x;

  /// Starting progress along the vertical travel, 0-1.
  final double offset;
  final double speed;
  final double radius;
  final double sway;

  /// Squares read as "data blocks", circles as dust.
  final bool square;
  final double opacity;

  static List<_Particle> generate(int count) {
    final math.Random rnd = math.Random(2026);
    return List<_Particle>.generate(count, (int i) {
      return _Particle(
        x: rnd.nextDouble(),
        offset: rnd.nextDouble(),
        speed: 0.55 + rnd.nextDouble() * 0.9,
        radius: 1.0 + rnd.nextDouble() * 2.6,
        sway: 8 + rnd.nextDouble() * 34,
        square: i % 4 == 0,
        opacity: 0.18 + rnd.nextDouble() * 0.5,
      );
    });
  }
}

class _ParticlePainter extends CustomPainter {
  const _ParticlePainter(this.t, this.particles);

  final double t;
  final List<_Particle> particles;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()..style = PaintingStyle.fill;

    for (final _Particle p in particles) {
      // Wrap progress into 0-1 so motes recycle from the bottom edge.
      final double progress = (p.offset + t * p.speed) % 1.0;
      final double y = size.height * (1.08 - progress * 1.16);
      final double x =
          p.x * size.width +
          p.sway * math.sin((progress + p.offset) * 2 * math.pi);

      // Fade in at the bottom, out at the top.
      final double fade = math.sin(progress * math.pi).clamp(0.0, 1.0);
      final double alpha = p.opacity * fade;
      if (alpha <= 0.01) continue;

      paint.color = (p.square ? FortiColors.accent : FortiColors.info)
          .withValues(alpha: alpha);

      if (p.square) {
        canvas.save();
        canvas.translate(x, y);
        canvas.rotate(progress * math.pi * 1.5);
        final double s = p.radius * 1.7;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(center: Offset.zero, width: s, height: s),
            Radius.circular(s * 0.28),
          ),
          paint,
        );
        canvas.restore();
      } else {
        canvas.drawCircle(Offset(x, y), p.radius, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_ParticlePainter old) => old.t != t;
}

/// Concentric rings that expand and fade, like a radar sweep around the brand
/// mark. Anchored to the left third so it sits behind the marketing copy.
class _ShieldRingPainter extends CustomPainter {
  const _ShieldRingPainter(this.t);

  final double t;

  static const int _ringCount = 3;

  @override
  void paint(Canvas canvas, Size size) {
    final Offset center = Offset(size.width * 0.26, size.height * 0.42);
    final double maxRadius = size.shortestSide * 0.48;

    for (int i = 0; i < _ringCount; i++) {
      final double progress = (t + i / _ringCount) % 1.0;
      final double radius = maxRadius * (0.35 + progress * 0.75);
      final double alpha = (1.0 - progress) * 0.20;
      if (alpha <= 0.005) continue;

      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..color = FortiColors.accent.withValues(alpha: alpha),
      );
    }

    // Rotating arc accent on the outermost ring.
    final double sweepStart = t * 2 * math.pi;
    final Rect arcRect = Rect.fromCircle(
      center: center,
      radius: maxRadius * 0.9,
    );
    canvas.drawArc(
      arcRect,
      sweepStart,
      math.pi / 3,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..shader = ui.Gradient.sweep(
          center,
          <Color>[
            FortiColors.accent.withValues(alpha: 0.0),
            FortiColors.accent.withValues(alpha: 0.35),
            FortiColors.accent.withValues(alpha: 0.0),
          ],
          <double>[0.0, 0.5, 1.0],
          TileMode.clamp,
          sweepStart,
          sweepStart + math.pi / 3,
        ),
    );
  }

  @override
  bool shouldRepaint(_ShieldRingPainter old) => old.t != t;
}
