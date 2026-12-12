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
            padding: const EdgeInsets.only(top: Space.sm),
            child: Align(alignment: Alignment.centerRight, child: DownloadPill(download: dl)),
          ).animate().fadeIn(duration: 200.ms),
        if (app != null)
          Padding(
            padding: const EdgeInsets.only(top: Space.sm),
            child: NoticeBar(
              icon: app.required ? Icons.system_update_alt_rounded : Icons.auto_awesome_outlined,
              color: app.required ? AppColors.gold : AppColors.accent,
              message: app.required
                  ? 'Montage Maker ${app.version} is needed for the latest engine and presets.'
                  : 'Montage Maker ${app.version} is available.',
              action: app.url == null
                  ? null
                  : GlassButton(
                      label: app.required ? 'Update Now' : 'Update',
                      primary: true,
                      onPressed: () => launchUrl(Uri.parse(app.url!), mode: LaunchMode.externalApplication),
                    ),
            ),
          ).animate().fadeIn(duration: 250.ms).slideY(begin: -0.2, end: 0, curve: Curves.easeOutCubic),
      ]),
    );
  }
}
