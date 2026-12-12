import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'glass.dart';
import 'motion.dart';
import 'theme.dart';

class PaletteAction {
  const PaletteAction(this.label, this.icon, this.run, {this.shortcut, this.keywords = ''});
  final String label;
  final IconData icon;
  final VoidCallback run;
  final String? shortcut;
  final String keywords;
}

/// Ctrl+K command palette: type to filter, arrows to move, Enter to run.
/// Anything the app can do is a keystroke away for power users.
Future<void> showCommandPalette(BuildContext context, List<PaletteAction> actions) {
  return showGeneralDialog(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: Colors.black.withValues(alpha: 0.4),
    transitionDuration: const Duration(milliseconds: 220),
    transitionBuilder: (_, a, _, child) => FadeTransition(
      opacity: a,
      child: SlideTransition(
        position: Tween(begin: const Offset(0, -0.02), end: Offset.zero).animate(CurvedAnimation(parent: a, curve: Motion.emphasized)),
        child: ScaleTransition(scale: Tween(begin: 0.97, end: 1.0).animate(CurvedAnimation(parent: a, curve: Motion.emphasized)), child: child),
      ),
    ),
    pageBuilder: (ctx, _, _) => _Palette(actions: actions),
  );
}

class _Palette extends StatefulWidget {
  const _Palette({required this.actions});
  final List<PaletteAction> actions;
  @override
  State<_Palette> createState() => _PaletteState();
}

class _PaletteState extends State<_Palette> {
  final _query = TextEditingController();
  int _index = 0;

  List<PaletteAction> get _filtered {
    final q = _query.text.toLowerCase().trim();
    if (q.isEmpty) return widget.actions;
    final words = q.split(RegExp(r'\s+'));
    return widget.actions.where((a) {
      final hay = '${a.label} ${a.keywords}'.toLowerCase();
      return words.every(hay.contains);
    }).toList();
  }

  void _run(PaletteAction a) {
    Navigator.pop(context);
    a.run();
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = _filtered;
    _index = _index.clamp(0, items.isEmpty ? 0 : items.length - 1);
    return Align(
      alignment: const Alignment(0, -0.5),
      child: SizedBox(
        width: 600,
        child: Material(
          color: Colors.transparent,
          child: GlassPanel(
            material: GlassMaterial.thick,
            padding: EdgeInsets.zero,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Focus(
                onKeyEvent: (_, e) {
                  if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
                  if (e.logicalKey == LogicalKeyboardKey.arrowDown) {
                    setState(() => _index++);
                    return KeyEventResult.handled;
                  }
                  if (e.logicalKey == LogicalKeyboardKey.arrowUp) {
                    setState(() => _index = (_index - 1).clamp(0, 999));
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.sm),
                  child: TextField(
                    controller: _query,
                    autofocus: true,
                    style: AppText.title2.copyWith(fontWeight: FontWeight.w400),
                    cursorColor: AppColors.accent,
                    decoration: InputDecoration(
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      prefixIcon: const Padding(
                        padding: EdgeInsets.only(right: Space.md),
                        child: Icon(Icons.search_rounded, size: 22, color: AppColors.textMuted),
                      ),
                      prefixIconConstraints: const BoxConstraints(),
                      hintText: 'Search actions',
                      hintStyle: AppText.title2.copyWith(fontWeight: FontWeight.w400, color: AppColors.textFaint),
                    ),
                    onChanged: (_) => setState(() => _index = 0),
                    onSubmitted: (_) {
                      if (items.isNotEmpty) _run(items[_index]);
                    },
                  ),
                ),
              ),
              const Divider(),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 380),
                child: items.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.all(Space.xl),
                        child: EmptyState(icon: Icons.search_off_rounded, title: 'No matching actions', compact: true),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        padding: const EdgeInsets.all(Space.sm),
                        itemCount: items.length,
                        itemBuilder: (_, i) {
                          final a = items[i];
                          final sel = i == _index;
                          return MouseRegion(
                            onHover: (_) {
                              if (_index != i) setState(() => _index = i);
                            },
                            child: GestureDetector(
                              onTap: () => _run(a),
                              child: AnimatedContainer(
                                duration: Motion.fast,
                                padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: 7),
                                decoration: ShapeDecoration(
                                  shape: continuous(Radii.sm + 2),
                                  color: sel ? AppColors.accent.withValues(alpha: 0.22) : Colors.transparent,
                                ),
                                child: Row(children: [
                                  Container(
                                    width: 28,
                                    height: 28,
                                    decoration: ShapeDecoration(
                                      shape: continuous(Radii.sm),
                                      color: sel ? AppColors.accent : Colors.white.withValues(alpha: 0.07),
                                    ),
                                    child: Icon(a.icon, size: 15, color: sel ? Colors.white : AppColors.textMuted),
                                  ),
                                  const SizedBox(width: Space.md),
                                  Expanded(child: Text(a.label, style: AppText.callout.copyWith(fontWeight: FontWeight.w500))),
                                  if (a.shortcut != null) KeyCap(a.shortcut!.replaceAll('+', ' ')),
                                ]),
                              ),
                            ),
                          );
                        },
                      ),
              ),
              const Divider(),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.sm),
                child: Row(children: [
                  const KeyCap('↑ ↓'),
                  const SizedBox(width: 6),
                  Text('Navigate', style: AppText.caption),
                  const SizedBox(width: Space.lg),
                  const KeyCap('Enter'),
                  const SizedBox(width: 6),
                  Text('Run', style: AppText.caption),
                  const Spacer(),
                  const KeyCap('Esc'),
                  const SizedBox(width: 6),
                  Text('Close', style: AppText.caption),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
