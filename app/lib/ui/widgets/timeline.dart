import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../app_scope.dart';
import '../glass.dart';
import '../motion.dart';
import '../theme.dart';
import '../time_format.dart';

/// The montage timeline: one card per clip, width proportional to length.
/// Drag to reorder; click to select; Ctrl+scroll to zoom; the color shows how
/// big the play was.
class TimelineStrip extends StatefulWidget {
  const TimelineStrip({super.key, this.pixelsPerSecond = 14});
  final double pixelsPerSecond;

  @override
  State<TimelineStrip> createState() => _TimelineStripState();
}

class _TimelineStripState extends State<TimelineStrip> {
  late double pixelsPerSecond = widget.pixelsPerSecond;

  Color _scoreColor(num score) {
    if (score >= 50) return AppColors.hot;
    if (score >= 25) return AppColors.accent;
    return AppColors.accent2;
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final clips = state.timeline;
    if (clips.isEmpty) {
      return const EmptyState(
        icon: Icons.view_timeline_outlined,
        title: 'Your montage is empty',
        message: 'Detect highlights, or add moments from the list.',
        compact: true,
      );
    }
    return Listener(
      onPointerSignal: (e) {
        if (e is PointerScrollEvent && HardwareKeyboard.instance.isControlPressed) {
          setState(() => pixelsPerSecond = (pixelsPerSecond * (e.scrollDelta.dy > 0 ? 0.9 : 1.1)).clamp(4.0, 60.0));
        }
      },
      child: ReorderableListView.builder(
      scrollDirection: Axis.horizontal,
      buildDefaultDragHandles: false,
      itemCount: clips.length,
      onReorder: state.reorderClip,
      proxyDecorator: (child, _, _) => Material(color: Colors.transparent, child: child),
      itemBuilder: (context, i) {
        final c = clips[i];
        // Same speed floor as AppState.timelineDuration, so a bad speed can't
        // produce an infinite or NaN width.
        final speed = ((c['speed'] as num?) ?? 1).toDouble().clamp(0.01, double.infinity);
        final len = (((c['out_s'] as num) - (c['in_s'] as num)) / speed).clamp(0.0, double.infinity);
        final selected = c['id'] == state.selectedClipId;
        final color = _scoreColor((c['score'] as num?) ?? 0);
        final title = c['title'] as String? ?? '';
        return ReorderableDragStartListener(
          // Not keyed on in/out points: trimming a clip must not rebuild its
          // card from scratch and replay the entrance animation.
          key: ValueKey('${c['id']}-${c['media_id']}'),
          index: i,
          child: Semantics(
            button: true,
            selected: selected,
            label: 'Clip ${i + 1} of ${clips.length}: $title, ${len.toStringAsFixed(1)} seconds${speed != 1 ? ' at $speed times speed' : ''}',
            excludeSemantics: true,
            child: Hoverable(
            onTap: () => state.selectClip(c['id'] as String),
            radius: Radii.md,
            child: AnimatedContainer(
              duration: Motion.medium,
              curve: Motion.curve,
              width: (len * pixelsPerSecond).clamp(96.0, 600.0),
              margin: const EdgeInsets.only(right: Space.sm, top: Space.xs, bottom: Space.xs),
              decoration: ShapeDecoration(
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(Radii.md),
                  side: BorderSide(color: selected ? AppColors.accent : Colors.white.withValues(alpha: 0.08), width: selected ? 2 : 0.6),
                ),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [color.withValues(alpha: selected ? 0.30 : 0.20), color.withValues(alpha: selected ? 0.14 : 0.07)],
                ),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                // Score color as a slim bar along the top.
                Container(
                  height: 3,
                  margin: const EdgeInsets.fromLTRB(10, 7, 10, 0),
                  decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.callout.copyWith(fontWeight: FontWeight.w600)),
                      const Spacer(),
                      Row(children: [
                        Text('${len.toStringAsFixed(1)}s', style: AppText.mono.copyWith(fontSize: 11, color: AppColors.textMuted)),
                        if (speed != 1) ...[
                          const SizedBox(width: 6),
                          Text('$speed×', style: AppText.caption.copyWith(color: AppColors.gold)),
                        ],
                        const Spacer(),
                        Text('${c['media_id']}', style: AppText.caption.copyWith(color: AppColors.textFaint, fontSize: 10)),
                      ]),
                    ]),
                  ),
                ),
              ]),
            ),
          ).animate().fadeIn(delay: (30 * i).clamp(0, 400).ms, duration: 280.ms).slideX(begin: 0.08, end: 0, curve: Motion.emphasized),
          ),
        );
      },
      ),
    );
  }
}

/// Detected moments, best first. Click to jump, "+" to add to the timeline.
class MomentsList extends StatelessWidget {
  const MomentsList({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final moments = state.moments;
    final used = state.timeline.expand((c) => ((c['moment_ids'] as List?) ?? const []).map((m) => '${c['media_id']}/$m')).toSet();
    if (moments.isEmpty) {
      return const EmptyState(
        icon: Icons.bolt_rounded,
        title: 'No moments yet',
        message: 'Detect highlights to find eliminations, headshots and multi-kills.',
      );
    }
    return ListView.builder(
      padding: EdgeInsets.zero,
      itemCount: moments.length,
      itemBuilder: (context, i) {
        final m = moments[i];
        final inTimeline = used.contains('${m['media_id']}/${m['id']}');
        final combos = ((m['combos'] as List?) ?? const []).isNotEmpty;
        final score = (m['score'] as num).round();
        final color = combos || score >= 50 ? AppColors.hot : (score >= 25 ? AppColors.accent : AppColors.accent2);
        return Padding(
          key: ValueKey('${m['media_id']}/${m['id']}'),
          padding: const EdgeInsets.only(bottom: 2),
          child: Hoverable(
            radius: Radii.sm + 2,
            onTap: () {
              final clip = state.timeline
                  .where((c) => (c['moment_ids'] as List?)?.contains(m['id']) == true && c['media_id'] == m['media_id'])
                  .firstOrNull;
              if (clip != null) state.selectClip(clip['id'] as String);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.xs, vertical: Space.sm - 1),
              child: Row(children: [
                Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: ShapeDecoration(shape: continuous(Radii.sm + 1), color: color.withValues(alpha: 0.16)),
                  child: Text('$score', style: AppText.mono.copyWith(fontSize: 12, fontWeight: FontWeight.w700, color: color)),
                ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(m['title'] as String, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.callout.copyWith(fontWeight: FontWeight.w500)),
                    Text('${m['media_id']}  ·  ${formatClock((m['start_s'] as num).toDouble())}', style: AppText.caption),
                  ]),
                ),
                inTimeline
                    ? const Tooltip(
                        message: 'In the montage',
                        child: Padding(padding: EdgeInsets.all(8), child: Icon(Icons.check_circle_rounded, size: 17, color: AppColors.accent)),
                      )
                    : ToolbarButton(icon: Icons.add_circle_outline_rounded, tooltip: 'Add to montage', onPressed: () => state.addMomentAsClip(m)),
              ]),
            ),
          ),
        ).animate().fadeIn(delay: (25 * i).clamp(0, 400).ms, duration: 260.ms).slideY(begin: 0.15, end: 0, curve: Motion.emphasized);
      },
    );
  }

}
