import 'package:flutter/material.dart';

import '../app_scope.dart';
import '../file_dialogs.dart';
import '../glass.dart';
import '../theme.dart';

Future<void> showSettingsDialog(BuildContext context) =>
    showDialog(context: context, builder: (_) => const _SettingsDialog());

class _SettingsDialog extends StatefulWidget {
  const _SettingsDialog();
  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
  late final state = AppScope.read(context);
  late final _ffmpeg = TextEditingController(text: state.settings.ffmpegPath ?? '');
  late final _ffprobe = TextEditingController(text: state.settings.ffprobePath ?? '');

  @override
  void dispose() {
    _ffmpeg.dispose();
    _ffprobe.dispose();
    super.dispose();
  }

  Future<void> _browse(TextEditingController c) async {
    final path = await FileDialogs.pickAny('Locate executable');
    if (path != null) setState(() => c.text = path);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Settings'),
      content: SizedBox(
        width: 480,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SectionTitle('Updates'),
          ListenableBuilder(
            listenable: state,
            builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Update automatically', style: AppText.callout.copyWith(fontWeight: FontWeight.w500)),
                subtitle: Text('Presets install instantly and engine updates apply on next launch.', style: AppText.footnote),
                value: state.settings.autoUpdate,
                onChanged: (v) {
                  state.settings.autoUpdate = v;
                  state.saveSettings();
                  setState(() {});
                },
              ),
              Row(children: [
                Expanded(
                  child: Text(
                    state.checkingUpdates
                        ? 'Checking…'
                        : state.lastUpdateCheck == null
                            ? 'Not checked yet'
                            : 'Last checked ${TimeOfDay.fromDateTime(state.lastUpdateCheck!).format(context)}',
                    style: AppText.footnote,
                  ),
                ),
                TextButton.icon(
                  onPressed: state.checkingUpdates ? null : () => state.checkForUpdates(userInitiated: true),
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: const Text('Check Now'),
                ),
              ]),
            ]),
          ),
          const SizedBox(height: Space.lg),
          const SectionTitle('Assistant'),
          Row(children: [
            Expanded(child: Text('Sign out of the AI provider on this device.', style: AppText.callout)),
            GlassButton(label: 'Sign Out', kind: ButtonKind.plain, onPressed: () => state.ai.signOut()),
          ]),
          const SizedBox(height: Space.md),
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: EdgeInsets.zero,
              title: Text('ADVANCED', style: AppText.label),
              iconColor: AppColors.textMuted,
              collapsedIconColor: AppColors.textMuted,
              children: [
                Text('FFmpeg is included with the app. Only set these to use a different build.', style: AppText.footnote),
                const SizedBox(height: Space.sm),
                Row(children: [
                  Expanded(child: TextField(controller: _ffmpeg, decoration: const InputDecoration(labelText: 'ffmpeg path'))),
                  ToolbarButton(icon: Icons.folder_open_rounded, tooltip: 'Browse', onPressed: () => _browse(_ffmpeg)),
                ]),
                const SizedBox(height: Space.sm),
                Row(children: [
                  Expanded(child: TextField(controller: _ffprobe, decoration: const InputDecoration(labelText: 'ffprobe path'))),
                  ToolbarButton(icon: Icons.folder_open_rounded, tooltip: 'Browse', onPressed: () => _browse(_ffprobe)),
                ]),
              ],
            ),
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        GlassButton(
          label: 'Save',
          primary: true,
          onPressed: () async {
            state.settings.ffmpegPath = _ffmpeg.text.trim().isEmpty ? null : _ffmpeg.text.trim();
            state.settings.ffprobePath = _ffprobe.text.trim().isEmpty ? null : _ffprobe.text.trim();
            await state.saveSettings(reconfigure: true);
            if (context.mounted) Navigator.pop(context);
          },
        ),
      ],
    );
  }
}
