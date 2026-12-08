import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/app_state.dart';
import 'app_scope.dart';
import 'file_dialogs.dart';
import 'glass.dart';
import 'panels/settings_dialog.dart';
import 'theme.dart';

const videoExtensions = ['mp4', 'mkv', 'mov', 'webm', 'avi', 'ts', 'm4v'];

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  Future<void> _newProject(BuildContext context) async {
    final state = AppScope.read(context);
    final files = await FileDialogs.pickVideos(videoExtensions);
    if (files.isEmpty || !context.mounted) return;
    final presetId = await _pickPreset(context, state);
    if (presetId == null) return;
    final path = await FileDialogs.chooseSavePath(
      title: 'Save project as',
      fileName: '${p.basenameWithoutExtension(files.first)}.gmmproj',
      extension: 'gmmproj',
      initialDirectory: p.dirname(files.first),
    );
    if (path == null) return;
    await state.newProject(path: path, presetId: presetId, mediaPaths: files);
    // Start detection right away; the editor shows progress.
    state.analyze();
  }

  Future<String?> _pickPreset(BuildContext context, AppState state) async {
    if (state.presets.length == 1) return state.presets.first['id'] as String;
    return showDialog<String>(
      context: context,
      builder: (_) => SimpleDialog(
        title: const Text('Which game?'),
        children: [
          for (final pr in state.presets)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, pr['id'] as String),
              child: Text('${pr['name']}  ·  v${pr['version']}'),
            ),
        ],
      ),
    );
  }

  Future<void> _open(BuildContext context, [String? path]) async {
    final state = AppScope.read(context);
    path ??= await FileDialogs.pickProject();
    if (path == null) return;
    try {
      await state.openProject(path);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open project: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 880),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ShaderMask(
                  shaderCallback: (r) => const LinearGradient(colors: [AppColors.accent2, AppColors.accent, AppColors.hot]).createShader(r),
                  child: const Text('Montage Maker',
                      style: TextStyle(fontSize: 44, fontWeight: FontWeight.w800, color: Colors.white, letterSpacing: -1)),
                ),
                const SizedBox(height: 6),
                const Text('Drop in your gameplay. Get the eliminations, headshots and multi-kills cut into a montage.',
                    style: TextStyle(color: AppColors.textMuted, fontSize: 15)),
                const SizedBox(height: 24),
                if (!state.engineOk)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: GlassPanel(
                      tint: Colors.redAccent,
                      child: Text('The montage engine library could not be loaded.\n${state.engineError ?? ''}\n'
                          'Build it with scripts/build_core (see README).'),
                    ),
                  ),
                GlassPanel(
                  padding: const EdgeInsets.all(20),
                  child: Wrap(spacing: 12, runSpacing: 12, children: [
                    GlassButton(
                        label: 'New montage', icon: Icons.auto_awesome, primary: true, onPressed: state.engineOk ? () => _newProject(context) : null),
                    GlassButton(label: 'Open project', icon: Icons.folder_open, onPressed: state.engineOk ? () => _open(context) : null),
                    GlassButton(label: 'Settings', icon: Icons.tune, onPressed: () => showSettingsDialog(context)),
                  ]),
                ),
                const SizedBox(height: 16),
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(child: _RecentList(onOpen: (path) => _open(context, path))),
                  const SizedBox(width: 16),
                  const Expanded(child: _HardwareCard()),
                ]),
              ],
            ),
          ),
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
        for (final r in recent.take(6))
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.movie_filter_outlined, size: 18),
            title: Text(p.basenameWithoutExtension(r)),
            subtitle: Text(r, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
            onTap: () => onOpen(r),
          ),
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
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const SectionTitle('Acceleration'),
        if (hw == null)
          const Text('Checking your hardware…', style: TextStyle(color: AppColors.textMuted))
        else ...[
          _row(Icons.memory, 'CPU threads', '${hw['cpu_threads']}'),
          _row(Icons.developer_board, 'GPU', gpus.isEmpty ? 'No NVIDIA GPU found' : gpus.join(', ')),
          _row(Icons.download, 'Decode', decoder == null ? 'CPU' : '$decoder'),
          _row(Icons.upload, 'Encode', best == null ? 'None (install FFmpeg)' : '${best['ffmpeg_name']}${best['hardware'] == true ? '' : ' (CPU)'}'),
          for (final n in ((hw['notes'] as List?) ?? const []).cast<String>().take(3))
            Padding(padding: const EdgeInsets.only(top: 4), child: Text('• $n', style: const TextStyle(fontSize: 11, color: AppColors.textMuted))),
        ],
      ]),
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
