import 'package:flutter/material.dart';

/// Chrome-only floating disc for the terminal's top overlay controls. It mirrors
/// the [TerminalJumpToBottomButton] look (a small semi-opaque dark disc with a
/// thin border) but owns no interaction: it wraps an arbitrary [child] — an
/// `IconButton` or a `PopupMenuButton` — that keeps its own key, tooltip and
/// `onPressed`. The disc is a touch smaller than the jump-to-bottom family so the
/// top controls read as roughly half the default 48px control footprint.
class TerminalFloatingControl extends StatelessWidget {
  const TerminalFloatingControl({required this.child, super.key});

  final Widget child;

  static const double size = 28;
  static const double iconSize = 16;
  static const Color fillColor = Color(0xF20F1620);
  static const Color borderColor = Color(0xFF2C3947);
  static const Color iconColor = Color(0xFFE6EDF3);

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: fillColor,
        shape: BoxShape.circle,
        border: Border.all(color: borderColor),
      ),
      child: child,
    );
  }
}

// Builds an IconButton shrunk to sit inside a [TerminalFloatingControl] disc. The
// caller supplies the key, tooltip, icon and onPressed (nullable for disabled) —
// this helper only applies the compact sizing and disc icon colour so the button
// keeps its full identity/affordance contract.
IconButton terminalFloatingIconButton({
  Key? key,
  required IconData icon,
  required String tooltip,
  required VoidCallback? onPressed,
}) {
  return IconButton(
    key: key,
    icon: Icon(icon),
    tooltip: tooltip,
    onPressed: onPressed,
    iconSize: TerminalFloatingControl.iconSize,
    color: TerminalFloatingControl.iconColor,
    padding: EdgeInsets.zero,
    visualDensity: VisualDensity.compact,
    constraints: const BoxConstraints.tightFor(
      width: TerminalFloatingControl.size,
      height: TerminalFloatingControl.size,
    ),
  );
}

/// Thin arranger that lays out adjacent floating controls in a row with small
/// gaps. It is intentionally dumb (no chrome of its own) so groups of discs can
/// be composed and moved around without duplicating spacing logic.
class TerminalFloatingControlBar extends StatelessWidget {
  const TerminalFloatingControlBar({
    required this.children,
    this.gap = 8,
    super.key,
  });

  final List<Widget> children;
  final double gap;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: gap,
      children: children,
    );
  }
}
