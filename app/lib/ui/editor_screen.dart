import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../core/app_state.dart';
import 'app_scope.dart';
import 'file_dialogs.dart';
import 'glass.dart';
import 'home_screen.dart' show videoExtensions;
import 'panels/inspector.dart';
import 'panels/preset_editor.dart';
import 'panels/settings_dialog.dart';
import 'theme.dart';
import 'widgets/preview.dart';
import 'widgets/timeline.dart';

class EditorScreen extends StatefulWidget {
  const EditorScreen({super.key});
  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  final _previewKey = GlobalKey<PreviewPaneState>();
  List<String> _missing = [];
  int _mobileTab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final missing = await AppScope.read(context).missingMedia();
      if (mounted) setState(() => _missing = missing);
    });
  }

  Future<void> _relink(AppState state) async {
    final dir = await FileDialogs.pickDirectory('Where are the recordings on this device?');
    if (dir == null) return;
    final n = await state.relink(dir);
    final missing = await state.missingMedia();
    setState(() => _missing = missing);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Found $n of ${n + missing.length} missing recordings.')));
    }
  }

  Future<void> _addMedia(AppState state) async {
    final files = await FileDialogs.pickVideos(videoExtensions);
    if (files.isEmpty) return;
    await state.addMedia(files);
    await state.analyze();
  }

  Map<ShortcutActivator, VoidCallback> _shortcuts(AppState s) => {
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): s.save,
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): s.undo,
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): s.redo,
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true): s.redo,
        const SingleActivator(LogicalKeyboardKey.space): () => _previewKey.currentState?.togglePlay(),
        const SingleActivator(LogicalKeyboardKey.keyB): () => _previewKey.currentState?.setState(() {
              _previewKey.currentState!.drawMode = !_previewKey.currentState!.drawMode;
            }),
        const SingleActivator(LogicalKeyboardKey.delete): () {
          if (s.selectedBlurId != null) {
            s.removeBlur(s.selectedBlurId!);
          } else if (s.selectedClipId != null) {
            s.removeClip(s.selectedClipId!);
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _step(s, 1),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _step(s, -1),
      };

  void _step(AppState s, int d) {
    final clips = s.timeline;
    if (clips.isEmpty) return;
    final i = clips.indexWhere((c) => c['id'] == s.selectedClipId);
    s.selectClip(clips[(i + d).clamp(0, clips.length - 1)]['id'] as String);
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final wide = MediaQuery.sizeOf(context).width >= 1000;
    return CallbackShortcuts(
      bindings: _shortcuts(state),
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(children: [
                _TopBar(onAddMedia: () => _addMedia(state)),
                if (_missing.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: GlassPanel(
                      tint: AppColors.gold,
                      child: Row(children: [
                        const Icon(Icons.link_off, color: AppColors.gold),
                        const SizedBox(width: 8),
                        Expanded(child: Text('${_missing.length} recording(s) are not on this device yet. '
                            'Point to the folder that has them and they will be matched automatically.')),
                        GlassButton(label: 'Find recordings', onPressed: () => _relink(state)),
                      ]),
                    ),
                  ),
                if (state.busy || state.lastError != null) _StatusBar(state: state),
                const SizedBox(height: 10),
                Expanded(child: wide ? _wideLayout() : _narrowLayout()),
              ]),
            ),
          ),
          bottomNavigationBar: wide
              ? null
              : NavigationBar(
                  backgroundColor: Colors.black.withValues(alpha: 0.3),
                  selectedIndex: _mobileTab,
                  onDestinationSelected: (i) => setState(() => _mobileTab = i),
                  destinations: const [
                    NavigationDestination(icon: Icon(Icons.local_fire_department), label: 'Moments'),
                    NavigationDestination(icon: Icon(Icons.tune), label: 'Edit'),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _wideLayout() => Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SizedBox(
          width: 280,
          child: GlassPanel(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: const [
              SectionTitle('Moments'),
              Expanded(child: MomentsList()),
            ]),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(children: [
            Expanded(child: GlassPanel(child: PreviewPane(key: _previewKey))),
            const SizedBox(height: 12),
            const SizedBox(height: 120, child: GlassPanel(padding: EdgeInsets.all(6), child: TimelineStrip())),
          ]),
        ),
        const SizedBox(width: 12),
        const SizedBox(width: 340, child: GlassPanel(child: Inspector())),
      ]);

  Widget _narrowLayout() => Column(children: [
        AspectRatio(aspectRatio: 16 / 10, child: GlassPanel(padding: const EdgeInsets.all(6), child: PreviewPane(key: _previewKey))),
        const SizedBox(height: 8),
        const SizedBox(height: 96, child: GlassPanel(padding: EdgeInsets.all(4), child: TimelineStrip(pixelsPerSecond: 8))),
        const SizedBox(height: 8),
        Expanded(
          child: GlassPanel(
            child: IndexedStack(index: _mobileTab, children: const [MomentsList(), Inspector()]),
          ),
        ),
      ]);
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.onAddMedia});
  final VoidCallback onAddMedia;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final name = state.project?['name'] as String? ?? p.basenameWithoutExtension(state.projectPath ?? '');
    final presetId = (state.project?['preset'] as Json?)?['id'] as String? ?? 'fortnite';
    return GlassPanel(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      radius: 14,
      child: Row(children: [
        IconButton(
          tooltip: 'Close project',
          icon: const Icon(Icons.arrow_back),
          onPressed: () async {
            if (state.dirty) await state.save();
            state.closeProject();
          },
        ),
        Flexible(child: Text(name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
        if (state.dirty) const Padding(padding: EdgeInsets.only(left: 6), child: Icon(Icons.circle, size: 8, color: AppColors.gold)),
        const SizedBox(width: 12),
        Text('${state.timeline.length} clips · ${state.timelineDuration.toStringAsFixed(0)}s',
            style: const TextStyle(color: AppColors.textMuted, fontSize: 12)),
        const Spacer(),
        IconButton(tooltip: 'Undo (Ctrl+Z)', icon: const Icon(Icons.undo), onPressed: state.canUndo ? state.undo : null),
        IconButton(tooltip: 'Redo (Ctrl+Y)', icon: const Icon(Icons.redo), onPressed: state.canRedo ? state.redo : null),
        IconButton(tooltip: 'Add recordings', icon: const Icon(Icons.video_library_outlined), onPressed: state.busy ? null : onAddMedia),
        IconButton(tooltip: 'Game preset', icon: const Icon(Icons.sports_esports_outlined), onPressed: () => showPresetEditor(context, presetId)),
        IconButton(tooltip: 'Settings', icon: const Icon(Icons.settings_outlined), onPressed: () => showSettingsDialog(context)),
        const SizedBox(width: 6),
        GlassButton(
          label: 'Detect highlights',
          icon: Icons.radar,
          tooltip: 'Scan the recordings with the game preset and rebuild the montage',
          onPressed: state.busy ? null : () => state.analyze(),
        ),
        const SizedBox(width: 6),
        GlassButton(label: 'Save', icon: Icons.save_outlined, onPressed: state.dirty ? state.save : null, tooltip: 'Ctrl+S'),
      ]),
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: GlassPanel(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        radius: 12,
        tint: state.lastError != null && !state.busy ? Colors.redAccent : null,
        child: state.busy
            ? Row(children: [
                SizedBox(width: 220, child: Text(state.progressMessage, overflow: TextOverflow.ellipsis)),
                Expanded(child: LinearProgressIndicator(value: state.progress, minHeight: 6, borderRadius: BorderRadius.circular(4))),
                const SizedBox(width: 10),
                Text('${(state.progress * 100).toStringAsFixed(0)}%'),
              ])
            : Row(children: [
                const Icon(Icons.error_outline, color: Colors.redAccent),
                const SizedBox(width: 8),
                Expanded(child: Text(state.lastError ?? '')),
                IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () {
                  state.lastError = null;
                  // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
                  state.notifyListeners();
                }),
              ]),
      ),
    );
  }
}
