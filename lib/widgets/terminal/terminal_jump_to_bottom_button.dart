import 'package:flutter/material.dart';

/// Small round button shown at the terminal's bottom-right while Paused. Tapping
/// it resumes Following and snaps the view to the newest output. When
/// [hasNewOutput] is true it carries a subtle accent dot to signal that fresh
/// output arrived while the reader was scrolled up.
class TerminalJumpToBottomButton extends StatelessWidget {
  const TerminalJumpToBottomButton({
    required this.onPressed,
    this.hasNewOutput = false,
    super.key,
  });

  final VoidCallback onPressed;
  final bool hasNewOutput;

  static const double _size = 36;
  static const Color _fillColor = Color(0xF20F1620);
  static const Color _borderColor = Color(0xFF2C3947);
  static const Color _iconColor = Color(0xFFE6EDF3);
  static const Color _badgeColor = Color(0xFF2F81F7);

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: _size,
      height: _size,
      child: Material(
        color: Colors.transparent,
        shape: const CircleBorder(),
        clipBehavior: Clip.none,
        child: InkWell(
          key: const ValueKey<String>('terminal-jump-to-bottom-button'),
          customBorder: const CircleBorder(),
          onTap: onPressed,
          child: Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              Container(
                width: _size,
                height: _size,
                decoration: BoxDecoration(
                  color: _fillColor,
                  shape: BoxShape.circle,
                  border: Border.all(color: _borderColor),
                ),
                child: const Icon(
                  Icons.keyboard_double_arrow_down,
                  size: 18,
                  color: _iconColor,
                ),
              ),
              if (hasNewOutput)
                Positioned(
                  right: 0,
                  top: 0,
                  child: Container(
                    key: const ValueKey<String>(
                      'terminal-jump-to-bottom-new-output-badge',
                    ),
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: _badgeColor,
                      shape: BoxShape.circle,
                      border: Border.all(color: _fillColor, width: 1.5),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
