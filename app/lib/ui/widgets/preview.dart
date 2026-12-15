import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/app_state.dart';
import '../app_scope.dart';
import '../glass.dart';
import '../motion.dart';
import '../theme.dart';
import '../time_format.dart';

/// Where the preview should jump to keep the playhead at [pos] inside a
/// clip's [inS]..[outS] range, or null when it is already inside.
///
/// Past the out point it loops back to the in point. Before the in point
/// (for example after the clip's start was trimmed later while playing) it
/// also jumps to the in point; a small tolerance absorbs seeks that land a
/// frame or two early.
@visibleForTesting
double? previewLoopTarget(double pos, double inS, double outS) {
  const tolerance = 0.25;
  if (pos > outS || pos < inS - tolerance) return inS;
  return null;
}

/// Video preview for the selected clip, with blur regions drawn on top.
///
/// Blur regions are previewed live with a BackdropFilter over the video
/// texture, so what you see matches the export. In "draw" mode, dragging on
/// the video creates a new blur region; the selected region can be moved and
/// resized with its handles.
class PreviewPane extends StatefulWidget {
  const PreviewPane({super.key});

  @override
  State<PreviewPane> createState() => PreviewPaneState();
}

class PreviewPaneState extends State<PreviewPane> {
  late final Player _player = Player();
  late final VideoController _controller = VideoController(_player);
  String? _openMediaId;
  String? _clipId;
  double? _rate;
  double _position = 0;
  bool drawMode = false;
  Offset? _dragStart;
  Rect? _dragRect;
  StreamSubscription<Duration>? _posSub;
  bool _loopSeekPending = false;

  @override
  void initState() {
    super.initState();
    _posSub = _player.stream.position.listen((d) {
      final pos = d.inMilliseconds / 1000.0;
      if (!mounted) return;
      final state = AppScope.read(context);
      final clip = state.timeline.where((c) => c['id'] == _clipId).firstOrNull;
      // Keep playback inside the clip's in/out range. Only one corrective
      // seek at a time: position events keep arriving while a seek is in
      // flight, and re-seeking on each of them makes playback stutter.
      final target = clip == null
          ? null
          : previewLoopTarget(pos, (clip['in_s'] as num).toDouble(), (clip['out_s'] as num).toDouble());
      if (target != null && !_loopSeekPending) {
        _loopSeekPending = true;
        _player
            .seek(Duration(milliseconds: (target * 1000).round()))
            .whenComplete(() => _loopSeekPending = false);
      }
      if (mounted) setState(() => _position = pos);
    });
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _player.dispose();
    super.dispose();
  }

  void togglePlay() => _player.playOrPause();

  Future<void> _sync(AppState state) async {
    final clip = state.timeline.where((c) => c['id'] == state.selectedClipId).firstOrNull;
    if (clip == null) {
      // The clip was removed or the project changed: stop playback so audio
      // from a clip that is no longer on screen does not keep running. Forget
      // the open file too: another project can reuse the same media id for a
      // different file.
      if (_clipId != null) {
        _clipId = null;
        _openMediaId = null;
        await _player.pause();
      }
      return;
    }
    final speed = ((clip['speed'] as num?) ?? 1).toDouble();
    if (clip['id'] == _clipId && clip['media_id'] == _openMediaId) {
      // Same clip, but its speed may have been changed in the inspector.
      if (speed != _rate) {
        _rate = speed;
        await _player.setRate(speed);
      }
      return;
    }
    _clipId = clip['id'] as String;
    final mediaId = clip['media_id'] as String;
    if (mediaId != _openMediaId) {
      final path = state.resolveMediaPath(mediaId);
      if (path == null) return;
      _openMediaId = mediaId;
      await _player.open(Media(path), play: false);
    }
    _rate = speed;
    await _player.setRate(speed);
    await _player.seek(Duration(milliseconds: ((clip['in_s'] as num) * 1000).round()));
  }

  double _aspect(AppState state) {
    final m = state.media.where((m) => m['id'] == _openMediaId).firstOrNull;
    final info = m?['info'] as Json?;
    if (info == null || (info['height'] as num) == 0) return 16 / 9;
    return (info['width'] as num) / (info['height'] as num);
  }

  Json? _rectAt(Json blur, double t) {
    final kfs = (blur['keyframes'] as List).cast<Json>();
    if (kfs.isEmpty) return null;
    if (kfs.length == 1 || t <= (kfs.first['t'] as num)) return kfs.first['rect'] as Json;
    for (var i = 0; i < kfs.length - 1; i++) {
      final a = kfs[i], b = kfs[i + 1];
      if (t <= (b['t'] as num)) {
        final span = ((b['t'] as num) - (a['t'] as num)).toDouble();
        final f = span <= 0 ? 0.0 : (t - (a['t'] as num)) / span;
        final ra = a['rect'] as Json, rb = b['rect'] as Json;
        double lerp(String k) => (ra[k] as num) + ((rb[k] as num) - (ra[k] as num)) * f;
        return {'x': lerp('x'), 'y': lerp('y'), 'w': lerp('w'), 'h': lerp('h')};
      }
    }
    return kfs.last['rect'] as Json;
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync(state));
    final clip = state.timeline.where((c) => c['id'] == state.selectedClipId).firstOrNull;

    if (clip == null) {
      return const EmptyState(
        icon: Icons.play_circle_outline_rounded,
        title: 'Nothing to preview',
        message: 'Select a clip on the timeline to watch it here.',
      );
    }

    final blurs = state.blurRegions
        .where((b) => b['media_id'] == _openMediaId && b['enabled'] != false)
        .where((b) => _position >= (b['start_s'] as num) && _position <= (b['end_s'] as num))
        .toList();

    return Column(children: [
      Expanded(
        child: Center(
          child: AspectRatio(
            aspectRatio: _aspect(state),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(Radii.md),
              child: LayoutBuilder(builder: (context, box) {
                final size = box.biggest;
                Rect toRect(Json r) => Rect.fromLTWH((r['x'] as num) * size.width, (r['y'] as num) * size.height,
                    (r['w'] as num) * size.width, (r['h'] as num) * size.height);
                Json toNorm(Rect r) => {
                      'x': (r.left / size.width).clamp(0.0, 0.999),
                      'y': (r.top / size.height).clamp(0.0, 0.999),
                      'w': (r.width / size.width).clamp(0.002, 1.0),
                      'h': (r.height / size.height).clamp(0.002, 1.0),
                    };
                return Stack(children: [
                  Positioned.fill(child: Video(controller: _controller, controls: NoVideoControls)),
                  for (final b in blurs)
                    if (_rectAt(b, _position) case final r?)
                      _BlurBox(
                        rect: toRect(r),
                        selected: b['id'] == state.selectedBlurId,
                        style: b['style'] as String? ?? 'gaussian',
                        onTap: () => state.selectBlur(b['id'] as String),
                        onChanged: (nr) => state.setBlurRect(b['id'] as String, toNorm(nr)),
                      ),
                  if (drawMode)
                    Positioned.fill(
                      child: GestureDetector(
                        onPanStart: (d) => setState(() {
                          _dragStart = d.localPosition;
                          _dragRect = Rect.fromPoints(d.localPosition, d.localPosition);
                        }),
                        onPanUpdate: (d) => setState(() => _dragRect = Rect.fromPoints(_dragStart!, d.localPosition)),
                        onPanEnd: (_) {
                          final r = _dragRect;
                          setState(() {
                            _dragRect = null;
                            drawMode = false;
                          });
                          if (r == null || r.width < 6 || r.height < 6) return;
                          state.addBlur(
                            mediaId: clip['media_id'] as String,
                            start: (clip['in_s'] as num).toDouble(),
                            end: (clip['out_s'] as num).toDouble(),
                            rect: toNorm(r),
                          );
                        },
                        child: Container(
                          color: Colors.black.withValues(alpha: 0.3),
                          child: _dragRect == null
                              ? Center(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                    decoration: ShapeDecoration(color: const Color(0xCC14161D), shape: continuous(Radii.pill)),
                                    child: Text('Drag across the video to blur an area', style: AppText.callout),
                                  ),
                                )
                              : CustomPaint(painter: _DashedRect(_dragRect!)),
                        ),
                      ),
                    ),
                ]);
              }),
            ),
          ),
        ),
      ),
      const SizedBox(height: Space.md),
      _Transport(
        player: _player,
        position: _position,
        clip: clip,
        drawMode: drawMode,
        onDraw: () => setState(() => drawMode = !drawMode),
      ),
    ]);
  }
}

class _BlurBox extends StatelessWidget {
  const _BlurBox({required this.rect, required this.selected, required this.style, required this.onTap, required this.onChanged});
  final Rect rect;
  final bool selected;
  final String style;
  final VoidCallback onTap;
  final ValueChanged<Rect> onChanged;

  @override
  Widget build(BuildContext context) {
    Widget fill;
    if (style == 'redact') {
      fill = const ColoredBox(color: Colors.black);
    } else {
      fill = BackdropFilter(
        filter: ImageFilter.blur(sigmaX: style == 'pixelate' ? 6 : 14, sigmaY: style == 'pixelate' ? 6 : 14),
        child: const SizedBox.expand(),
      );
    }
    return Positioned.fromRect(
      rect: rect,
      child: GestureDetector(
        onTap: onTap,
        onPanUpdate: selected ? (d) => onChanged(rect.shift(d.delta)) : null,
        child: Stack(clipBehavior: Clip.none, children: [
          Positioned.fill(child: ClipRect(child: fill)),
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: selected ? AppColors.accent : Colors.white38, width: selected ? 2 : 1),
                ),
              ),
            ),
          ),
          if (selected)
            Positioned(
              right: -7,
              bottom: -7,
              child: GestureDetector(
                onPanUpdate: (d) => onChanged(Rect.fromLTWH(
                    rect.left, rect.top, (rect.width + d.delta.dx).clamp(8, 4000), (rect.height + d.delta.dy).clamp(8, 4000))),
                child: Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(4), boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 4)]),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

class _DashedRect extends CustomPainter {
  _DashedRect(this.rect);
  final Rect rect;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(rect, Paint()..color = AppColors.accent.withValues(alpha: 0.18));
    canvas.drawRect(
        rect,
        Paint()
          ..color = AppColors.accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5);
  }

  @override
  bool shouldRepaint(_DashedRect old) => old.rect != rect;
}

class _Transport extends StatelessWidget {
  const _Transport({required this.player, required this.position, required this.clip, required this.drawMode, required this.onDraw});
  final Player player;
  final double position;
  final Json clip;
  final bool drawMode;
  final VoidCallback onDraw;

  String _fmt(double s) => formatClock(s, decimals: 1, padMinutes: true);

  @override
  Widget build(BuildContext context) {
    final inS = (clip['in_s'] as num).toDouble();
    final outS = (clip['out_s'] as num).toDouble();
    return Row(children: [
      StreamBuilder<bool>(
        stream: player.stream.playing,
        builder: (_, snap) {
          final playing = snap.data == true;
          return Tooltip(
            message: playing ? 'Pause  (Space)' : 'Play  (Space)',
            child: Hoverable(
              onTap: player.playOrPause,
              radius: Radii.pill,
              pressScale: 0.9,
              child: Container(
                width: 36,
                height: 36,
                decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                child: AnimatedSwitcher(
                  duration: Motion.fast,
                  transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
                  child: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                      key: ValueKey(playing), size: 22, color: AppColors.background),
                ),
              ),
            ),
          );
        },
      ),
      const SizedBox(width: Space.md),
      Text(_fmt(position), style: AppText.mono),
      Expanded(
        child: SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 3,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6, elevation: 2),
          ),
          child: Slider(
            min: inS,
            max: outS,
            value: position.clamp(inS, outS),
            onChanged: (v) => player.seek(Duration(milliseconds: (v * 1000).round())),
          ),
        ),
      ),
      Text(_fmt(outS), style: AppText.mono.copyWith(color: AppColors.textFaint)),
      const SizedBox(width: Space.sm),
      ToolbarButton(icon: Icons.blur_on_rounded, tooltip: 'Draw a blur region  (B)', selected: drawMode, onPressed: onDraw),
    ]);
  }
}
