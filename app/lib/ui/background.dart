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
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 40))..repeat();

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
    canvas.drawRect(Offset.zero & size,
        Paint()..color = AppColors.background.withValues(alpha: translucent ? 0.72 : 1));
    final blobs = [
      (AppColors.accent, 0.25, 0.3, 0.55, 0.0),
      (AppColors.accent2, 0.75, 0.25, 0.45, 2.1),
      (AppColors.hot, 0.6, 0.8, 0.40, 4.2),
    ];
    for (final (color, bx, by, r, phase) in blobs) {
      final a = t * 2 * math.pi + phase;
      final c = Offset(size.width * (bx + 0.08 * math.cos(a)), size.height * (by + 0.08 * math.sin(a * 1.3)));
      final radius = size.shortestSide * r;
      canvas.drawCircle(
        c,
        radius,
        Paint()
          ..shader = RadialGradient(colors: [color.withValues(alpha: 0.35), color.withValues(alpha: 0)])
              .createShader(Rect.fromCircle(center: c, radius: radius)),
      );
    }
  }

  @override
  bool shouldRepaint(_AuroraPainter old) => old.t != t;
}
