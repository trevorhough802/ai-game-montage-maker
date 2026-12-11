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
        title: const Text('Which game?'),
        children: [
          for (final pr in state.presets)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, pr['id'] as String),
              child: Text('${pr['name']}  ·  v${pr['version']}'),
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
        child: Stack(children: [
          Center(
            child: SingleChildScrollView(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 900),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ShaderMask(
                        shaderCallback: (r) =>
                            const LinearGradient(colors: [AppColors.accent2, AppColors.accent, AppColors.hot]).createShader(r),
                        child: const Text('Montage Maker',
                            style: TextStyle(fontSize: 46, fontWeight: FontWeight.w800, color: Colors.white, letterSpacing: -1)),
                      ).animate().fadeIn(duration: 500.ms).slideY(begin: 0.25, end: 0, curve: Motion.curve),
                      const SizedBox(height: 6),
                      const Text('Drop in your gameplay. Get the eliminations, headshots and multi-kills cut into a montage.',
                              style: TextStyle(color: AppColors.textMuted, fontSize: 15))
                          .animate()
                          .fadeIn(delay: 120.ms, duration: 500.ms),
                      const UpdateStrip(),
                      const SizedBox(height: 20),
                      if (!state.engineOk)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 16),
                          child: GlassPanel(
                            tint: Colors.redAccent,
                            child: Text('The montage engine library could not be loaded.\n${state.engineError ?? ''}\n'
                                'Build it with scripts/build_core (see README).'),
                          ),
                        ),
                      _DropZone(
                        active: _dragging,
                        enabled: state.engineOk,
                        onNew: () => _newProject(),
                        onOpen: () => _open(),
                        onSettings: () => showSettingsDialog(context),
                      ).animate().fadeIn(delay: 200.ms, duration: 450.ms).slideY(begin: 0.08, end: 0, curve: Motion.curve),
                      const SizedBox(height: 16),
                      LayoutBuilder(builder: (context, c) {
                        final recent = _RecentList(onOpen: _open);
                        const hw = _HardwareCard();
                        if (c.maxWidth < 640) {
                          return Column(children: [recent, const SizedBox(height: 16), hw]);
                        }
                        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Expanded(child: recent),
                          const SizedBox(width: 16),
                          const Expanded(child: hw),
                        ]);
                      }).animate().fadeIn(delay: 320.ms, duration: 450.ms).slideY(begin: 0.08, end: 0, curve: Motion.curve),
                      const SizedBox(height: 12),
                      Text(
                        'v${state.appVersion.isEmpty ? 'dev' : state.appVersion}'
                        ' · engine ${state.engineInfo?['engine_version'] ?? '-'}'
                        '${state.engineStaged != null ? ' (${state.engineStaged} on next launch)' : ''}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}

class _DropZone extends StatelessWidget {
  const _DropZone({required this.active, required this.enabled, required this.onNew, required this.onOpen, required this.onSettings});
  final bool active;
  final bool enabled;
  final VoidCallback onNew;
  final VoidCallback onOpen;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    return AnimatedScale(
      scale: active ? 1.02 : 1,
      duration: Motion.medium,
      curve: Motion.spring,
      child: AnimatedContainer(
        duration: Motion.medium,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: active ? AppColors.accent2 : Colors.transparent, width: 2),
          boxShadow: active ? [BoxShadow(color: AppColors.accent2.withValues(alpha: 0.4), blurRadius: 40)] : const [],
        ),
        child: GlassPanel(
          padding: const EdgeInsets.all(24),
          child: Column(children: [
            AnimatedSwitcher(
              duration: Motion.medium,
              child: Icon(active ? Icons.file_download : Icons.movie_creation_outlined,
                  key: ValueKey(active), size: 40, color: active ? AppColors.accent2 : Colors.white70),
            ),
            const SizedBox(height: 8),
            Text(active ? 'Drop to start a montage' : 'Drag recordings here, or',
                style: const TextStyle(fontSize: 15, color: AppColors.textMuted)),
            const SizedBox(height: 14),
            Wrap(alignment: WrapAlignment.center, spacing: 12, runSpacing: 12, children: [
              GlassButton(label: 'New montage', icon: Icons.auto_awesome, primary: true, onPressed: enabled ? onNew : null),
              GlassButton(label: 'Open project', icon: Icons.folder_open, onPressed: enabled ? onOpen : null),
              GlassButton(label: 'Settings', icon: Icons.tune, onPressed: onSettings),
            ]),
          ]),
        ),
      ),
    );
  }
}

class _RecentList extends StatelessWidget {
  const _RecentList({required this.onOpen});
  final void Function(String) onOpen;

  @override
  Widget build(BuildContext context) {
    final recent = AppScope.of(context).settings.recent;
    return GlassPanel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const SectionTitle('Recent projects'),
        if (recent.isEmpty) const Text('Nothing yet.', style: TextStyle(color: AppColors.textMuted)),
        for (final (i, r) in recent.take(6).indexed)
          Hoverable(
            onTap: () => onOpen(r),
            radius: 10,
            hoverScale: 1.015,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
              child: Row(children: [
                const Icon(Icons.movie_filter_outlined, size: 18, color: AppColors.accent2),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(p.basenameWithoutExtension(r), style: const TextStyle(fontWeight: FontWeight.w600)),
                    Text(r, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: AppColors.textMuted)),
                  ]),
                ),
              ]),
            ),
          ).animate().fadeIn(delay: (60 * i).ms, duration: 300.ms).slideX(begin: 0.05, end: 0),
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
    final decoder = (hw?['decoder'] as Json?)?['hwaccel'];
    return GlassPanel(
      child: AnimatedSize(
        duration: Motion.medium,
        curve: Motion.curve,
        alignment: Alignment.topCenter,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SectionTitle('Acceleration'),
          if (hw == null)
            const Row(children: [
              SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
              SizedBox(width: 10),
              Text('Testing your GPU and encoders…', style: TextStyle(color: AppColors.textMuted)),
            ])
          else ...[
            _row(Icons.memory, 'CPU threads', '${hw['cpu_threads']}'),
            _row(Icons.developer_board, 'GPU', gpus.isEmpty ? 'No NVIDIA GPU found' : gpus.join(', ')),
            _row(Icons.download, 'Decode', decoder == null ? 'CPU' : '$decoder'),
            _row(Icons.upload, 'Encode',
                best == null ? 'FFmpeg missing (reinstall the app)' : '${best['ffmpeg_name']}${best['hardware'] == true ? '' : ' (CPU)'}'),
            for (final n in ((hw['notes'] as List?) ?? const []).cast<String>().take(3))
              Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('• $n', style: const TextStyle(fontSize: 11, color: AppColors.textMuted))),
          ],
        ]),
      ),
    );
  }

  Widget _row(IconData icon, String k, String v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Icon(icon, size: 16, color: AppColors.accent2),
          const SizedBox(width: 8),
          SizedBox(width: 90, child: Text(k, style: const TextStyle(color: AppColors.textMuted, fontSize: 12))),
          Expanded(child: Text(v, style: const TextStyle(fontSize: 12))),
        ]),
      );
}
