import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/app_state.dart';
import '../app_scope.dart';
import '../file_dialogs.dart';
import '../glass.dart';
import '../motion.dart';
import '../theme.dart';
import 'ai_panel.dart';

/// Right-hand inspector: clip, blur, export and AI tabs.
class Inspector extends StatefulWidget {
  const Inspector({super.key, this.initialTab = 0});
  final int initialTab;

  @override
  State<Inspector> createState() => _InspectorState();
}

class _InspectorState extends State<Inspector> {
  late int _tab = widget.initialTab;

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      SegmentedPills<int>(
        options: const {0: 'Clip', 1: 'Blur', 2: 'Export', 3: 'Assistant'},
        icons: const {0: Icons.content_cut_rounded, 1: Icons.blur_on_rounded, 2: Icons.ios_share_rounded, 3: Icons.auto_awesome_outlined},
        value: _tab,
        onChanged: (t) => setState(() => _tab = t),
      ),
      const SizedBox(height: Space.lg),
      Expanded(
        child: AnimatedSwitcher(
          duration: Motion.medium,
          switchInCurve: Motion.curve,
          transitionBuilder: (c, a) => FadeTransition(
            opacity: a,
            child: SlideTransition(position: Tween(begin: const Offset(0, 0.015), end: Offset.zero).animate(a), child: c),
          ),
          child: KeyedSubtree(
            key: ValueKey(_tab),
            child: const [ClipPanel(), BlurPanel(), ExportPanel(), AiPanel()][_tab],
          ),
        ),
      ),
    ]);
  }
}

/// Label on the left, control on the right: the standard settings row.
class _Row extends StatelessWidget {
  const _Row(this.label, this.child);
  final String label;
  final Widget child;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.xs),
        child: Row(children: [
          Expanded(child: Text(label, style: AppText.callout)),
          child,
        ]),
      );
}

/// Grouped inset container, like a settings group.
class _Group extends StatelessWidget {
  const _Group({required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.xs),
        decoration: ShapeDecoration(color: Colors.black.withValues(alpha: 0.18), shape: continuous(Radii.md)),
        child: Column(children: [
          for (final (i, c) in children.indexed) ...[
            if (i > 0) const Divider(),
            c,
          ],
        ]),
      );
}

/// −/+ stepper for nudging a time.
class _Nudge extends StatelessWidget {
  const _Nudge({required this.onMinus, required this.onPlus});
  final VoidCallback onMinus;
  final VoidCallback onPlus;
  @override
  Widget build(BuildContext context) => Container(
        decoration: ShapeDecoration(color: AppColors.fill, shape: continuous(Radii.sm)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          _tiny(Icons.remove_rounded, 'Earlier 0.5s', onMinus),
          Container(width: 1, height: 14, color: AppColors.separator),
          _tiny(Icons.add_rounded, 'Later 0.5s', onPlus),
        ]),
      );

  Widget _tiny(IconData i, String tip, VoidCallback f) => Tooltip(
        message: tip,
        child: Hoverable(
          onTap: f,
          radius: Radii.sm,
          child: SizedBox(width: 28, height: 26, child: Icon(i, size: 15, color: AppColors.textMuted)),
        ),
      );
}

class _NumField extends StatefulWidget {
  const _NumField({required this.label, required this.value, required this.onSubmit});
  final String label;
  final double value;
  final ValueChanged<double> onSubmit;

  @override
  State<_NumField> createState() => _NumFieldState();
}

class _NumFieldState extends State<_NumField> {
  late final TextEditingController _c = TextEditingController(text: widget.value.toStringAsFixed(2));

  @override
  void didUpdateWidget(_NumField old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value) _c.text = widget.value.toStringAsFixed(2);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
        controller: _c,
        style: AppText.mono.copyWith(fontSize: 13),
        decoration: InputDecoration(labelText: widget.label, suffixText: 's'),
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        onSubmitted: (v) {
          final d = double.tryParse(v);
          if (d != null) widget.onSubmit(d);
        },
      );
}

class ClipPanel extends StatelessWidget {
  const ClipPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final clip = state.timeline.where((c) => c['id'] == state.selectedClipId).firstOrNull;
    if (clip == null) {
      return const EmptyState(
        icon: Icons.content_cut_rounded,
        title: 'No clip selected',
        message: 'Select a clip on the timeline to trim it, retitle it or change its speed.',
      );
    }
    final id = clip['id'] as String;
    final speed = ((clip['speed'] as num?) ?? 1).toDouble();
    final inS = (clip['in_s'] as num).toDouble();
    final outS = (clip['out_s'] as num).toDouble();
    final score = ((clip['score'] as num?) ?? 0).round();
    return ListView(padding: EdgeInsets.zero, children: [
      TextFormField(
        key: ValueKey('title-$id'),
        initialValue: clip['title'] as String? ?? '',
        style: AppText.title2,
        decoration: const InputDecoration(hintText: 'Clip title', filled: false, border: InputBorder.none, enabledBorder: InputBorder.none, contentPadding: EdgeInsets.zero),
        onFieldSubmitted: (v) => state.updateClip(id, {'title': v}),
      ),
      const SizedBox(height: Space.xs),
      Row(children: [
        _Stat(label: 'Length', value: '${((outS - inS) / speed).toStringAsFixed(1)}s'),
        _Stat(label: 'Score', value: '$score', color: score >= 50 ? AppColors.hot : (score >= 25 ? AppColors.accent : AppColors.accent2)),
        _Stat(label: 'Source', value: '${clip['media_id']}'),
      ]),
      const SizedBox(height: Space.lg),
      const SectionTitle('Trim'),
      Row(children: [
        Expanded(child: _NumField(label: 'Start', value: inS, onSubmit: (v) => state.updateClip(id, {'in_s': v}))),
        const SizedBox(width: Space.sm),
        _Nudge(
          onMinus: () => state.updateClip(id, {'in_s': (inS - 0.5).clamp(0, outS - 0.1)}),
          onPlus: () => state.updateClip(id, {'in_s': (inS + 0.5).clamp(0, outS - 0.1)}),
        ),
      ]),
      const SizedBox(height: Space.sm),
      Row(children: [
        Expanded(child: _NumField(label: 'End', value: outS, onSubmit: (v) => state.updateClip(id, {'out_s': v}))),
        const SizedBox(width: Space.sm),
        _Nudge(
          onMinus: () => state.updateClip(id, {'out_s': (outS - 0.5).clamp(inS + 0.1, double.infinity)}),
          onPlus: () => state.updateClip(id, {'out_s': outS + 0.5}),
        ),
      ]),
      const SizedBox(height: Space.lg),
      const SectionTitle('Speed'),
      SegmentedPills<double>(
        options: {0.25: '¼×', 0.5: '½×', 1.0: '1×', 1.5: '1.5×', 2.0: '2×'},
        value: speed,
        onChanged: (v) => state.updateClip(id, {'speed': v}),
      ),
      const SizedBox(height: Space.xl),
      GlassButton(label: 'Remove from Montage', icon: Icons.delete_outline_rounded, kind: ButtonKind.destructive, onPressed: () => state.removeClip(id)),
    ]);
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value, this.color});
  final String label;
  final String value;
  final Color? color;
  @override
  Widget build(BuildContext context) => Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: AppText.caption.copyWith(color: AppColors.textFaint)),
          const SizedBox(height: 2),
          Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppText.headline.copyWith(color: color ?? AppColors.text, fontFeatures: const [FontFeature.tabularFigures()])),
        ]),
      );
}

class BlurPanel extends StatelessWidget {
  const BlurPanel({super.key});

  Future<void> _suggestions(BuildContext context, AppState state) async {
    final preset = await state.engine.call('effective_preset', {'project': state.project}) as Json;
    final sugg = ((preset['blur_suggestions'] as Json?) ?? {});
    if (!context.mounted) return;
    final chosen = await showDialog<String>(
      context: context,
      builder: (_) => SimpleDialog(
        title: const Text('Blur a common area'),
        children: [
          for (final e in sugg.entries)
            SimpleDialogOption(onPressed: () => Navigator.pop(context, e.key), child: Text((e.value as Json)['label'] as String)),
        ],
      ),
    );
    if (chosen != null) await state.applyCommands([{'op': 'add_suggested_blur', 'suggestion': chosen}]);
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final blurs = state.blurRegions;
    final sel = blurs.where((b) => b['id'] == state.selectedBlurId).firstOrNull;
    return ListView(padding: EdgeInsets.zero, children: [
      Text('Hide names, chat or anything else. Draw on the preview, or pick a common HUD area.', style: AppText.footnote),
      const SizedBox(height: Space.md),
      Row(children: [
        Expanded(child: GlassButton(label: 'Common Area…', icon: Icons.auto_fix_high_outlined, onPressed: () => _suggestions(context, state))),
      ]),
      const SizedBox(height: Space.lg),
      SectionTitle('Regions', trailing: Text('${blurs.length}', style: AppText.caption)),
      if (blurs.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: Space.lg),
          child: EmptyState(icon: Icons.blur_on_rounded, title: 'No blur regions', message: 'Press B on the preview to draw one.', compact: true),
        ),
      for (final b in blurs)
        Padding(
          padding: const EdgeInsets.only(bottom: Space.xs),
          child: Hoverable(
            onTap: () => state.selectBlur(b['id'] as String),
            radius: Radii.sm + 2,
            child: AnimatedContainer(
              duration: Motion.medium,
              padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.xs + 2),
              decoration: ShapeDecoration(
                shape: continuous(Radii.sm + 2),
                color: b['id'] == state.selectedBlurId ? AppColors.accent.withValues(alpha: 0.16) : AppColors.fill,
              ),
              child: Row(children: [
                SizedBox(
                  width: 22,
                  height: 22,
                  child: Checkbox(value: b['enabled'] != false, onChanged: (v) => state.updateBlur(b['id'] as String, {'enabled': v})),
                ),
                const SizedBox(width: Space.sm),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text((b['label'] as String?)?.isNotEmpty == true ? b['label'] as String : 'Region ${b['id']}',
                        style: AppText.callout.copyWith(fontWeight: FontWeight.w500)),
                    Text(
                        '${b['media_id']}  ·  ${(b['start_s'] as num).toStringAsFixed(1)}s – ${(b['end_s'] as num) > 1e9 ? 'end' : '${(b['end_s'] as num).toStringAsFixed(1)}s'}',
                        style: AppText.caption),
                  ]),
                ),
                ToolbarButton(icon: Icons.close_rounded, tooltip: 'Remove region', onPressed: () => state.removeBlur(b['id'] as String)),
              ]),
            ),
          ),
        ),
      AnimatedSize(
        duration: Motion.medium,
        curve: Motion.curve,
        child: sel == null
            ? const SizedBox(width: double.infinity)
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const SizedBox(height: Space.lg),
                const SectionTitle('Style'),
                SegmentedPills<String>(
                  options: const {'gaussian': 'Blur', 'pixelate': 'Pixelate', 'redact': 'Black Box'},
                  value: sel['style'] as String? ?? 'gaussian',
                  onChanged: (v) => state.updateBlur(sel['id'] as String, {'style': v}),
                ),
                const SizedBox(height: Space.md),
                SectionTitle('Strength', trailing: Text('${sel['strength'] ?? 40}', style: AppText.mono)),
                Slider(
                  min: 1,
                  max: 100,
                  value: ((sel['strength'] as num?) ?? 40).toDouble(),
                  onChanged: (v) => state.updateBlur(sel['id'] as String, {'strength': v.round()}),
                ),
              ]),
      ),
    ]);
  }
}

class ExportPanel extends StatelessWidget {
  const ExportPanel({super.key});

  Future<void> _export(BuildContext context, AppState state) async {
    final base = '${p.basenameWithoutExtension(state.projectPath!)}_montage.mp4';
    final out = await FileDialogs.chooseSavePath(
      title: 'Export montage',
      fileName: base,
      extension: 'mp4',
      initialDirectory: p.dirname(state.projectPath!),
    );
    if (out == null) return;
    final result = await state.export(out);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(result != null ? 'Exported to $result' : 'Export failed: ${state.lastError}'),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final e = state.exportSettings;
    final encoders = ((state.hw?['working_encoders'] as List?) ?? const []).cast<Json>();
    final res = e['height'] == null ? 'source' : '${e['height']}';
    final fps = ((e['fps'] as num?) ?? 60).toInt();
    return Column(children: [
      Expanded(
        child: ListView(padding: EdgeInsets.zero, children: [
          const SectionTitle('Format'),
          SegmentedPills<String>(
            options: const {'h264': 'H.264', 'hevc': 'HEVC', 'av1': 'AV1'},
            value: e['codec'] as String? ?? 'h264',
            onChanged: (v) => state.updateExport({'codec': v, 'encoder_override': null}),
          ),
          const SizedBox(height: Space.lg),
          _Group(children: [
            _Row(
              'Resolution',
              _Menu<String>(
                value: res,
                items: const {
                  'source': 'Original',
                  '2160': '4K',
                  '1440': '1440p',
                  '1080': '1080p',
                  '720': '720p',
                  '1920v': 'Vertical 9:16',
                },
                onChanged: (v) {
                  final sizes = {
                    'source': [null, null],
                    '2160': [3840, 2160],
                    '1440': [2560, 1440],
                    '1080': [1920, 1080],
                    '720': [1280, 720],
                    '1920v': [1080, 1920],
                  }[v]!;
                  state.updateExport({'width': sizes[0], 'height': sizes[1]});
                },
              ),
            ),
            _Row(
              'Frame rate',
              _Menu<int>(
                value: [30, 60, 120, 144].contains(fps) ? fps : 60,
                items: const {30: '30 fps', 60: '60 fps', 120: '120 fps', 144: '144 fps'},
                onChanged: (v) => state.updateExport({'fps': v.toDouble()}),
              ),
            ),
            _Row(
              'Encoder',
              _Menu<String?>(
                value: e['encoder_override'] as String?,
                items: {
                  null: 'Automatic',
                  for (final enc in encoders) enc['ffmpeg_name'] as String: '${enc['ffmpeg_name']}${enc['hardware'] == true ? ' · GPU' : ' · CPU'}',
                },
                onChanged: (v) => state.updateExport({'encoder_override': v}),
              ),
            ),
            _Row(
              'Hardware decoding',
              Transform.scale(
                scale: 0.8,
                child: Switch(value: e['hw_decode'] != false, onChanged: (v) => state.updateExport({'hw_decode': v})),
              ),
            ),
          ]),
          const SizedBox(height: Space.lg),
          SectionTitle('Quality', trailing: Text('${e['quality'] ?? 80}', style: AppText.mono)),
          Slider(
            min: 0,
            max: 100,
            divisions: 20,
            value: ((e['quality'] as num?) ?? 80).toDouble(),
            onChanged: (v) => state.updateExport({'quality': v.round()}),
          ),
          Row(children: [
            Text('Smaller file', style: AppText.caption.copyWith(color: AppColors.textFaint)),
            const Spacer(),
            Text('Best quality', style: AppText.caption.copyWith(color: AppColors.textFaint)),
          ]),
        ]),
      ),
      const Divider(),
      const SizedBox(height: Space.md),
      Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${state.timelineDuration.toStringAsFixed(1)}s', style: AppText.headline.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
            Text('${state.timeline.length} clips', style: AppText.caption),
          ]),
        ),
        GlassButton(
          label: 'Export Montage',
          icon: Icons.ios_share_rounded,
          primary: true,
          large: true,
          onPressed: state.busy || state.timeline.isEmpty ? null : () => _export(context, state),
        ),
      ]),
    ]);
  }
}

/// Compact pop-up menu button showing the current choice.
class _Menu<T> extends StatelessWidget {
  const _Menu({required this.value, required this.items, required this.onChanged});
  final T value;
  final Map<T, String> items;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<T>(
      tooltip: '',
      initialValue: value,
      position: PopupMenuPosition.under,
      onSelected: onChanged,
      itemBuilder: (_) => [
        for (final e in items.entries)
          PopupMenuItem<T>(
            value: e.key,
            height: 34,
            child: Row(children: [
              SizedBox(width: 20, child: e.key == value ? const Icon(Icons.check_rounded, size: 15, color: AppColors.accent) : null),
              Text(e.value, style: AppText.callout),
            ]),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.xs),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 150),
            child: Text(items[value] ?? '$value', overflow: TextOverflow.ellipsis, style: AppText.callout.copyWith(color: AppColors.textMuted)),
          ),
          const SizedBox(width: 2),
          const Icon(Icons.unfold_more_rounded, size: 15, color: AppColors.textFaint),
        ]),
      ),
    );
  }
}
