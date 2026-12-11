import 'dart:async';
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
import 'ui/motion.dart';
import 'ui/theme.dart';

Future<void> main(List<String> args) async {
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
  // Opening a .gmmproj from the file manager passes it as an argument.
  final projectArg = args.where((a) => a.toLowerCase().endsWith('.gmmproj')).firstOrNull;
  if (projectArg != null && state.engineOk) {
    try {
      await state.openProject(projectArg);
    } catch (_) {}
  }
}

class MontageApp extends StatefulWidget {
  const MontageApp({super.key, required this.state, this.translucentWindow = false});
  final AppState state;
  final bool translucentWindow;

  @override
  State<MontageApp> createState() => _MontageAppState();
}

class _MontageAppState extends State<MontageApp> {
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  StreamSubscription<String>? _notices;

  AppState get state => widget.state;
  bool get translucentWindow => widget.translucentWindow;

  @override
  void initState() {
    super.initState();
    // Notices from anywhere in the app become floating glass toasts.
    _notices = state.notices.stream.listen((text) {
      _messenger.currentState?.showSnackBar(SnackBar(
        content: Text(text),
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xE6181B2B),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        width: 520,
        duration: const Duration(seconds: 4),
      ));
    });
  }

  @override
  void dispose() {
    _notices?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppScope(
      state: state,
      child: MaterialApp(
        scaffoldMessengerKey: _messenger,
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
                duration: Motion.slow,
                transitionBuilder: fadeScaleTransition,
                child: state.project == null ? const HomeScreen() : const EditorScreen(),
              );
            },
          ),
        ),
      ),
    );
  }
}
