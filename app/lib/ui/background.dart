import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'theme.dart';

/// Slowly drifting colored light blobs behind the glass panels. This is what
/// gives the frosted panels something to refract. Cheap: three radial
/// gradients repainted by one animation controller.
class AuroraBackground extends StatefulWidget {
  const AuroraBackground({super.key, required this.child, this.transparentWindow = false});
  final Widget child;

  /// When the OS window itself is translucent (Windows Mica/Acrylic), draw the
  /// blobs over a semi-transparent base so the desktop shows through.
  final bool transparentWindow;

  @override
  State<AuroraBackground> createState() => _AuroraBackgroundState();
}

class _AuroraBackgroundState extends State<AuroraBackground> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 90))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(children: [
      Positioned.fill(
        child: RepaintBoundary(
          child: AnimatedBuilder(
            animation: _c,
            builder: (_, _) => CustomPaint(painter: _AuroraPainter(_c.value, widget.transparentWindow)),
          ),
        ),
      ),
      Positioned.fill(child: widget.child),
    ]);
  }
}

class _AuroraPainter extends CustomPainter {
  _AuroraPainter(this.t, this.translucent);
  final double t;
  final bool translucent;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final a = translucent ? 0.78 : 1.0;
    // Base: a barely-there vertical falloff, lighter at the top.
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [const Color(0xFF12141C).withValues(alpha: a), AppColors.background.withValues(alpha: a)],
        ).createShader(rect),
    );
    // Ambient light: large, soft and slow so it reads as depth, not decoration.
    final blobs = [
      (AppColors.accent, 0.18, 0.05, 0.85, 0.20, 0.0),
      (const Color(0xFF9B6BFF), 0.92, 0.15, 0.70, 0.12, 2.1),
      (AppColors.accent2, 0.70, 1.05, 0.80, 0.08, 4.2),
    ];
    for (final (color, bx, by, r, alpha, phase) in blobs) {
      final ang = t * 2 * math.pi + phase;
      final c = Offset(size.width * (bx + 0.04 * math.cos(ang)), size.height * (by + 0.04 * math.sin(ang * 1.3)));
      final radius = size.longestSide * r * 0.6;
      canvas.drawCircle(
        c,
        radius,
        Paint()
          ..shader = RadialGradient(
            colors: [color.withValues(alpha: alpha), color.withValues(alpha: alpha * 0.35), color.withValues(alpha: 0)],
            stops: const [0, 0.45, 1],
          ).createShader(Rect.fromCircle(center: c, radius: radius)),
      );
    }
    // Vignette pulls focus to the middle.
    canvas.drawRect(
      rect,
      Paint()
        ..shader = RadialGradient(
          radius: 1.0,
          colors: [Colors.transparent, Colors.black.withValues(alpha: 0.35)],
          stops: const [0.55, 1],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_AuroraPainter old) => old.t != t;
}
