import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:path/path.dart' as p;

import '../core/app_state.dart';
import 'app_scope.dart';
import 'file_dialogs.dart';
import 'glass.dart';
import 'motion.dart';
import 'panels/settings_dialog.dart';
import 'theme.dart';
import 'widgets/update_banner.dart';

const videoExtensions = ['mp4', 'mkv', 'mov', 'webm', 'avi', 'ts', 'm4v'];

bool isVideoPath(String path) => videoExtensions.contains(p.extension(path).replaceFirst('.', '').toLowerCase());

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  bool _dragging = false;

  Future<void> _newProject([List<String>? dropped]) async {
    final state = AppScope.read(context);
    final files = dropped ?? await FileDialogs.pickVideos(videoExtensions);
    if (files.isEmpty || !mounted) return;
    final presetId = await _pickPreset(state);
    if (presetId == null) return;
    final path = await FileDialogs.chooseSavePath(
      title: 'Save project as',
      fileName: '${p.basenameWithoutExtension(files.first)}.gmmproj',
      extension: 'gmmproj',
      initialDirectory: p.dirname(files.first),
    );
    if (path == null) return;
    await state.newProject(path: path, presetId: presetId, mediaPaths: files);
    // Start detection right away; the editor shows live progress.
    state.analyze();
  }

  Future<String?> _pickPreset(AppState state) async {
    if (state.presets.length == 1) return state.presets.first['id'] as String;
    return showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Which game is this?'),
        contentPadding: const EdgeInsets.all(Space.md),
        children: [
          for (final pr in state.presets)
            ListTile(
              leading: const Icon(Icons.sports_esports_outlined),
              title: Text('${pr['name']}'),
              subtitle: Text('Preset ${pr['version']}'),
              trailing: const Icon(Icons.chevron_right_rounded, color: AppColors.textFaint),
              onTap: () => Navigator.pop(ctx, pr['id'] as String),
            ),
        ],
      ),
    );
  }

  Future<void> _open([String? path]) async {
    final state = AppScope.read(context);
    path ??= await FileDialogs.pickProject();
    if (path == null) return;
    try {
      await state.openProject(path);
    } catch (e) {
      state.notices.add('Could not open project: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return Scaffold(
      body: DropTarget(
        onDragEntered: (_) => setState(() => _dragging = true),
        onDragExited: (_) => setState(() => _dragging = false),
        onDragDone: (d) {
          setState(() => _dragging = false);
          final paths = d.files.map((f) => f.path).toList();
          final proj = paths.where((x) => x.toLowerCase().endsWith('.gmmproj')).firstOrNull;
          if (proj != null) {
            _open(proj);
          } else {
            final vids = paths.where(isVideoPath).toList();
            if (vids.isNotEmpty && state.engineOk) _newProject(vids);
          }
        },
        child: SafeArea(
          child: Stack(children: [
            Positioned(
              top: Space.md,
              right: Space.md,
              child: ToolbarButton(icon: Icons.settings_outlined, tooltip: 'Settings', onPressed: () => showSettingsDialog(context)),
            ),
            Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: Space.xl, vertical: Space.huge),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 820),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Center(child: AppMark(size: 64)).animate().fadeIn(duration: 500.ms).scale(
                          begin: const Offset(0.85, 0.85), curve: Motion.spring, duration: 600.ms),
                      const SizedBox(height: Space.lg),
                      const Text('Montage Maker', textAlign: TextAlign.center, style: AppText.display)
                          .animate()
                          .fadeIn(delay: 80.ms, duration: 500.ms)
                          .slideY(begin: 0.2, end: 0, curve: Motion.emphasized),
                      const SizedBox(height: Space.sm),
                      Text('Your best eliminations, headshots and multi-kills, cut into a montage automatically.',
                              textAlign: TextAlign.center, style: AppText.body.copyWith(color: AppColors.textMuted, fontSize: 15))
                          .animate()
                          .fadeIn(delay: 160.ms, duration: 500.ms),
                      const UpdateStrip(),
                      const SizedBox(height: Space.xl),
                      if (!state.engineOk)
                        Padding(
                          padding: const EdgeInsets.only(bottom: Space.lg),
                          child: NoticeBar(
                            icon: Icons.error_outline_rounded,
                            color: AppColors.red,
                            message: 'The montage engine could not be loaded. ${state.engineError ?? ''}',
                          ),
                        ),
                      _DropZone(
                        active: _dragging,
                        enabled: state.engineOk,
                        onNew: () => _newProject(),
                        onOpen: () => _open(),
                      ).animate().fadeIn(delay: 220.ms, duration: 500.ms).slideY(begin: 0.06, end: 0, curve: Motion.emphasized),
                      const SizedBox(height: Space.lg),
                      LayoutBuilder(builder: (context, c) {
                        final recent = _RecentList(onOpen: _open);
                        const hw = _HardwareCard();
                        if (c.maxWidth < 640) {
                          return Column(children: [recent, const SizedBox(height: Space.lg), hw]);
                        }
                        return IntrinsicHeight(
                          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                            Expanded(child: recent),
                            const SizedBox(width: Space.lg),
                            const Expanded(child: hw),
                          ]),
                        );
                      }).animate().fadeIn(delay: 320.ms, duration: 500.ms).slideY(begin: 0.06, end: 0, curve: Motion.emphasized),
                      const SizedBox(height: Space.xl),
                      Text(
                        'Version ${state.appVersion.isEmpty ? 'dev' : state.appVersion}'
                        '  ·  Engine ${state.engineInfo?['engine_version'] ?? '-'}'
                        '${state.engineStaged != null ? '  ·  ${state.engineStaged} ready on next launch' : ''}',
                        textAlign: TextAlign.center,
                        style: AppText.caption.copyWith(color: AppColors.textFaint),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// The app's mark: a continuous-corner tile with a layered play glyph.
class AppMark extends StatelessWidget {
  const AppMark({super.key, this.size = 56});
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: ShapeDecoration(
        shape: continuous(size * 0.28),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF8FA6FF), Color(0xFF6E5BFF), Color(0xFF3A2FB8)],
        ),
        shadows: [
          BoxShadow(color: const Color(0xFF6E5BFF).withValues(alpha: 0.45), blurRadius: size * 0.5, offset: Offset(0, size * 0.15), spreadRadius: -size * 0.2),
        ],
      ),
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(size * 0.28),
        child: CustomPaint(painter: _MarkPainter(), size: Size.square(size)),
      ),
    );
  }
}

class _MarkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size s) {
    // Top sheen.
    canvas.drawRect(
      Offset.zero & Size(s.width, s.height * 0.5),
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.white.withValues(alpha: 0.22), Colors.white.withValues(alpha: 0)],
        ).createShader(Offset.zero & Size(s.width, s.height * 0.5)),
    );
    // Three stacked frames, back to front, then a play triangle.
    final w = s.width, h = s.height;
    for (final (i, a) in [(2, 0.25), (1, 0.45), (0, 1.0)]) {
      final dx = i * w * 0.07, dy = -i * h * 0.07;
      final r = RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.24 + dx, h * 0.32 + dy, w * 0.48, h * 0.38),
        Radius.circular(w * 0.07),
      );
      canvas.drawRRect(r, Paint()..color = Colors.white.withValues(alpha: a * (i == 0 ? 1 : 0.9)));
    }
    final path = Path()
      ..moveTo(w * 0.44, h * 0.42)
      ..lineTo(w * 0.44, h * 0.60)
      ..lineTo(w * 0.585, h * 0.51)
      ..close();
    canvas.drawPath(path, Paint()..color = const Color(0xFF5A48E8));
  }

  @override
  bool shouldRepaint(_MarkPainter old) => false;
}

class _DropZone extends StatelessWidget {
  const _DropZone({required this.active, required this.enabled, required this.onNew, required this.onOpen});
  final bool active;
  final bool enabled;
  final VoidCallback onNew;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    return AnimatedScale(
      scale: active ? 1.015 : 1,
      duration: Motion.slow,
      curve: Motion.spring,
      child: GlassPanel(
        padding: const EdgeInsets.all(Space.sm),
        tint: active ? AppColors.accent : null,
        child: CustomPaint(
          painter: _DashedBorder(color: active ? AppColors.accent : Colors.white.withValues(alpha: 0.14), radius: Radii.lg),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.xxl + 4, horizontal: Space.xl),
            child: Column(crossAxisAlignment: CrossAxisAlignment.center, children: [
              const SizedBox(width: double.infinity),
              AnimatedContainer(
                duration: Motion.medium,
                curve: Motion.curve,
                width: 56,
                height: 56,
                decoration: ShapeDecoration(
                  shape: continuous(Radii.lg),
                  color: active ? AppColors.accent.withValues(alpha: 0.22) : Colors.white.withValues(alpha: 0.07),
                ),
                child: AnimatedSwitcher(
                  duration: Motion.medium,
                  transitionBuilder: (c, a) => ScaleTransition(scale: a, child: FadeTransition(opacity: a, child: c)),
                  child: Icon(active ? Icons.download_rounded : Icons.video_library_outlined,
                      key: ValueKey(active), size: 26, color: active ? AppColors.accent : AppColors.text),
                ),
              ),
              const SizedBox(height: Space.lg),
              AnimatedSwitcher(
                duration: Motion.medium,
                child: Text(active ? 'Release to start your montage' : 'Drop gameplay recordings here',
                    key: ValueKey(active), style: AppText.title2),
              ),
              const SizedBox(height: Space.xs),
              Text('MP4, MKV, MOV and WebM. Highlights are found automatically.', style: AppText.footnote),
              const SizedBox(height: Space.xl),
              Wrap(alignment: WrapAlignment.center, spacing: Space.md, runSpacing: Space.md, children: [
                GlassButton(label: 'New Montage', icon: Icons.add_rounded, primary: true, large: true, onPressed: enabled ? onNew : null),
                GlassButton(label: 'Open Project…', icon: Icons.folder_open_rounded, large: true, onPressed: enabled ? onOpen : null),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}

class _DashedBorder extends CustomPainter {
  _DashedBorder({required this.color, required this.radius});
  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()..addRRect(RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)));
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    for (final m in path.computeMetrics()) {
      for (double d = 0; d < m.length; d += 10) {
        canvas.drawPath(m.extractPath(d, d + 5), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorder old) => old.color != color;
}

class _RecentList extends StatelessWidget {
  const _RecentList({required this.onOpen});
  final void Function(String) onOpen;

  static String _ago(String path) {
    try {
      final d = DateTime.now().difference(File(path).statSync().modified);
      if (d.inMinutes < 1) return 'Just now';
      if (d.inHours < 1) return '${d.inMinutes} min ago';
      if (d.inDays < 1) return '${d.inHours} hr ago';
      if (d.inDays == 1) return 'Yesterday';
      if (d.inDays < 7) return '${d.inDays} days ago';
      final m = File(path).statSync().modified;
      return '${m.year}-${m.month.toString().padLeft(2, '0')}-${m.day.toString().padLeft(2, '0')}';
    } catch (_) {
      return 'Not found';
    }
  }

  @override
  Widget build(BuildContext context) {
    final recent = AppScope.of(context).settings.recent;
    return GlassPanel(
      padding: const EdgeInsets.all(Space.md),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Padding(padding: EdgeInsets.fromLTRB(Space.xs, Space.xs, 0, Space.sm), child: SectionTitle('Recent')),
        if (recent.isEmpty)
          const Expanded(
            child: EmptyState(icon: Icons.history_rounded, title: 'No projects yet', message: 'Projects you open or create show up here.', compact: true),
          ),
        for (final (i, r) in recent.take(5).indexed)
          Hoverable(
            onTap: () => onOpen(r),
            radius: Radii.md,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.sm, horizontal: Space.sm),
              child: Row(children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: ShapeDecoration(shape: continuous(Radii.sm + 2), color: AppColors.accent.withValues(alpha: 0.14)),
                  child: const Icon(Icons.movie_outlined, size: 17, color: AppColors.accent),
                ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(p.basenameWithoutExtension(r), maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.headline.copyWith(fontSize: 13)),
                    const SizedBox(height: 1),
                    Text('${p.basename(p.dirname(r))}  ·  ${_ago(r)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.caption),
                  ]),
                ),
                const Icon(Icons.chevron_right_rounded, size: 18, color: AppColors.textFaint),
              ]),
            ),
          ).animate().fadeIn(delay: (400 + 50 * i).clamp(400, 800).ms, duration: 300.ms),
      ]),
    );
  }
}

class _HardwareCard extends StatelessWidget {
  const _HardwareCard();

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final hw = state.hw;
    final encoders = ((hw?['working_encoders'] as List?) ?? const []).cast<Json>();
    final best = encoders.isEmpty ? null : encoders.first;
    final gpus = ((hw?['gpu_names'] as List?) ?? const []).cast<String>();
    final decoderInfo = hw?['decoder'] as Json?;
    final decoder = decoderInfo?['hwaccel'];
    final gpuScale = decoderInfo?['gpu_scale'] != null;
    final gpuExport = decoderInfo?['gpu_export'] == true;
    final gpuEncode = best?['hardware'] == true;
    return GlassPanel(
      padding: const EdgeInsets.all(Space.md),
      child: AnimatedSize(
        duration: Motion.medium,
        curve: Motion.curve,
        alignment: Alignment.topCenter,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.xs, Space.xs, Space.xs, Space.sm),
            child: SectionTitle(
              'Performance',
              trailing: hw == null
                  ? null
                  : _Pill(
                      color: best == null ? AppColors.red : (gpuEncode ? AppColors.green : AppColors.gold),
                      text: best == null ? 'Unavailable' : (gpuEncode ? 'GPU accelerated' : 'CPU encoding'),
                    ),
            ),
          ),
          if (hw == null)
            Padding(
              padding: const EdgeInsets.all(Space.sm),
              child: Row(children: [
                const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: Space.md),
                Text('Checking your graphics card and encoders…', style: AppText.footnote),
              ]),
            )
          else ...[
            _row(Icons.memory_rounded, 'Processor', '${hw['cpu_threads']} threads'),
            _row(Icons.developer_board_rounded, 'Graphics', gpus.isEmpty ? 'No NVIDIA GPU detected' : gpus.join(', ')),
            _row(Icons.south_rounded, 'Decoding', decoder == null ? 'CPU' : '$decoder'.toUpperCase()),
            _row(Icons.north_rounded, 'Encoding', best == null ? 'FFmpeg missing — reinstall' : '${best['ffmpeg_name']}'),
            if (decoder != null)
              _row(
                Icons.bolt_rounded,
                'GPU pipeline',
                gpuExport
                    ? 'Analysis + export on GPU'
                    : gpuScale
                        ? 'Analysis on GPU'
                        : 'Off (CPU filters)',
              ),
          ],
        ]),
      ),
    );
  }

  Widget _row(IconData icon, String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 7, horizontal: Space.sm),
        child: Row(children: [
          Icon(icon, size: 15, color: AppColors.textMuted),
          const SizedBox(width: Space.sm),
          Text(k, style: AppText.footnote),
          const SizedBox(width: Space.md),
          Expanded(child: Text(v, textAlign: TextAlign.right, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.callout.copyWith(fontWeight: FontWeight.w500))),
        ]),
      );
}

class _Pill extends StatelessWidget {
  const _Pill({required this.color, required this.text});
  final Color color;
  final String text;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: ShapeDecoration(color: color.withValues(alpha: 0.14), shape: continuous(Radii.pill)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 6, height: 6, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text(text, style: AppText.caption.copyWith(color: color, letterSpacing: 0)),
        ]),
      );
}
