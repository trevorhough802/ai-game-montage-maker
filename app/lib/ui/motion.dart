import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Shared motion values so the whole app moves the same way: quick, soft
/// deceleration, a gentle spring for things that appear.
class Motion {
  static const fast = Duration(milliseconds: 120);
  static const medium = Duration(milliseconds: 240);
  static const slow = Duration(milliseconds: 380);
  static const curve = Curves.easeOutCubic;
  static const emphasized = Cubic(0.2, 0.0, 0.0, 1.0);
  static const spring = Cubic(0.34, 1.36, 0.64, 1.0); // slight overshoot
}

/// Hover and press feedback for any tappable surface: a soft highlight on
/// hover and a small, quick sink on press. No color glows.
class Hoverable extends StatefulWidget {
  const Hoverable({
    super.key,
    required this.child,
    this.onTap,
    this.onDoubleTap,
    this.pressScale = 0.97,
    this.radius = 12,
    this.highlight = true,
    this.cursor = SystemMouseCursors.click,
    // Kept for call sites that still pass them.
    double? hoverScale,
    Color? glow,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onDoubleTap;
  final double pressScale;
  final double radius;
  final bool highlight;
  final MouseCursor cursor;

  @override
  State<Hoverable> createState() => _HoverableState();
}

class _HoverableState extends State<Hoverable> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return MouseRegion(
      cursor: enabled ? widget.cursor : MouseCursor.defer,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() {
        _hover = false;
        _down = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setState(() => _down = true) : null,
        onTapCancel: enabled ? () => setState(() => _down = false) : null,
        onDoubleTap: widget.onDoubleTap,
        onTapUp: enabled
            ? (_) {
                setState(() => _down = false);
                HapticFeedback.selectionClick();
                widget.onTap!();
              }
            : null,
        child: AnimatedScale(
          scale: enabled && _down ? widget.pressScale : 1.0,
          duration: _down ? Motion.fast : Motion.medium,
          curve: _down ? Curves.easeOut : Motion.spring,
          child: Stack(children: [
            widget.child,
            if (widget.highlight)
              Positioned.fill(
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    opacity: enabled && (_hover || _down) ? 1 : 0,
                    duration: Motion.fast,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: Colors.white.withValues(alpha: _down ? 0.08 : 0.05),
                        shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(widget.radius)),
                      ),
                    ),
                  ),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

/// Cross-fade with a slight zoom, used between home and editor.
Widget fadeScaleTransition(Widget child, Animation<double> animation) {
  final curved = CurvedAnimation(parent: animation, curve: Motion.emphasized);
  return FadeTransition(
    opacity: curved,
    child: ScaleTransition(scale: Tween(begin: 0.985, end: 1.0).animate(curved), child: child),
  );
}
