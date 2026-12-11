import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:path/path.dart' as p;

import '../core/app_state.dart';
import 'app_scope.dart';
import 'file_dialogs.dart';
import 'glass.dart';
import 'command_palette.dart';
import 'home_screen.dart' show videoExtensions, isVideoPath;
import 'motion.dart';
import 'panels/inspector.dart';
import 'panels/preset_editor.dart';
import 'panels/settings_dialog.dart';
import 'theme.dart';
import 'widgets/preview.dart';
import 'widgets/progress.dart';
import 'widgets/timeline.dart';
import 'widgets/update_banner.dart';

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

  Future<void> _addMedia(AppState state, [List<String>? dropped]) async {
    final files = dropped ?? await FileDialogs.pickVideos(videoExtensions);
    if (files.isEmpty || state.busy) return;
    await state.addMedia(files);
    await state.analyze();
  }

  Future<void> _export(AppState state) async {
    final out = await FileDialogs.chooseSavePath(
      title: 'Export montage',
      fileName: '${p.basenameWithoutExtension(state.projectPath!)}_montage.mp4',
      extension: 'mp4',
      initialDirectory: p.dirname(state.projectPath!),
    );
    if (out != null) await state.export(out);
  }

  void _palette(AppState s) {
    final presetId = (s.project?['preset'] as Json?)?['id'] as String? ?? 'fortnite';
    showCommandPalette(context, [
      PaletteAction('Detect highlights', Icons.radar, () => s.analyze(), keywords: 'analyze scan rebuild'),
      PaletteAction('Export montage', Icons.rocket_launch, () => _export(s), shortcut: 'Ctrl+E', keywords: 'render save video'),
      PaletteAction('Save project', Icons.save_outlined, s.save, shortcut: 'Ctrl+S'),
      PaletteAction('Undo', Icons.undo, s.undo, shortcut: 'Ctrl+Z'),
      PaletteAction('Redo', Icons.redo, s.redo, shortcut: 'Ctrl+Y'),
      PaletteAction('Add recordings', Icons.video_library_outlined, () => _addMedia(s), keywords: 'import media video'),
      PaletteAction('Draw blur region', Icons.blur_on, _toggleDraw, shortcut: 'B', keywords: 'redact hide'),
      PaletteAction('Blur kill feed', Icons.auto_fix_high, () => s.applyCommands([{'op': 'add_suggested_blur', 'suggestion': 'killfeed'}]),
          keywords: 'names redact'),
      PaletteAction('Best plays first', Icons.sort, () => s.applyCommands([{'op': 'set_order', 'order': 'score_descending'}, {'op': 'rebuild_montage'}])),
      PaletteAction('Build up to the best play', Icons.trending_up,
          () => s.applyCommands([{'op': 'set_order', 'order': 'score_ascending'}, {'op': 'rebuild_montage'}])),
      PaletteAction('Chronological order', Icons.schedule, () => s.applyCommands([{'op': 'set_order', 'order': 'chronological'}, {'op': 'rebuild_montage'}])),
      for (final secs in [30, 60, 90])
        PaletteAction('Make it $secs seconds', Icons.timer_outlined,
            () => s.applyCommands([{'op': 'set_target_duration', 'seconds': secs}, {'op': 'rebuild_montage'}]), keywords: 'length duration'),
      PaletteAction('Edit game preset', Icons.sports_esports_outlined, () => showPresetEditor(context, presetId), keywords: 'fortnite regions thresholds'),
      PaletteAction('Check for updates', Icons.system_update_alt, () => s.checkForUpdates(userInitiated: true)),
      PaletteAction('Settings', Icons.settings_outlined, () => showSettingsDialog(context)),
      PaletteAction('Close project', Icons.arrow_back, () async {
        if (s.dirty) await s.save();
        s.closeProject();
      }),
    ]);
  }

  void _toggleDraw() => _previewKey.currentState?.setState(() {
        _previewKey.currentState!.drawMode = !_previewKey.currentState!.drawMode;
      });

  Map<ShortcutActivator, VoidCallback> _shortcuts(AppState s) => {
        const SingleActivator(LogicalKeyboardKey.keyS, control: true): s.save,
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): s.undo,
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): s.redo,
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true): s.redo,
        const SingleActivator(LogicalKeyboardKey.space): () => _previewKey.currentState?.togglePlay(),
        const SingleActivator(LogicalKeyboardKey.keyB): _toggleDraw,
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () => _palette(s),
        const SingleActivator(LogicalKeyboardKey.keyE, control: true): () => _export(s),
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
          body: DropTarget(
            onDragDone: (d) => _addMedia(state, d.files.map((f) => f.path).where(isVideoPath).toList()),
            child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(children: [
                _TopBar(onAddMedia: () => _addMedia(state), onPalette: () => _palette(state))
                    .animate()
                    .fadeIn(duration: 300.ms)
                    .slideY(begin: -0.3, end: 0, curve: Motion.curve),
                const UpdateStrip(),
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
                AnimatedSize(
                  duration: Motion.medium,
                  curve: Motion.curve,
                  child: AnimatedSwitcher(
                    duration: Motion.medium,
                    transitionBuilder: (c, a) => FadeTransition(
                      opacity: a,
                      child: SizeTransition(sizeFactor: a, axisAlignment: -1, child: c),
                    ),
                    child: state.job != null
                        ? Padding(
                            key: const ValueKey('job'),
                            padding: const EdgeInsets.only(top: 8),
                            child: JobProgressCard(job: state.job!, onCancel: state.cancelJob),
                          )
                        : state.lastError != null
                            ? Padding(key: const ValueKey('err'), padding: const EdgeInsets.only(top: 8), child: _ErrorBar(state: state))
                            : const SizedBox(key: ValueKey('none'), width: double.infinity),
                  ),
                ),
                const SizedBox(height: 10),
                Expanded(child: wide ? _wideLayout() : _narrowLayout()),
              ]),
            ),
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
        ).animate().fadeIn(delay: 80.ms, duration: 350.ms).slideX(begin: -0.06, end: 0, curve: Motion.curve),
        const SizedBox(width: 12),
        Expanded(
          child: Column(children: [
            Expanded(child: GlassPanel(child: PreviewPane(key: _previewKey))),
            const SizedBox(height: 12),
            const SizedBox(height: 120, child: GlassPanel(padding: EdgeInsets.all(6), child: TimelineStrip())),
          ]),
        ).animate().fadeIn(delay: 140.ms, duration: 350.ms).scale(begin: const Offset(0.98, 0.98), curve: Motion.curve),
        const SizedBox(width: 12),
        const SizedBox(width: 340, child: GlassPanel(child: Inspector()))
            .animate()
            .fadeIn(delay: 200.ms, duration: 350.ms)
            .slideX(begin: 0.06, end: 0, curve: Motion.curve),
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
  const _TopBar({required this.onAddMedia, required this.onPalette});
  final VoidCallback onAddMedia;
  final VoidCallback onPalette;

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
        AnimatedSwitcher(
          duration: Motion.medium,
          transitionBuilder: (c, a) => FadeTransition(
            opacity: a,
            child: SlideTransition(position: Tween(begin: const Offset(0, 0.4), end: Offset.zero).animate(a), child: c),
          ),
          child: Text('${state.timeline.length} clips · ${state.timelineDuration.toStringAsFixed(0)}s',
              key: ValueKey('${state.timeline.length}-${state.timelineDuration.round()}'),
              style: const TextStyle(color: AppColors.textMuted, fontSize: 12)),
        ),
        const Spacer(),
        Tooltip(
          message: 'Command palette (Ctrl+K)',
          child: Hoverable(
            onTap: onPalette,
            radius: 10,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                color: Colors.white.withValues(alpha: 0.06),
                border: Border.all(color: AppColors.glassBorder),
              ),
              child: const Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.search, size: 16, color: AppColors.textMuted),
                SizedBox(width: 6),
                Text('Search commands', style: TextStyle(fontSize: 12, color: AppColors.textMuted)),
                SizedBox(width: 10),
                Text('Ctrl K', style: TextStyle(fontSize: 11, color: AppColors.textMuted)),
              ]),
            ),
          ),
        ),
        const SizedBox(width: 8),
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

class _ErrorBar extends StatelessWidget {
  const _ErrorBar({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) {
    return GlassPanel(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      radius: 12,
      tint: Colors.redAccent,
      child: Row(children: [
        const Icon(Icons.error_outline, color: Colors.redAccent),
        const SizedBox(width: 8),
        Expanded(child: Text(state.lastError ?? '')),
        IconButton(icon: const Icon(Icons.close, size: 18), onPressed: state.clearError),
      ]),
    );
  }
}
