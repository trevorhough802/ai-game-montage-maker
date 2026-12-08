import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_acrylic/flutter_acrylic.dart' as acrylic;
import 'package:media_kit/media_kit.dart';

import 'core/app_state.dart';
import 'ui/app_scope.dart';
import 'ui/background.dart';
import 'ui/editor_screen.dart';
import 'ui/home_screen.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // libmpv-based player with hardware decoding (D3D11/NVDEC on Windows,
  // MediaCodec on Android).
  MediaKit.ensureInitialized();

  var translucentWindow = false;
  if (!kIsWeb && (Platform.isWindows || Platform.isMacOS)) {
    try {
      await acrylic.Window.initialize();
      await acrylic.Window.setEffect(
        effect: Platform.isWindows ? acrylic.WindowEffect.mica : acrylic.WindowEffect.underWindowBackground,
        dark: true,
      );
      translucentWindow = true;
    } catch (_) {
      // Older Windows builds without Mica: fall back to the painted background.
    }
  }

  final state = AppState();
  runApp(MontageApp(state: state, translucentWindow: translucentWindow));
  await state.init();
}

class MontageApp extends StatelessWidget {
  const MontageApp({super.key, required this.state, this.translucentWindow = false});
  final AppState state;
  final bool translucentWindow;

  @override
  Widget build(BuildContext context) {
    return AppScope(
      state: state,
      child: MaterialApp(
        title: 'Montage Maker',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        home: AuroraBackground(
          transparentWindow: translucentWindow,
          child: ListenableBuilder(
            listenable: state,
            builder: (context, _) {
              if (!state.ready) return const Center(child: CircularProgressIndicator());
              return AnimatedSwitcher(
                duration: const Duration(milliseconds: 250),
                child: state.project == null ? const HomeScreen() : const EditorScreen(),
              );
            },
          ),
        ),
      ),
    );
  }
}
