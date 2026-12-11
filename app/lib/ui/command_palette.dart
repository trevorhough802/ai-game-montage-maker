import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'glass.dart';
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
    barrierColor: Colors.black38,
    transitionDuration: const Duration(milliseconds: 180),
    transitionBuilder: (_, a, _, child) => FadeTransition(
      opacity: a,
      child: SlideTransition(
        position: Tween(begin: const Offset(0, -0.03), end: Offset.zero).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)),
        child: child,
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
      alignment: const Alignment(0, -0.55),
      child: SizedBox(
        width: 560,
        child: Material(
          color: Colors.transparent,
          child: GlassPanel(
            blur: 40,
            padding: const EdgeInsets.all(10),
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
                child: TextField(
                  controller: _query,
                  autofocus: true,
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Type a command…'),
                  onChanged: (_) => setState(() => _index = 0),
                  onSubmitted: (_) {
                    if (items.isNotEmpty) _run(items[_index]);
                  },
                ),
              ),
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 360),
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: items.length,
                  itemBuilder: (_, i) {
                    final a = items[i];
                    final sel = i == _index;
                    return AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        color: sel ? AppColors.accent.withValues(alpha: 0.28) : Colors.transparent,
                      ),
                      child: ListTile(
                        dense: true,
                        leading: Icon(a.icon, size: 18),
                        title: Text(a.label),
                        trailing: a.shortcut == null
                            ? null
                            : Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(color: AppColors.glassBorder),
                                ),
                                child: Text(a.shortcut!, style: const TextStyle(fontSize: 11, color: AppColors.textMuted)),
                              ),
                        onTap: () => _run(a),
                        onFocusChange: (_) {},
                      ),
                    );
                  },
                ),
              ),
              if (items.isEmpty)
                const Padding(padding: EdgeInsets.all(12), child: Text('No matching command', style: TextStyle(color: AppColors.textMuted))),
            ]),
          ),
        ),
      ),
    );
  }
}
