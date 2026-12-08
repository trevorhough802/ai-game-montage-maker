import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../theme.dart';

/// The montage timeline: one card per clip, width proportional to length.
/// Drag to reorder; click to select; the color shows how big the play was.
class TimelineStrip extends StatelessWidget {
  const TimelineStrip({super.key, this.pixelsPerSecond = 14});
  final double pixelsPerSecond;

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
      return const Center(
        child: Text('No clips yet. Run detection, or add moments from the list.', style: TextStyle(color: AppColors.textMuted)),
      );
    }
    return ReorderableListView.builder(
      scrollDirection: Axis.horizontal,
      buildDefaultDragHandles: false,
      itemCount: clips.length,
      onReorder: state.reorderClip,
      proxyDecorator: (child, _, _) => Material(color: Colors.transparent, child: child),
      itemBuilder: (context, i) {
        final c = clips[i];
        final speed = ((c['speed'] as num?) ?? 1).toDouble();
        final len = ((c['out_s'] as num) - (c['in_s'] as num)) / speed;
        final selected = c['id'] == state.selectedClipId;
        final color = _scoreColor((c['score'] as num?) ?? 0);
        return ReorderableDragStartListener(
          key: ValueKey('${c['id']}-${c['media_id']}-${c['in_s']}'),
          index: i,
          child: GestureDetector(
            onTap: () => state.selectClip(c['id'] as String),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              width: (len * pixelsPerSecond).clamp(90.0, 600.0),
              margin: const EdgeInsets.symmetric(horizontal: 3, vertical: 6),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                gradient: LinearGradient(colors: [color.withValues(alpha: 0.55), color.withValues(alpha: 0.18)]),
                border: Border.all(color: selected ? Colors.white : AppColors.glassBorder, width: selected ? 2 : 0.8),
                boxShadow: selected ? [BoxShadow(color: color.withValues(alpha: 0.6), blurRadius: 16)] : null,
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(c['title'] as String? ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                const Spacer(),
                Row(children: [
                  Text('${len.toStringAsFixed(1)}s', style: const TextStyle(fontSize: 11)),
                  if (speed != 1) ...[const SizedBox(width: 6), Text('${speed}x', style: const TextStyle(fontSize: 11, color: AppColors.gold))],
                  const Spacer(),
                  Text('${c['media_id']}', style: const TextStyle(fontSize: 10, color: AppColors.textMuted)),
                ]),
              ]),
            ),
          ),
        );
      },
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
      return const Padding(
        padding: EdgeInsets.all(8),
        child: Text('Run detection to find eliminations, headshots and multi-kills.', style: TextStyle(color: AppColors.textMuted)),
      );
    }
    return ListView.builder(
      itemCount: moments.length,
      itemBuilder: (context, i) {
        final m = moments[i];
        final inTimeline = used.contains('${m['media_id']}/${m['id']}');
        final combos = ((m['combos'] as List?) ?? const []).isNotEmpty;
        return ListTile(
          dense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          leading: CircleAvatar(
            radius: 14,
            backgroundColor: (combos ? AppColors.hot : AppColors.accent).withValues(alpha: 0.3),
            child: Text('${(m['score'] as num).round()}', style: const TextStyle(fontSize: 11, color: Colors.white)),
          ),
          title: Text(m['title'] as String),
          subtitle: Text('${m['media_id']} · ${_fmt((m['start_s'] as num).toDouble())}', style: const TextStyle(fontSize: 11)),
          trailing: inTimeline
              ? const Icon(Icons.check, size: 18, color: AppColors.accent2)
              : IconButton(
                  tooltip: 'Add to timeline',
                  icon: const Icon(Icons.add_circle_outline, size: 20),
                  onPressed: () => state.addMomentAsClip(m),
                ),
          onTap: () {
            final clip = state.timeline.where((c) => (c['moment_ids'] as List?)?.contains(m['id']) == true && c['media_id'] == m['media_id']).firstOrNull;
            if (clip != null) state.selectClip(clip['id'] as String);
          },
        );
      },
    );
  }

  static String _fmt(double s) => '${(s ~/ 60)}:${(s % 60).toStringAsFixed(0).padLeft(2, '0')}';
}
