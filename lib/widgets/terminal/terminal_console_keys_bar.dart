import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:telemux/models/quick_command.dart';

import 'direct_input_field.dart';

/// The two button rows of the terminal console (special keys + arrows/quick
/// commands). Sticky CTRL/ALT modifiers apply to the next key press and then
/// clear. The live direct-input field (Row 3) rides below Row 2 when live mode
/// is on.
class TerminalConsoleKeysBar extends StatefulWidget {
  const TerminalConsoleKeysBar({
    required this.onKeyPressed,
    required this.onSpecialKeyPressed,
    required this.onInputTap,
    required this.onDirectInputToggle,
    required this.directInputEnabled,
    required this.enabled,
    required this.quickCommands,
    required this.onQuickCommandFire,
    required this.onQuickCommandEdit,
    this.hapticFeedback = true,
    super.key,
  });

  /// Emits a plain literal for a `send-keys -l` path (used by the live field).
  final void Function(String literal) onKeyPressed;

  /// Emits a tmux key name (e.g. `Escape`, `Enter`, `M-Enter`, `C-b`).
  final void Function(String tmuxKeyName) onSpecialKeyPressed;

  /// Opens the staged compose sheet (available in both modes).
  final VoidCallback onInputTap;

  /// Flips the persisted live/staged input setting.
  final VoidCallback onDirectInputToggle;

  final bool directInputEnabled;

  /// Whether a target pane is present and connected; false disables the bar.
  final bool enabled;

  /// Exactly four quick-command slots in slot order (1..4).
  final List<QuickCommand> quickCommands;

  /// Fires a filled quick-command slot (sends its stored text to the pane).
  final void Function(QuickCommand command) onQuickCommandFire;

  /// Opens the editor for a quick-command slot (filled or empty).
  final void Function(QuickCommand command) onQuickCommandEdit;

  final bool hapticFeedback;

  @override
  State<TerminalConsoleKeysBar> createState() => _TerminalConsoleKeysBarState();
}

class _TerminalConsoleKeysBarState extends State<TerminalConsoleKeysBar> {
  bool _control = false;
  bool _alt = false;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Opacity(
          opacity: widget.enabled ? 1.0 : 0.4,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                _buildModifierKeysRow(scheme),
                const SizedBox(height: 6),
                _buildArrowKeysRow(scheme),
                if (widget.directInputEnabled) _buildDirectInputFieldSeam(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // Row 3: sticky CTRL/ALT held on the bar apply to the next live commit; the
  // field calls back to clear them once consumed.
  Widget _buildDirectInputFieldSeam() {
    return DirectInputField(
      onLiteral: widget.onKeyPressed,
      onSpecialKey: widget.onSpecialKeyPressed,
      control: _control,
      alt: _alt,
      onModifiersConsumed: _clearModifiers,
    );
  }

  // Row 1: Backspace and the single newline chord precede Return, while
  // CTRL/ALT remain sticky controls. The newline and Return keys are
  // deliberately one tap.
  Widget _buildModifierKeysRow(ColorScheme scheme) {
    return Row(
      key: const ValueKey<String>('keys-row-1'),
      children: <Widget>[
        Expanded(
          child: _ConsoleKeyCell(
            buttonKey: const ValueKey<String>('keys-mode'),
            label: 'MODE',
            icon: Icons.autorenew,
            accent: scheme.secondary,
            // Shift+Tab (tmux `BTab` -> ESC [ Z) cycles Claude Code modes.
            onPressed: () => _sendFixedSpecial('BTab'),
          ),
        ),
        Expanded(
          child: _ConsoleKeyCell(
            buttonKey: const ValueKey<String>('keys-prefix'),
            label: 'C-b',
            onPressed: _sendPrefixChord,
          ),
        ),
        Expanded(
          child: _ConsoleKeyCell(
            buttonKey: const ValueKey<String>('keys-esc'),
            label: 'ESC',
            onPressed: () => _sendSpecial('Escape'),
          ),
        ),
        Expanded(
          child: _ConsoleKeyCell(
            buttonKey: const ValueKey<String>('keys-tab'),
            label: 'TAB',
            onPressed: () => _sendSpecial('Tab'),
          ),
        ),
        Expanded(
          child: _ConsoleKeyCell(
            buttonKey: const ValueKey<String>('keys-ctrl'),
            label: 'CTRL',
            active: _control,
            onPressed: () => _toggleModifier(_ModifierKind.control),
          ),
        ),
        Expanded(
          child: _ConsoleKeyCell(
            buttonKey: const ValueKey<String>('keys-alt'),
            label: 'ALT',
            active: _alt,
            onPressed: () => _toggleModifier(_ModifierKind.alt),
          ),
        ),
        Expanded(
          child: _ConsoleKeyCell(
            buttonKey: const ValueKey<String>('keys-backspace'),
            label: '⌫',
            onPressed: () => _sendSpecial('BSpace'),
          ),
        ),
        Expanded(
          child: _ConsoleKeyCell(
            buttonKey: const ValueKey<String>('keys-newline'),
            label: r'\n',
            icon: Icons.subdirectory_arrow_left,
            accent: scheme.tertiary,
            onPressed: () => _sendFixedSpecial('M-Enter'),
          ),
        ),
        Expanded(
          child: _ConsoleKeyCell(
            buttonKey: const ValueKey<String>('keys-ret'),
            label: 'RET',
            icon: Icons.keyboard_return,
            accent: scheme.primary,
            onPressed: () => _sendSpecial('Enter'),
          ),
        ),
      ],
    );
  }

  // Row 2: a fixed ten-cell row in both modes — four arrows, four quick
  // commands, the live toggle, then the always-present compose button.
  Widget _buildArrowKeysRow(ColorScheme scheme) {
    return Row(
      key: const ValueKey<String>('keys-row-2'),
      children: <Widget>[
        Expanded(
          child: _ConsoleKeyCell(
            buttonKey: const ValueKey<String>('keys-arrow-left'),
            icon: Icons.arrow_left,
            onPressed: () => _sendSpecial('Left'),
          ),
        ),
        Expanded(
          child: _ConsoleKeyCell(
            buttonKey: const ValueKey<String>('keys-arrow-up'),
            icon: Icons.arrow_drop_up,
            onPressed: () => _sendSpecial('Up'),
          ),
        ),
        Expanded(
          child: _ConsoleKeyCell(
            buttonKey: const ValueKey<String>('keys-arrow-down'),
            icon: Icons.arrow_drop_down,
            onPressed: () => _sendSpecial('Down'),
          ),
        ),
        Expanded(
          child: _ConsoleKeyCell(
            buttonKey: const ValueKey<String>('keys-arrow-right'),
            icon: Icons.arrow_right,
            onPressed: () => _sendSpecial('Right'),
          ),
        ),
        for (int slot = 1; slot <= 4; slot++)
          Expanded(
            child: _QuickCommandCell(
              buttonKey: ValueKey<String>('keys-quick-$slot'),
              command: _commandForSlot(slot),
              slotLabel: 'Q$slot',
              onTap: () => _handleQuickCommandTap(_commandForSlot(slot)),
              onLongPress: () =>
                  _handleQuickCommandLongPress(_commandForSlot(slot)),
            ),
          ),
        Expanded(
          child: _ConsoleKeyCell(
            buttonKey: const ValueKey<String>('keys-live-toggle'),
            icon: widget.directInputEnabled ? Icons.flash_on : Icons.flash_off,
            active: widget.directInputEnabled,
            onPressed: _toggleDirectInput,
          ),
        ),
        Expanded(
          child: _ConsoleKeyCell(
            buttonKey: const ValueKey<String>('keys-compose'),
            icon: Icons.keyboard,
            onPressed: _openInput,
          ),
        ),
      ],
    );
  }

  // Resolves the slot's command, falling back to an empty slot if the caller
  // did not supply exactly four entries.
  QuickCommand _commandForSlot(int slot) {
    final int index = slot - 1;
    if (index >= 0 && index < widget.quickCommands.length) {
      return widget.quickCommands[index];
    }
    return QuickCommand.empty(slot);
  }

  // C-b is a fixed chord: it never routes through `_applyModifiers` and always
  // clears any latched modifier so its indicator visibly resets.
  void _sendPrefixChord() {
    if (!widget.enabled) {
      return;
    }
    _keyHaptic();
    widget.onSpecialKeyPressed('C-b');
    _clearModifiers();
  }

  void _sendSpecial(String baseKey) {
    if (!widget.enabled) {
      return;
    }
    _keyHaptic();

    widget.onSpecialKeyPressed(_applyModifiers(baseKey));
    _clearModifiers();
  }

  void _sendFixedSpecial(String tmuxKeyName) {
    if (!widget.enabled) {
      return;
    }
    _keyHaptic();
    widget.onSpecialKeyPressed(tmuxKeyName);
    _clearModifiers();
  }

  void _handleQuickCommandTap(QuickCommand command) {
    if (!widget.enabled) {
      return;
    }
    _modifierHaptic();
    if (command.isEmpty) {
      widget.onQuickCommandEdit(command);
    } else {
      widget.onQuickCommandFire(command);
    }
  }

  void _handleQuickCommandLongPress(QuickCommand command) {
    if (!widget.enabled) {
      return;
    }
    _modifierHaptic();
    // A long-press always opens the editor, filled or not.
    widget.onQuickCommandEdit(command);
  }

  // Prefixes the tmux modifier tokens in the order expected by send-keys.
  String _applyModifiers(String baseKey) {
    final List<String> modifiers = <String>[];
    if (_control) {
      modifiers.add('C');
    }
    if (_alt) {
      modifiers.add('M');
    }
    if (modifiers.isEmpty) {
      return baseKey;
    }
    return '${modifiers.join('-')}-$baseKey';
  }

  void _toggleModifier(_ModifierKind kind) {
    if (!widget.enabled) {
      return;
    }
    _modifierHaptic();
    setState(() {
      switch (kind) {
        case _ModifierKind.control:
          _control = !_control;
        case _ModifierKind.alt:
          _alt = !_alt;
      }
    });
  }

  void _clearModifiers() {
    if (_control || _alt) {
      setState(() {
        _control = false;
        _alt = false;
      });
    }
  }

  void _toggleDirectInput() {
    if (!widget.enabled) {
      return;
    }
    _modifierHaptic();
    widget.onDirectInputToggle();
  }

  void _openInput() {
    if (!widget.enabled) {
      return;
    }
    _modifierHaptic();
    widget.onInputTap();
  }

  void _keyHaptic() {
    if (widget.hapticFeedback) {
      HapticFeedback.lightImpact();
    }
  }

  void _modifierHaptic() {
    if (widget.hapticFeedback) {
      HapticFeedback.selectionClick();
    }
  }
}

enum _ModifierKind { control, alt }

// A single equal-width cell. Active (modifier held) uses the primary surface;
// an accent tints the newline/RET keys; otherwise it uses the neutral key
// surface. A label-less cell renders just its icon (arrows, live toggle,
// compose).
class _ConsoleKeyCell extends StatelessWidget {
  const _ConsoleKeyCell({
    required this.buttonKey,
    required this.onPressed,
    this.label = '',
    this.icon,
    this.active = false,
    this.accent,
  });

  final Key buttonKey;
  final VoidCallback onPressed;
  final String label;
  final IconData? icon;
  final bool active;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Color? accent = this.accent;
    final Color background;
    final Color foreground;
    if (active) {
      background = scheme.primary;
      foreground = scheme.onPrimary;
    } else if (accent != null) {
      background = accent.withValues(alpha: 0.22);
      foreground = accent;
    } else {
      background = scheme.surfaceContainerHighest;
      foreground = scheme.onSurface;
    }

    return GestureDetector(
      key: buttonKey,
      behavior: HitTestBehavior.opaque,
      onTap: onPressed,
      child: Container(
        height: 40,
        margin: const EdgeInsets.symmetric(horizontal: 2),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(6),
        ),
        child: _buildContent(foreground),
      ),
    );
  }

  Widget _buildContent(Color foreground) {
    final IconData? icon = this.icon;
    if (label.isEmpty && icon != null) {
      return Icon(icon, size: 16, color: foreground);
    }

    final Text text = Text(
      label,
      maxLines: 1,
      style: TextStyle(
        fontFamily: 'monospace',
        fontSize: 11,
        fontWeight: FontWeight.w700,
        color: foreground,
      ),
    );
    if (icon == null) {
      return FittedBox(fit: BoxFit.scaleDown, child: text);
    }
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 13, color: foreground),
          const SizedBox(width: 2),
          text,
        ],
      ),
    );
  }
}

// A quick-command slot cell. A filled slot is accented and shows its short
// label (plus a ⏎ marker when it runs Enter after); an empty slot is a dim
// outline showing `Q1`..`Q4`.
class _QuickCommandCell extends StatelessWidget {
  const _QuickCommandCell({
    required this.buttonKey,
    required this.command,
    required this.slotLabel,
    required this.onTap,
    required this.onLongPress,
  });

  final Key buttonKey;
  final QuickCommand command;
  final String slotLabel;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool filled = !command.isEmpty;
    final Color foreground =
        filled ? scheme.onSecondaryContainer : scheme.onSurfaceVariant;

    return GestureDetector(
      key: buttonKey,
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      onLongPress: onLongPress,
      child: Container(
        height: 40,
        margin: const EdgeInsets.symmetric(horizontal: 2),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: filled ? scheme.secondaryContainer : null,
          borderRadius: BorderRadius.circular(6),
          border: filled ? null : Border.all(color: scheme.outlineVariant),
        ),
        child: _buildContent(filled, foreground),
      ),
    );
  }

  Widget _buildContent(bool filled, Color foreground) {
    final Text text = Text(
      filled ? command.displayLabel : slotLabel,
      maxLines: 1,
      style: TextStyle(
        fontFamily: 'monospace',
        fontSize: 11,
        fontWeight: FontWeight.w700,
        color: foreground,
      ),
    );
    if (filled && command.sendEnterAfter) {
      return FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            text,
            const SizedBox(width: 2),
            Icon(Icons.keyboard_return, size: 11, color: foreground),
          ],
        ),
      );
    }
    return FittedBox(fit: BoxFit.scaleDown, child: text);
  }
}
