import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/app_state.dart';
import '../app_scope.dart';
import '../glass.dart';
import '../theme.dart';

/// Edit a game preset: detection regions, thresholds, scoring, combos and
/// clip timing. Edits are saved as a patch on top of the shipped preset, so
/// preset updates (new game seasons, HUD changes) still arrive and your
/// tweaks are re-applied. Power users can edit the raw JSON.
Future<void> showPresetEditor(BuildContext context, String presetId) async {
  final state = AppScope.read(context);
  final preset = await state.engine.call('preset_get', {'id': presetId}) as Json;
  if (!context.mounted) return;
  await showDialog(context: context, builder: (_) => _PresetEditor(preset: preset));
}

class _PresetEditor extends StatefulWidget {
  const _PresetEditor({required this.preset});
  final Json preset;
  @override
  State<_PresetEditor> createState() => _PresetEditorState();
}

class _PresetEditorState extends State<_PresetEditor> {
  late Json _p = jsonDecode(jsonEncode(widget.preset)) as Json;
  String? _error;
  late final _raw = TextEditingController(text: const JsonEncoder.withIndent('  ').convert(_p));

  @override
  void dispose() {
    _raw.dispose();
    super.dispose();
  }

  Widget _slider(String label, num value, double min, double max, ValueChanged<double> onChanged, {int decimals = 3}) {
    return Row(children: [
      SizedBox(width: 120, child: Text(label, style: const TextStyle(fontSize: 12))),
      Expanded(child: Slider(min: min, max: max, value: value.toDouble().clamp(min, max), onChanged: (v) => setState(() => onChanged(v)))),
      SizedBox(width: 56, child: Text(value.toStringAsFixed(decimals), style: const TextStyle(fontSize: 12))),
    ]);
  }

  Widget _regionEditor(Json roi) => Wrap(spacing: 6, children: [
        for (final k in ['x', 'y', 'w', 'h'])
          SizedBox(
            width: 80,
            child: TextFormField(
              initialValue: (roi[k] as num).toStringAsFixed(3),
              decoration: InputDecoration(labelText: k),
              onChanged: (v) => roi[k] = double.tryParse(v) ?? roi[k],
            ),
          ),
      ]);

  Future<void> _save({required bool fromRaw}) async {
    final state = AppScope.read(context);
    try {
      final preset = fromRaw ? jsonDecode(_raw.text) as Json : _p;
      await state.engine.call('preset_validate', {'preset': preset});
      await state.engine.call('preset_save', {'preset': preset});
      await state.refreshPresets();
      if (mounted) Navigator.pop(context);
    } catch (e) {
      setState(() => _error = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final signals = (_p['signals'] as Json);
    final events = (_p['events'] as Json);
    final combos = (_p['combos'] as Json? ?? {});
    final clip = (_p['clip'] as Json);
    return Dialog(
      child: SizedBox(
        width: 760,
        height: 640,
        child: DefaultTabController(
          length: 4,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${_p['name']} preset  ·  v${_p['version']}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              Text(_p['game_compat'] as String? ?? '', style: const TextStyle(color: AppColors.textMuted, fontSize: 12)),
              const TabBar(tabs: [Tab(text: 'Events'), Tab(text: 'Regions'), Tab(text: 'Clips'), Tab(text: 'JSON')]),
              Expanded(
                child: TabBarView(children: [
                  ListView(children: [
                    for (final e in events.entries) ...[
                      SectionTitle((e.value as Json)['label'] as String),
                      _slider('Trigger above', ((e.value as Json)['trigger'] as Json)['rise_above'] as num, 0, 1,
                          (v) => ((e.value as Json)['trigger'] as Json)['rise_above'] = v),
                      _slider('Re-arm below', ((e.value as Json)['trigger'] as Json)['fall_below'] as num, 0, 1,
                          (v) => ((e.value as Json)['trigger'] as Json)['fall_below'] = v),
                      _slider('Points', (e.value as Json)['score'] as num, 0, 50, (v) => (e.value as Json)['score'] = v.roundToDouble(), decimals: 0),
                    ],
                    const SectionTitle('Multi-kill bonuses'),
                    for (final c in combos.entries)
                      _slider('${(c.value as Json)['label']} (${(c.value as Json)['count']} in ${(c.value as Json)['window_s']}s)',
                          (c.value as Json)['bonus'] as num, 0, 150, (v) => (c.value as Json)['bonus'] = v.roundToDouble(),
                          decimals: 0),
                  ]),
                  ListView(children: [
                    const Text('Regions are fractions of the frame (0–1, from the top-left). '
                        'Adjust them if your HUD scale or layout differs.', style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
                    for (final s in signals.entries)
                      if ((s.value as Json)['roi'] != null) ...[
                        const SizedBox(height: 10),
                        Text((s.value as Json)['label'] as String? ?? s.key),
                        _regionEditor((s.value as Json)['roi'] as Json),
                      ],
                  ]),
                  ListView(children: [
                    _slider('Before the play', clip['pre_roll_s'] as num, 0, 15, (v) => clip['pre_roll_s'] = v, decimals: 1),
                    _slider('After the play', clip['post_roll_s'] as num, 0, 15, (v) => clip['post_roll_s'] = v, decimals: 1),
                    _slider('Merge gap', clip['merge_gap_s'] as num, 0, 15, (v) => clip['merge_gap_s'] = v, decimals: 1),
                    _slider('Longest clip', clip['max_clip_s'] as num, 5, 120, (v) => clip['max_clip_s'] = v, decimals: 0),
                  ]),
                  TextField(
                    controller: _raw,
                    maxLines: null,
                    expands: true,
                    style: const TextStyle(fontFamily: 'Consolas', fontSize: 12),
                  ),
                ]),
              ),
              if (_error != null) Text(_error!, style: const TextStyle(color: Colors.redAccent)),
              Row(children: [
                TextButton(
                  onPressed: () async {
                    final state = AppScope.read(context);
                    await state.engine.call('preset_reset', {'id': _p['id']});
                    final base = await state.engine.call('preset_get', {'id': _p['id']}) as Json;
                    setState(() {
                      _p = base;
                      _raw.text = const JsonEncoder.withIndent('  ').convert(base);
                    });
                  },
                  child: const Text('Reset to default'),
                ),
                const Spacer(),
                TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
                const SizedBox(width: 8),
                Builder(
                  builder: (ctx) => GlassButton(
                    label: 'Save',
                    primary: true,
                    onPressed: () => _save(fromRaw: DefaultTabController.of(ctx).index == 3),
                  ),
                ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}
