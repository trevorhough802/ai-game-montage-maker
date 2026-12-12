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
              padding: const EdgeInsets.all(Space.md),
              child: Column(children: [
                _TopBar(onAddMedia: () => _addMedia(state), onPalette: () => _palette(state), onExport: () => _export(state))
                    .animate()
                    .fadeIn(duration: 300.ms)
                    .slideY(begin: -0.3, end: 0, curve: Motion.curve),
                const UpdateStrip(),
                if (_missing.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: Space.sm),
                    child: NoticeBar(
                      icon: Icons.link_off_rounded,
                      color: AppColors.gold,
                      message: '${_missing.length} recording${_missing.length == 1 ? ' is' : 's are'} not on this device. '
                          'Choose the folder that has them and they will be matched automatically.',
                      action: GlassButton(label: 'Locate…', onPressed: () => _relink(state)),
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
                            padding: const EdgeInsets.only(top: Space.sm),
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
                  selectedIndex: _mobileTab,
                  onDestinationSelected: (i) => setState(() => _mobileTab = i),
                  destinations: const [
                    NavigationDestination(icon: Icon(Icons.bolt_rounded), label: 'Moments'),
                    NavigationDestination(icon: Icon(Icons.tune_rounded), label: 'Edit'),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _wideLayout() {
    final state = AppScope.of(context);
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(
        width: 272,
        child: GlassPanel(
          padding: const EdgeInsets.fromLTRB(Space.md, Space.sm, Space.sm, Space.sm),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.only(left: Space.xs),
              child: PanelHeader(title: 'Moments', count: state.moments.isEmpty ? null : state.moments.length),
            ),
            const SizedBox(height: Space.xs),
            const Expanded(child: MomentsList()),
          ]),
        ),
      ).animate().fadeIn(delay: 60.ms, duration: 400.ms).slideX(begin: -0.04, end: 0, curve: Motion.emphasized),
      const SizedBox(width: Space.md),
      Expanded(
        child: Column(children: [
          Expanded(child: GlassPanel(padding: const EdgeInsets.all(Space.md), child: PreviewPane(key: _previewKey))),
          const SizedBox(height: Space.md),
          SizedBox(
            height: 132,
            child: GlassPanel(
              padding: const EdgeInsets.fromLTRB(Space.md, Space.xs, Space.md, Space.sm),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                PanelHeader(
                  title: 'Timeline',
                  actions: [Text('Drag to reorder  ·  Ctrl + scroll to zoom', style: AppText.caption.copyWith(color: AppColors.textFaint))],
                ),
                const Expanded(child: TimelineStrip()),
              ]),
            ),
          ),
        ]),
      ).animate().fadeIn(delay: 120.ms, duration: 400.ms).scale(begin: const Offset(0.985, 0.985), curve: Motion.emphasized),
      const SizedBox(width: Space.md),
      const SizedBox(width: 332, child: GlassPanel(padding: EdgeInsets.all(Space.md), child: Inspector()))
          .animate()
          .fadeIn(delay: 180.ms, duration: 400.ms)
          .slideX(begin: 0.04, end: 0, curve: Motion.emphasized),
    ]);
  }

  Widget _narrowLayout() => Column(children: [
        AspectRatio(aspectRatio: 16 / 10, child: GlassPanel(padding: const EdgeInsets.all(Space.sm), child: PreviewPane(key: _previewKey))),
        const SizedBox(height: Space.sm),
        const SizedBox(height: 96, child: GlassPanel(padding: EdgeInsets.all(Space.xs), child: TimelineStrip(pixelsPerSecond: 8))),
        const SizedBox(height: Space.sm),
        Expanded(
          child: GlassPanel(
            padding: const EdgeInsets.all(Space.md),
            child: IndexedStack(index: _mobileTab, children: const [MomentsList(), Inspector()]),
          ),
        ),
      ]);
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.onAddMedia, required this.onPalette, required this.onExport});
  final VoidCallback onAddMedia;
  final VoidCallback onPalette;
  final VoidCallback onExport;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final name = state.project?['name'] as String? ?? p.basenameWithoutExtension(state.projectPath ?? '');
    final presetId = (state.project?['preset'] as Json?)?['id'] as String? ?? 'fortnite';
    final presetName = (state.project?['preset'] as Json?)?['name'] as String? ?? 'Fortnite';
    final compact = MediaQuery.sizeOf(context).width < 1180;
    return GlassPanel(
      padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.sm - 2),
      radius: Radii.lg,
      child: Row(children: [
        ToolbarButton(
          icon: Icons.chevron_left_rounded,
          tooltip: 'Back to projects',
          onPressed: () async {
            if (state.dirty) await state.save();
            state.closeProject();
          },
        ),
        const SizedBox(width: Space.xs),
        Flexible(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Row(mainAxisSize: MainAxisSize.min, children: [
              Flexible(child: Text(name, overflow: TextOverflow.ellipsis, style: AppText.headline)),
              AnimatedSwitcher(
                duration: Motion.medium,
                child: state.dirty
                    ? Tooltip(
                        key: const ValueKey('dirty'),
                        message: 'Unsaved changes',
                        child: Container(
                          margin: const EdgeInsets.only(left: 6),
                          width: 6,
                          height: 6,
                          decoration: const BoxDecoration(color: AppColors.textMuted, shape: BoxShape.circle),
                        ),
                      )
                    : const SizedBox(key: ValueKey('clean')),
              ),
            ]),
            AnimatedSwitcher(
              duration: Motion.medium,
              child: Text(
                '$presetName  ·  ${state.timeline.length} clips  ·  ${_dur(state.timelineDuration)}',
                key: ValueKey('${state.timeline.length}-${state.timelineDuration.round()}'),
                style: AppText.caption,
              ),
            ),
          ]),
        ),
        const SizedBox(width: Space.lg),
        const Spacer(),
        // Search field look-alike that opens the command palette.
        Tooltip(
          message: 'Search actions',
          child: Hoverable(
            onTap: onPalette,
            radius: Radii.sm + 2,
            child: Container(
              width: compact ? 180 : 260,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: ShapeDecoration(
                color: Colors.black.withValues(alpha: 0.22),
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(Radii.sm + 2),
                  side: BorderSide(color: Colors.white.withValues(alpha: 0.06), width: 0.5),
                ),
              ),
              child: Row(children: [
                const Icon(Icons.search_rounded, size: 16, color: AppColors.textFaint),
                const SizedBox(width: 8),
                Expanded(child: Text('Search', style: AppText.callout.copyWith(color: AppColors.textFaint))),
                const KeyCap('Ctrl K'),
              ]),
            ),
          ),
        ),
        const Spacer(),
        const SizedBox(width: Space.lg),
        ToolbarButton(icon: Icons.undo_rounded, tooltip: 'Undo  (Ctrl Z)', onPressed: state.canUndo ? state.undo : null),
        ToolbarButton(icon: Icons.redo_rounded, tooltip: 'Redo  (Ctrl Y)', onPressed: state.canRedo ? state.redo : null),
        const ToolbarDivider(),
        ToolbarButton(icon: Icons.add_photo_alternate_outlined, tooltip: 'Add recordings', onPressed: state.busy ? null : onAddMedia),
        ToolbarButton(icon: Icons.sports_esports_outlined, tooltip: 'Game preset', onPressed: () => showPresetEditor(context, presetId)),
        ToolbarButton(icon: Icons.settings_outlined, tooltip: 'Settings', onPressed: () => showSettingsDialog(context)),
        const ToolbarDivider(),
        GlassButton(
          label: compact ? 'Detect' : 'Detect Highlights',
          icon: Icons.auto_awesome_outlined,
          tooltip: 'Scan the recordings with the game preset and rebuild the montage',
          onPressed: state.busy ? null : () => state.analyze(),
        ),
        const SizedBox(width: Space.sm),
        GlassButton(
          label: 'Export',
          icon: Icons.ios_share_rounded,
          primary: true,
          tooltip: 'Export the montage  (Ctrl E)',
          onPressed: state.busy || state.timeline.isEmpty ? null : onExport,
        ),
        const SizedBox(width: Space.xs),
      ]),
    );
  }

  static String _dur(double s) => s < 60 ? '${s.toStringAsFixed(0)}s' : '${s ~/ 60}m ${(s % 60).round().toString().padLeft(2, '0')}s';
}

class _ErrorBar extends StatelessWidget {
  const _ErrorBar({required this.state});
  final AppState state;

  @override
  Widget build(BuildContext context) => NoticeBar(
        icon: Icons.error_outline_rounded,
        color: AppColors.red,
        message: state.lastError ?? '',
        onClose: state.clearError,
      );
}
