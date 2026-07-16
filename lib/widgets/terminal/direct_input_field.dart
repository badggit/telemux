import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'direct_input_stream_controller.dart';

/// The live (Row 3) direct-input surface: a caretless "Live keyboard" strip
/// that streams each keystroke straight to the terminal through a
/// [DirectInputStreamController]. It deliberately drops every text-field
/// affordance (no caret, no border/hint, no visible send action) so it never
/// reads as a broken editable box; a hidden, fully transparent [TextField]
/// still overlays the strip only to capture IME/soft-keyboard input. A paired
/// hardware-keyboard handler forwards special keys (Escape/Tab/arrows/nav/
/// F-keys, Ctrl+letter, Enter) as tmux key names, while backspace is left to
/// the controller's sentinel path so it is never sent twice.
class DirectInputField extends StatefulWidget {
  const DirectInputField({
    required this.onLiteral,
    required this.onSpecialKey,
    required this.control,
    required this.alt,
    required this.onModifiersConsumed,
    super.key,
  });

  /// Emits a plain literal (e.g. `a`, `1`, `/`) for a `send-keys -l` path.
  final void Function(String literal) onLiteral;

  /// Emits a tmux key name (e.g. `Escape`, `Enter`, `C-a`, `BSpace`).
  final void Function(String tmuxKeyName) onSpecialKey;

  /// Current sticky CTRL state held by the console bar.
  final bool control;

  /// Current sticky ALT state held by the console bar.
  final bool alt;

  /// Clears the bar's sticky modifiers once the field consumes one on a commit.
  final VoidCallback onModifiersConsumed;

  @override
  State<DirectInputField> createState() => _DirectInputFieldState();
}

class _DirectInputFieldState extends State<DirectInputField> {
  late final DirectInputStreamController _controller;
  final FocusNode _focusNode = FocusNode();

  // Guards the re-entrant listener call the controller triggers when it re-arms
  // its sentinel, so a just-consumed sticky modifier is not silently restored.
  bool _handlingChange = false;

  static final RegExp _asciiLetter = RegExp(r'^[A-Za-z]$');

  // Hardware keys that map to a fixed tmux key name (before modifiers). The
  // names match the app's TmuxSpecialKey vocabulary (Home/End/PageUp/…).
  static final Map<LogicalKeyboardKey, String> _hardwareKeyNames =
      <LogicalKeyboardKey, String>{
    LogicalKeyboardKey.escape: 'Escape',
    LogicalKeyboardKey.tab: 'Tab',
    LogicalKeyboardKey.arrowUp: 'Up',
    LogicalKeyboardKey.arrowDown: 'Down',
    LogicalKeyboardKey.arrowLeft: 'Left',
    LogicalKeyboardKey.arrowRight: 'Right',
    LogicalKeyboardKey.home: 'Home',
    LogicalKeyboardKey.end: 'End',
    LogicalKeyboardKey.pageUp: 'PageUp',
    LogicalKeyboardKey.pageDown: 'PageDown',
    LogicalKeyboardKey.delete: 'Delete',
    LogicalKeyboardKey.f1: 'F1',
    LogicalKeyboardKey.f2: 'F2',
    LogicalKeyboardKey.f3: 'F3',
    LogicalKeyboardKey.f4: 'F4',
    LogicalKeyboardKey.f5: 'F5',
    LogicalKeyboardKey.f6: 'F6',
    LogicalKeyboardKey.f7: 'F7',
    LogicalKeyboardKey.f8: 'F8',
    LogicalKeyboardKey.f9: 'F9',
    LogicalKeyboardKey.f10: 'F10',
    LogicalKeyboardKey.f11: 'F11',
    LogicalKeyboardKey.f12: 'F12',
  };

  @override
  void initState() {
    super.initState();
    _controller = DirectInputStreamController(
      onLiteral: _emitLiteral,
      onSpecialKey: _emitSpecialKey,
    );
    _controller.textController.addListener(_handleTextChanged);
  }

  @override
  void dispose() {
    _controller.textController.removeListener(_handleTextChanged);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  // Forward through instance methods so a rebuild with new callbacks is honored.
  void _emitLiteral(String literal) => widget.onLiteral(literal);

  void _emitSpecialKey(String tmuxKeyName) => widget.onSpecialKey(tmuxKeyName);

  // Syncs the bar's sticky modifiers onto the controller, delegates the change,
  // and tells the bar to clear its highlight when the commit consumed one.
  void _handleTextChanged() {
    if (_handlingChange) {
      return;
    }
    _handlingChange = true;
    final bool hadControl = widget.control;
    final bool hadAlt = widget.alt;
    _controller.control = hadControl;
    _controller.alt = hadAlt;
    _controller.handleChange();
    final bool consumed =
        (hadControl && !_controller.control) || (hadAlt && !_controller.alt);
    _handlingChange = false;
    if (consumed) {
      widget.onModifiersConsumed();
    }
  }

  // Hardware-keyboard seam: forward recognized special keys as tmux key names
  // and de-dup them against the paired text change, but never blanket-ignore.
  KeyEventResult _handleHardwareKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (_controller.isComposing) {
      return KeyEventResult.ignored;
    }

    final LogicalKeyboardKey key = event.logicalKey;

    // Backspace is detected by the controller's sentinel path; forwarding it
    // here as well would send a double BSpace, so leave it for the field.
    if (key == LogicalKeyboardKey.backspace) {
      return KeyEventResult.ignored;
    }

    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    final bool isControl =
        keyboard.isControlPressed || keyboard.isMetaPressed;

    // Ctrl/Meta + a single ASCII letter becomes a tmux control chord.
    if (isControl) {
      final String label = key.keyLabel;
      if (label.length == 1 && _asciiLetter.hasMatch(label)) {
        widget.onSpecialKey('C-${label.toLowerCase()}');
        _controller.markHardwareHandled();
        return KeyEventResult.handled;
      }
    }

    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      widget.onSpecialKey('Enter');
      _controller.markHardwareHandled();
      return KeyEventResult.handled;
    }

    final String? baseKey = _hardwareKeyNames[key];
    if (baseKey != null) {
      widget.onSpecialKey(_applyHardwareModifiers(baseKey, keyboard));
      _controller.markHardwareHandled();
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  // Prefixes tmux modifier tokens (order S, C, M) from the live hardware state.
  String _applyHardwareModifiers(String baseKey, HardwareKeyboard keyboard) {
    final bool shift = keyboard.isShiftPressed;
    final bool control = keyboard.isControlPressed || keyboard.isMetaPressed;
    final bool alt = keyboard.isAltPressed;

    // Shift+Tab is tmux's back-tab.
    if (shift && baseKey == 'Tab') {
      return 'BTab';
    }

    final List<String> modifiers = <String>[];
    if (shift) {
      modifiers.add('S');
    }
    if (control) {
      modifiers.add('C');
    }
    if (alt) {
      modifiers.add('M');
    }
    if (modifiers.isEmpty) {
      return baseKey;
    }
    return '${modifiers.join('-')}-$baseKey';
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Color tone = scheme.primary;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Focus(
        onKeyEvent: _handleHardwareKey,
        child: Container(
          height: 40,
          decoration: BoxDecoration(
            color: tone.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: tone.withValues(alpha: 0.4)),
          ),
          child: Row(
            children: <Widget>[
              _buildLiveBadge(tone),
              const SizedBox(width: 8),
              Expanded(
                // The static label sits behind the invisible TextField, which
                // still overlays the whole strip to keep receiving focus, taps,
                // and keystrokes while showing no editable-field affordance.
                child: Stack(
                  alignment: Alignment.centerLeft,
                  children: <Widget>[
                    _LiveKeyboardLabel(tone: tone),
                    TextField(
                      controller: _controller.textController,
                      focusNode: _focusNode,
                      autofocus: true,
                      // No blinking caret: this is a keyboard surface, not a
                      // text box the user is meant to compose a phrase in.
                      showCursor: false,
                      cursorColor: Colors.transparent,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (String _) => _controller.handleSubmitted(),
                      // Fully transparent text: the field only ever holds the
                      // zero-width sentinel, so this guards against any
                      // transient composing glyph reading as "text in a box".
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 14,
                        color: Colors.transparent,
                      ),
                      decoration: const InputDecoration(
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding:
                            EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // The only live indicator: a filled dot + "LIVE" in the primary tone.
  Widget _buildLiveBadge(Color tone) {
    return Container(
      key: const ValueKey<String>('direct-input-live-badge'),
      margin: const EdgeInsets.only(left: 8),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.22),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: tone,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 4),
          Text(
            'LIVE',
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: 9,
              fontWeight: FontWeight.w700,
              color: tone,
            ),
          ),
        ],
      ),
    );
  }
}

// Static, non-interactive explanation that replaces the old input hint: it
// tells the user every key streams to the terminal, and is IgnorePointer-
// wrapped so the transparent TextField above it still receives all taps.
class _LiveKeyboardLabel extends StatelessWidget {
  const _LiveKeyboardLabel({required this.tone});

  final Color tone;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Text(
          'Keys go straight to the terminal',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: 12,
            color: tone.withValues(alpha: 0.7),
          ),
        ),
      ),
    );
  }
}
