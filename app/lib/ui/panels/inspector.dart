import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/app_state.dart';
import '../app_scope.dart';
import '../file_dialogs.dart';
import '../glass.dart';
import '../theme.dart';
import 'ai_panel.dart';

/// Right-hand inspector: clip, blur, export and AI tabs.
class Inspector extends StatelessWidget {
  const Inspector({super.key, this.initialTab = 0});
  final int initialTab;

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 4,
      initialIndex: initialTab,
      child: Column(children: [
        const TabBar(
          dividerColor: Colors.transparent,
          labelPadding: EdgeInsets.zero,
          tabs: [
            Tab(icon: Icon(Icons.content_cut, size: 18), text: 'Clip'),
            Tab(icon: Icon(Icons.blur_on, size: 18), text: 'Blur'),
            Tab(icon: Icon(Icons.ios_share, size: 18), text: 'Export'),
            Tab(icon: Icon(Icons.auto_awesome, size: 18), text: 'AI'),
          ],
        ),
        const SizedBox(height: 8),
        const Expanded(child: TabBarView(children: [ClipPanel(), BlurPanel(), ExportPanel(), AiPanel()])),
      ]),
    );
  }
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
      return const Center(child: Text('Select a clip.', style: TextStyle(color: AppColors.textMuted)));
    }
    final id = clip['id'] as String;
    final speed = ((clip['speed'] as num?) ?? 1).toDouble();
    return ListView(padding: const EdgeInsets.only(top: 6), children: [
      TextFormField(
        key: ValueKey('title-$id'),
        initialValue: clip['title'] as String? ?? '',
        decoration: const InputDecoration(labelText: 'Title'),
        onFieldSubmitted: (v) => state.updateClip(id, {'title': v}),
      ),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(child: _NumField(label: 'In', value: (clip['in_s'] as num).toDouble(), onSubmit: (v) => state.updateClip(id, {'in_s': v}))),
        const SizedBox(width: 8),
        Expanded(child: _NumField(label: 'Out', value: (clip['out_s'] as num).toDouble(), onSubmit: (v) => state.updateClip(id, {'out_s': v}))),
      ]),
      const SizedBox(height: 4),
      Wrap(spacing: 6, children: [
        for (final d in [-1.0, -0.5, 0.5, 1.0])
          ActionChip(
            label: Text('In ${d > 0 ? '+' : ''}$d'),
            onPressed: () => state.updateClip(id, {'in_s': ((clip['in_s'] as num) + d).clamp(0, (clip['out_s'] as num) - 0.1)}),
          ),
        for (final d in [-1.0, 1.0])
          ActionChip(
            label: Text('Out ${d > 0 ? '+' : ''}$d'),
            onPressed: () => state.updateClip(id, {'out_s': (clip['out_s'] as num) + d}),
          ),
      ]),
      const SizedBox(height: 14),
      const SectionTitle('Speed'),
      SegmentedButton<double>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: 0.25, label: Text('0.25x')),
          ButtonSegment(value: 0.5, label: Text('0.5x')),
          ButtonSegment(value: 1.0, label: Text('1x')),
          ButtonSegment(value: 1.5, label: Text('1.5x')),
          ButtonSegment(value: 2.0, label: Text('2x')),
        ],
        selected: {speed},
        emptySelectionAllowed: true,
        onSelectionChanged: (s) => s.isEmpty ? null : state.updateClip(id, {'speed': s.first}),
      ),
      const SizedBox(height: 14),
      Text('Score ${((clip['score'] as num?) ?? 0).toStringAsFixed(0)} · moments ${(clip['moment_ids'] as List?)?.join(', ') ?? '-'}',
          style: const TextStyle(color: AppColors.textMuted, fontSize: 12)),
      const SizedBox(height: 12),
      Row(children: [
        GlassButton(label: 'Remove clip', icon: Icons.delete_outline, onPressed: () => state.removeClip(id)),
      ]),
    ]);
  }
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
    return ListView(children: [
      const Text('Draw a region on the preview (B), or blur a common HUD area such as the kill feed.',
          style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
      const SizedBox(height: 8),
      GlassButton(label: 'Blur common area…', icon: Icons.auto_fix_high, onPressed: () => _suggestions(context, state)),
      const SizedBox(height: 12),
      for (final b in blurs)
        ListTile(
          dense: true,
          selected: b['id'] == state.selectedBlurId,
          leading: Checkbox(value: b['enabled'] != false, onChanged: (v) => state.updateBlur(b['id'] as String, {'enabled': v})),
          title: Text((b['label'] as String?)?.isNotEmpty == true ? b['label'] as String : b['id'] as String),
          subtitle: Text('${b['media_id']} · ${(b['start_s'] as num).toStringAsFixed(1)}–${(b['end_s'] as num) > 1e9 ? 'end' : (b['end_s'] as num).toStringAsFixed(1)}s'),
          onTap: () => state.selectBlur(b['id'] as String),
          trailing: IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () => state.removeBlur(b['id'] as String)),
        ),
      if (sel != null) ...[
        const Divider(),
        const SectionTitle('Selected region'),
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: 'gaussian', label: Text('Blur')),
            ButtonSegment(value: 'pixelate', label: Text('Pixelate')),
            ButtonSegment(value: 'redact', label: Text('Black box')),
          ],
          selected: {sel['style'] as String? ?? 'gaussian'},
          onSelectionChanged: (s) => state.updateBlur(sel['id'] as String, {'style': s.first}),
        ),
        const SizedBox(height: 8),
        Text('Strength ${sel['strength']}'),
        Slider(
          min: 1,
          max: 100,
          value: ((sel['strength'] as num?) ?? 40).toDouble(),
          onChanged: (v) => state.updateBlur(sel['id'] as String, {'strength': v.round()}),
        ),
      ],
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
    return ListView(children: [
      const SectionTitle('Format'),
      SegmentedButton<String>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: 'h264', label: Text('H.264')),
          ButtonSegment(value: 'hevc', label: Text('HEVC')),
          ButtonSegment(value: 'av1', label: Text('AV1')),
        ],
        selected: {e['codec'] as String? ?? 'h264'},
        onSelectionChanged: (s) => state.updateExport({'codec': s.first, 'encoder_override': null}),
      ),
      const SizedBox(height: 12),
      DropdownButtonFormField<String>(
        initialValue: res,
        decoration: const InputDecoration(labelText: 'Resolution'),
        items: const [
          DropdownMenuItem(value: 'source', child: Text('Same as recording')),
          DropdownMenuItem(value: '2160', child: Text('4K (3840×2160)')),
          DropdownMenuItem(value: '1440', child: Text('1440p')),
          DropdownMenuItem(value: '1080', child: Text('1080p')),
          DropdownMenuItem(value: '720', child: Text('720p')),
          DropdownMenuItem(value: '1920v', child: Text('Vertical 1080×1920 (Shorts/TikTok)')),
        ],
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
      const SizedBox(height: 12),
      DropdownButtonFormField<int>(
        initialValue: [30, 60, 120, 144].contains(fps) ? fps : 60,
        decoration: const InputDecoration(labelText: 'Frame rate'),
        items: const [30, 60, 120, 144].map((f) => DropdownMenuItem(value: f, child: Text('$f fps'))).toList(),
        onChanged: (v) => state.updateExport({'fps': v?.toDouble()}),
      ),
      const SizedBox(height: 12),
      Text('Quality ${e['quality'] ?? 80}'),
      Slider(
        min: 0,
        max: 100,
        divisions: 20,
        value: ((e['quality'] as num?) ?? 80).toDouble(),
        onChanged: (v) => state.updateExport({'quality': v.round()}),
      ),
      const SectionTitle('Encoder'),
      DropdownButtonFormField<String?>(
        initialValue: e['encoder_override'] as String?,
        decoration: const InputDecoration(labelText: 'Encoder (auto picks the fastest)'),
        items: [
          const DropdownMenuItem<String?>(value: null, child: Text('Automatic')),
          for (final enc in encoders)
            DropdownMenuItem<String?>(
              value: enc['ffmpeg_name'] as String,
              child: Text('${enc['ffmpeg_name']}${enc['hardware'] == true ? '  (GPU)' : '  (CPU)'}'),
            ),
        ],
        onChanged: (v) => state.updateExport({'encoder_override': v}),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Hardware decoding'),
        value: e['hw_decode'] != false,
        onChanged: (v) => state.updateExport({'hw_decode': v}),
      ),
      const SizedBox(height: 12),
      Text('Montage length ${state.timelineDuration.toStringAsFixed(1)}s · ${state.timeline.length} clips',
          style: const TextStyle(color: AppColors.textMuted)),
      const SizedBox(height: 12),
      GlassButton(
        label: 'Export montage',
        icon: Icons.rocket_launch,
        primary: true,
        onPressed: state.busy || state.timeline.isEmpty ? null : () => _export(context, state),
      ),
    ]);
  }
}
