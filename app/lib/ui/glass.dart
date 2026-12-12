import 'dart:ui';

import 'package:flutter/material.dart';

import 'motion.dart';
import 'theme.dart';

/// How dense a glass surface is. Thicker material blurs more and is more
/// opaque; use thin for overlays on video, thick for popovers and dialogs.
enum GlassMaterial { thin, regular, thick }

/// Frosted glass surface: saturated backdrop blur, a translucent fill, a
/// hairline edge that catches light at the top, and a soft layered shadow.
/// Corners are continuous (superellipse), not plain circular arcs.
class GlassPanel extends StatelessWidget {
  const GlassPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(Space.lg),
    this.radius = Radii.xl,
    this.material = GlassMaterial.regular,
    this.tint,
    this.shadow = true,
    // Older call sites pass these; the material now decides them.
    double? blur,
    double? opacity,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final GlassMaterial material;
  final Color? tint;
  final bool shadow;

  @override
  Widget build(BuildContext context) {
    final (sigma, top, bottom) = switch (material) {
      GlassMaterial.thin => (18.0, 0.07, 0.035),
      GlassMaterial.regular => (30.0, 0.085, 0.045),
      GlassMaterial.thick => (44.0, 0.12, 0.08),
    };
    final base = tint ?? Colors.white;
    final tintBoost = tint == null ? 1.0 : 1.6;
    final shape = RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(radius));
    final edge = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(radius),
      side: BorderSide(color: Colors.white.withValues(alpha: 0.10), width: 0.8),
    );

    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: shape,
        shadows: shadow
            ? const [
                BoxShadow(color: Color(0x33000000), blurRadius: 2, offset: Offset(0, 1)),
                BoxShadow(color: Color(0x40000000), blurRadius: 32, offset: Offset(0, 12), spreadRadius: -8),
              ]
            : null,
      ),
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(radius),
        child: BackdropFilter(
          filter: ImageFilter.compose(
            outer: const ColorFilter.matrix(_saturate),
            inner: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.mirror),
          ),
          child: DecoratedBox(
            decoration: ShapeDecoration(
              shape: edge,
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  base.withValues(alpha: top * tintBoost),
                  base.withValues(alpha: bottom * tintBoost),
                ],
              ),
            ),
            child: Stack(children: [
              // Light catching the top edge.
              Positioned(
                left: radius * 0.6,
                right: radius * 0.6,
                top: 0,
                height: 1,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(colors: [
                        Colors.white.withValues(alpha: 0),
                        Colors.white.withValues(alpha: 0.22),
                        Colors.white.withValues(alpha: 0),
                      ]),
                    ),
                  ),
                ),
              ),
              Padding(padding: padding, child: child),
            ]),
          ),
        ),
      ),
    );
  }

  // Saturation 1.4: keeps colors behind the glass vivid instead of muddy.
  static const _saturate = <double>[
    1.2565, -0.2140, -0.0425, 0, 0, //
    -0.0435, 1.0860, -0.0425, 0, 0, //
    -0.0435, -0.2140, 1.2575, 0, 0, //
    0, 0, 0, 1, 0,
  ];
}

enum ButtonKind { primary, secondary, plain, destructive }

/// The app's button. Primary is the one main action on a surface; secondary
/// is a quiet filled button; plain is text-only.
class GlassButton extends StatelessWidget {
  const GlassButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.primary = false,
    this.kind,
    this.tooltip,
    this.large = false,
    this.trailing,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool primary;
  final ButtonKind? kind;
  final String? tooltip;
  final bool large;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final k = kind ?? (primary ? ButtonKind.primary : ButtonKind.secondary);
    final enabled = onPressed != null;
    final r = large ? Radii.md : Radii.sm + 2;
    final fg = switch (k) {
      ButtonKind.primary => Colors.white,
      ButtonKind.destructive => AppColors.red,
      ButtonKind.plain => AppColors.accent,
      ButtonKind.secondary => AppColors.text,
    };
    final Decoration deco = switch (k) {
      ButtonKind.primary => ShapeDecoration(
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(r),
            side: BorderSide(color: Colors.white.withValues(alpha: 0.18), width: 0.6),
          ),
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF7E98FF), AppColors.accentDeep],
          ),
          shadows: [
            BoxShadow(color: AppColors.accentDeep.withValues(alpha: 0.35), blurRadius: 12, offset: const Offset(0, 4), spreadRadius: -4),
          ],
        ),
      ButtonKind.secondary || ButtonKind.destructive => ShapeDecoration(
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(r),
            side: BorderSide(color: Colors.white.withValues(alpha: 0.08), width: 0.6),
          ),
          color: k == ButtonKind.destructive ? AppColors.red.withValues(alpha: 0.12) : Colors.white.withValues(alpha: 0.09),
        ),
      ButtonKind.plain => const BoxDecoration(),
    };
    final btn = AnimatedOpacity(
      duration: Motion.fast,
      opacity: enabled ? 1 : 0.4,
      child: Hoverable(
        onTap: onPressed,
        radius: r,
        child: DecoratedBox(
          decoration: deco,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: large ? 18 : 12, vertical: large ? 11 : 7),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (icon != null) ...[Icon(icon, size: large ? 18 : 15, color: fg), SizedBox(width: large ? 8 : 6)],
              Text(label,
                  style: TextStyle(
                      fontFamily: 'Inter',
                      fontWeight: FontWeight.w600,
                      fontSize: large ? 14 : 13,
                      letterSpacing: -0.1,
                      color: fg)),
              if (trailing != null) ...[const SizedBox(width: 8), trailing!],
            ]),
          ),
        ),
      ),
    );
    return tooltip == null ? btn : Tooltip(message: tooltip!, child: btn);
  }
}

/// Square icon button for toolbars.
class ToolbarButton extends StatelessWidget {
  const ToolbarButton({super.key, required this.icon, required this.tooltip, this.onPressed, this.selected = false, this.badge = false});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool selected;
  final bool badge;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: AnimatedOpacity(
        duration: Motion.fast,
        opacity: onPressed == null ? 0.35 : 1,
        child: Hoverable(
          onTap: onPressed,
          radius: Radii.sm + 2,
          pressScale: 0.92,
          child: AnimatedContainer(
            duration: Motion.medium,
            curve: Motion.curve,
            width: 34,
            height: 34,
            decoration: ShapeDecoration(
              shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(Radii.sm + 2)),
              color: selected ? AppColors.accent.withValues(alpha: 0.18) : Colors.transparent,
            ),
            child: Stack(alignment: Alignment.center, children: [
              Icon(icon, size: 18, color: selected ? AppColors.accent : AppColors.text),
              if (badge)
                Positioned(
                  right: 7,
                  top: 7,
                  child: Container(
                    width: 6,
                    height: 6,
                    decoration: const BoxDecoration(color: AppColors.gold, shape: BoxShape.circle),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Thin vertical rule between toolbar groups.
class ToolbarDivider extends StatelessWidget {
  const ToolbarDivider({super.key});
  @override
  Widget build(BuildContext context) => Container(
        width: 1,
        height: 18,
        margin: const EdgeInsets.symmetric(horizontal: Space.sm),
        color: AppColors.separator,
      );
}

/// Segmented control with a thumb that slides between options.
class SegmentedPills<T> extends StatelessWidget {
  const SegmentedPills({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.icons,
    this.expand = true,
  });

  final Map<T, String> options;
  final Map<T, IconData>? icons;
  final T? value;
  final ValueChanged<T> onChanged;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final keys = options.keys.toList();
    final idx = keys.indexOf(value as T);
    return Container(
      height: icons == null ? 32 : 52,
      padding: const EdgeInsets.all(2),
      decoration: ShapeDecoration(
        color: Colors.black.withValues(alpha: 0.25),
        shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(Radii.sm + 2)),
      ),
      child: LayoutBuilder(builder: (context, c) {
        final w = c.maxWidth / keys.length;
        return Stack(children: [
          if (idx >= 0)
            AnimatedPositioned(
              duration: Motion.slow,
              curve: Motion.spring,
              left: idx * w,
              top: 0,
              bottom: 0,
              width: w,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: Colors.white.withValues(alpha: 0.14),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(Radii.sm),
                    side: BorderSide(color: Colors.white.withValues(alpha: 0.08), width: 0.5),
                  ),
                  shadows: const [BoxShadow(color: Color(0x40000000), blurRadius: 6, offset: Offset(0, 2))],
                ),
              ),
            ),
          Row(children: [
            for (final (i, k) in keys.indexed)
              Expanded(
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onChanged(k),
                    child: AnimatedDefaultTextStyle(
                      duration: Motion.medium,
                      style: TextStyle(
                        fontFamily: 'Inter',
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -0.05,
                        color: i == idx ? AppColors.text : AppColors.textMuted,
                      ),
                      child: Center(
                        child: icons == null
                            ? Text(options[k]!, maxLines: 1, overflow: TextOverflow.fade, softWrap: false)
                            : Column(mainAxisSize: MainAxisSize.min, children: [
                                Icon(icons![k], size: 17, color: i == idx ? AppColors.text : AppColors.textMuted),
                                const SizedBox(height: 3),
                                Text(options[k]!),
                              ]),
                      ),
                    ),
                  ),
                ),
              ),
          ]),
        ]);
      }),
    );
  }
}

/// Small caps heading above a group of controls.
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: Space.sm, top: Space.xs),
        child: Row(children: [
          Text(text.toUpperCase(), style: AppText.label),
          const Spacer(),
          ?trailing,
        ]),
      );
}

/// Header at the top of a panel: title, optional count, optional actions.
class PanelHeader extends StatelessWidget {
  const PanelHeader({super.key, required this.title, this.count, this.actions = const []});
  final String title;
  final int? count;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 34,
        child: Row(children: [
          Text(title, style: AppText.headline),
          if (count != null) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
              decoration: ShapeDecoration(color: AppColors.fill, shape: continuous(Radii.pill)),
              child: Text('$count', style: AppText.caption),
            ),
          ],
          const Spacer(),
          ...actions,
        ]),
      );
}

/// A calm, centered placeholder for empty areas: icon in a soft tile, a
/// short title, one line of guidance, and an optional action.
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, this.message, this.action, this.compact = false});
  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Space.lg),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (!compact) ...[
            Container(
              width: 52,
              height: 52,
              decoration: ShapeDecoration(
                shape: continuous(Radii.lg),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Colors.white.withValues(alpha: 0.10), Colors.white.withValues(alpha: 0.03)],
                ),
              ),
              child: Icon(icon, size: 24, color: AppColors.textMuted),
            ),
            const SizedBox(height: Space.md),
          ],
          Text(title, style: AppText.headline, textAlign: TextAlign.center),
          if (message != null) ...[
            const SizedBox(height: Space.xs),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 280),
              child: Text(message!, style: AppText.footnote, textAlign: TextAlign.center),
            ),
          ],
          if (action != null) ...[const SizedBox(height: Space.md), action!],
        ]),
      ),
    );
  }
}

/// Keyboard shortcut hint, e.g. KeyCap('Ctrl K').
class KeyCap extends StatelessWidget {
  const KeyCap(this.keys, {super.key});
  final String keys;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: ShapeDecoration(
          color: Colors.white.withValues(alpha: 0.06),
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(5),
            side: BorderSide(color: Colors.white.withValues(alpha: 0.10), width: 0.5),
          ),
        ),
        child: Text(keys, style: AppText.caption.copyWith(fontSize: 10.5, color: AppColors.textMuted)),
      );
}

/// Inline notice: tinted icon, message, optional action and close.
class NoticeBar extends StatelessWidget {
  const NoticeBar({super.key, required this.icon, required this.color, required this.message, this.action, this.onClose});
  final IconData icon;
  final Color color;
  final String message;
  final Widget? action;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    return GlassPanel(
      padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
      radius: Radii.lg,
      tint: color,
      child: Row(children: [
        Container(
          width: 26,
          height: 26,
          decoration: ShapeDecoration(color: color.withValues(alpha: 0.18), shape: continuous(Radii.sm)),
          child: Icon(icon, size: 15, color: color),
        ),
        const SizedBox(width: Space.md),
        Expanded(child: Text(message, style: AppText.callout)),
        if (action != null) ...[const SizedBox(width: Space.sm), action!],
        if (onClose != null) ToolbarButton(icon: Icons.close_rounded, tooltip: 'Dismiss', onPressed: onClose),
      ]),
    );
  }
}
