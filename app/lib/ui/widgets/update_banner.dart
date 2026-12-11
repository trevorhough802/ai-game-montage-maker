import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_scope.dart';
import '../glass.dart';
import '../theme.dart';
import 'progress.dart';

/// Shows background update downloads and, when a full app update is needed,
/// a banner with a download button.
class UpdateStrip extends StatelessWidget {
  const UpdateStrip({super.key});

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final dl = state.download;
    final app = state.appUpdate;
    return AnimatedSize(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (dl != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Align(alignment: Alignment.centerRight, child: DownloadPill(download: dl)),
          ).animate().fadeIn(duration: 200.ms),
        if (app != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: GlassPanel(
              tint: app.required ? AppColors.hot : AppColors.accent2,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              radius: 14,
              child: Row(children: [
                Icon(app.required ? Icons.system_update_alt : Icons.new_releases_outlined,
                    color: app.required ? AppColors.hot : AppColors.accent2),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(app.required
                      ? 'Montage Maker ${app.version} is required for the latest engine and presets.'
                      : 'Montage Maker ${app.version} is available with interface improvements.'),
                ),
                if (app.url != null)
                  GlassButton(
                    label: 'Download',
                    icon: Icons.download,
                    primary: app.required,
                    onPressed: () => launchUrl(Uri.parse(app.url!), mode: LaunchMode.externalApplication),
                  ),
              ]),
            ),
          ).animate().fadeIn(duration: 250.ms).slideY(begin: -0.2, end: 0, curve: Curves.easeOutCubic),
      ]),
    );
  }
}
