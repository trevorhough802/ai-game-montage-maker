import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/app_state.dart';
import '../../core/updater.dart';
import '../glass.dart';
import '../theme.dart';

String formatDuration(Duration d) {
  final s = d.inSeconds;
  if (s < 60) return '${s}s';
  final m = s ~/ 60, r = s % 60;
  if (m < 60) return '${m}m ${r.toString().padLeft(2, '0')}s';
  return '${m ~/ 60}h ${(m % 60).toString().padLeft(2, '0')}m';
}

/// Gradient progress ring that animates smoothly between updates.
class ProgressRing extends StatelessWidget {
  const ProgressRing({super.key, required this.value, this.size = 56, this.stroke = 6, this.child});
  final double? value;
  final double size;
  final double stroke;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    if (value == null) {
      return SizedBox(
        width: size,
        height: size,
        child: CircularProgressIndicator(strokeWidth: stroke, color: AppColors.accent2),
      );
    }
    return TweenAnimationBuilder<double>(
      tween: Tween(end: value!.clamp(0, 1)),
      duration: const Duration(milliseconds: 400),
      curve: Curves.easeOutCubic,
      builder: (_, v, _) => SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          painter: _RingPainter(v, stroke),
          child: Center(child: child ?? Text('${(v * 100).round()}%', style: const TextStyle(fontWeight: FontWeight.w700))),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.v, this.stroke);
  final double v;
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(stroke / 2);
    canvas.drawArc(rect, 0, math.pi * 2, false,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.08)
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke);
    final sweep = math.pi * 2 * v;
    if (sweep <= 0) return;
    canvas.drawArc(
      rect,
      -math.pi / 2,
      sweep,
      false,
      Paint()
        ..shader = const SweepGradient(
          colors: [AppColors.accent2, AppColors.accent, AppColors.hot, AppColors.accent2],
          transform: GradientRotation(-math.pi / 2),
        ).createShader(rect)
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = stroke,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.v != v;
}

/// Animated gradient bar with a moving sheen.
class GlowBar extends StatefulWidget {
  const GlowBar({super.key, required this.value, this.height = 8});
  final double? value;
  final double height;

  @override
  State<GlowBar> createState() => _GlowBarState();
}

class _GlowBarState extends State<GlowBar> with SingleTickerProviderStateMixin {
  late final AnimationController _sheen = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))..repeat();

  @override
  void dispose() {
    _sheen.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.height),
      child: SizedBox(
        height: widget.height,
        child: Stack(children: [
          Positioned.fill(child: ColoredBox(color: Colors.white.withValues(alpha: 0.08))),
          TweenAnimationBuilder<double>(
            tween: Tween(end: (widget.value ?? 1).clamp(0, 1)),
            duration: const Duration(milliseconds: 400),
            curve: Curves.easeOutCubic,
            builder: (_, v, _) => FractionallySizedBox(
              widthFactor: v,
              child: AnimatedBuilder(
                animation: _sheen,
                builder: (_, _) => DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: const [AppColors.accent2, AppColors.accent, AppColors.hot],
                      stops: const [0, 0.6, 1],
                      transform: _SlideGradient(widget.value == null ? _sheen.value : 0),
                    ),
                    boxShadow: [BoxShadow(color: AppColors.accent.withValues(alpha: 0.6), blurRadius: 10)],
                  ),
                  child: CustomPaint(painter: _SheenPainter(_sheen.value)),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

class _SlideGradient extends GradientTransform {
  const _SlideGradient(this.t);
  final double t;
  @override
  Matrix4 transform(Rect bounds, {TextDirection? textDirection}) =>
      Matrix4.translationValues(bounds.width * (t * 2 - 1), 0, 0);
}

class _SheenPainter extends CustomPainter {
  _SheenPainter(this.t);
  final double t;
  @override
  void paint(Canvas canvas, Size size) {
    final x = size.width * (t * 1.6 - 0.3);
    final r = Rect.fromLTWH(x - 40, 0, 80, size.height);
    canvas.drawRect(
        r,
        Paint()
          ..shader = LinearGradient(colors: [Colors.white.withValues(alpha: 0), Colors.white.withValues(alpha: 0.35), Colors.white.withValues(alpha: 0)])
              .createShader(r));
  }

  @override
  bool shouldRepaint(_SheenPainter old) => old.t != t;
}

/// Progress meter for a running engine job: ring, stage, live speed,
/// elapsed and remaining time, and a cancel button.
class JobProgressCard extends StatelessWidget {
  const JobProgressCard({super.key, required this.job, required this.onCancel});
  final JobProgress job;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final started = job.fraction > 0.001;
    return GlassPanel(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      radius: 16,
      child: Row(children: [
        ProgressRing(value: started ? job.fraction : null, size: 52),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Text(job.title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              const SizedBox(width: 10),
              Flexible(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 250),
                  child: Text(job.stage,
                      key: ValueKey(job.stage), overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppColors.textMuted)),
                ),
              ),
            ]),
            const SizedBox(height: 8),
            GlowBar(value: started ? job.fraction : null),
            const SizedBox(height: 6),
            Row(children: [
              if (job.detail.isNotEmpty) ...[
                const Icon(Icons.speed, size: 14, color: AppColors.accent2),
                const SizedBox(width: 4),
                Text(job.detail, style: const TextStyle(fontSize: 12)),
                const SizedBox(width: 14),
              ],
              const Icon(Icons.timer_outlined, size: 14, color: AppColors.textMuted),
              const SizedBox(width: 4),
              Text(formatDuration(job.elapsed), style: const TextStyle(fontSize: 12, color: AppColors.textMuted)),
              if (job.eta != null) ...[
                const SizedBox(width: 14),
                const Icon(Icons.hourglass_bottom, size: 14, color: AppColors.textMuted),
                const SizedBox(width: 4),
                Text('${formatDuration(job.eta!)} left', style: const TextStyle(fontSize: 12, color: AppColors.textMuted)),
              ],
            ]),
          ]),
        ),
        const SizedBox(width: 10),
        GlassButton(label: 'Cancel', icon: Icons.stop_circle_outlined, onPressed: onCancel),
      ]),
    );
  }
}

/// Small pill for background downloads (updates).
class DownloadPill extends StatelessWidget {
  const DownloadPill({super.key, required this.download});
  final DownloadProgress download;

  @override
  Widget build(BuildContext context) {
    final mb = (download.received / 1e6).toStringAsFixed(1);
    final size = download.total == null ? '$mb MB' : '$mb / ${(download.total! / 1e6).toStringAsFixed(1)} MB';
    return GlassPanel(
      radius: 999,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        ProgressRing(value: download.fraction, size: 18, stroke: 3, child: const SizedBox()),
        const SizedBox(width: 8),
        Text('${download.label}  $size', style: const TextStyle(fontSize: 12)),
      ]),
    );
  }
}
