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
        width: 520,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          const SectionTitle('FFmpeg'),
          const Text('Leave blank to use the FFmpeg bundled with the app or on your PATH. '
              'For NVIDIA NVENC on Windows use a build with NVENC enabled (the gyan.dev or BtbN full builds).',
              style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: TextField(controller: _ffmpeg, decoration: const InputDecoration(labelText: 'ffmpeg'))),
            IconButton(icon: const Icon(Icons.folder_open), onPressed: () => _browse(_ffmpeg)),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: TextField(controller: _ffprobe, decoration: const InputDecoration(labelText: 'ffprobe'))),
            IconButton(icon: const Icon(Icons.folder_open), onPressed: () => _browse(_ffprobe)),
          ]),
          const SizedBox(height: 16),
          const SectionTitle('AI provider'),
          Row(children: [
            const Expanded(child: Text('Sign out of the AI provider on this device.')),
            TextButton(onPressed: () => state.ai.signOut(), child: const Text('Sign out')),
          ]),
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
