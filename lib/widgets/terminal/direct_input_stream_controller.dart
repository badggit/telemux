import 'package:flutter/widgets.dart';

/// Translates raw text-field edits from a live terminal input field into
/// discrete terminal events (literal text or a tmux key name).
///
/// The field keeps a zero-width sentinel so an *empty* field can be read as a
/// backspace, works around IMEs that keep letters in the composing state or
/// re-commit growing prefixes, applies sticky CTRL/ALT modifiers, and de-dups
/// against a paired hardware keyboard event. The widget owns focus and wiring;
/// this class owns only the micro-logic so it can be unit-tested in isolation.
class DirectInputStreamController {
  DirectInputStreamController({
    required void Function(String literal) onLiteral,
    required void Function(String tmuxKeyName) onSpecialKey,
    DateTime Function()? clock,
  })  : _onLiteral = onLiteral,
        _onSpecialKey = onSpecialKey,
        _clock = clock ?? DateTime.now {
    resetToSentinel();
  }

  // Zero-width space held in the field. On platforms that emit no key event
  // when backspacing an already-empty field, an empty field means the sentinel
  // was deleted, which we treat as a backspace.
  static const String _sentinel = '​';

  // Window in which a hardware key event and its paired text change are treated
  // as the same keystroke, so only one of them is forwarded.
  static const Duration _hardwareDedupWindow = Duration(milliseconds: 100);

  static final RegExp _asciiLetter = RegExp(r'^[A-Za-z]$');

  final void Function(String literal) _onLiteral;
  final void Function(String tmuxKeyName) _onSpecialKey;
  final DateTime Function() _clock;

  final TextEditingController textController = TextEditingController();

  /// Sticky modifiers applied to the next committed single-letter literal.
  bool control = false;
  bool alt = false;

  bool _isComposing = false;
  // Guards the re-entrant listener call caused by re-arming the sentinel.
  bool _isResetting = false;
  // Latest sentinel-stripped composing text, kept for overlap-trim.
  String? _lastComposingText;
  DateTime? _lastHardwareHandledAt;

  bool get isComposing => _isComposing;

  /// Processes the current field value; wire this to the field's listener.
  void handleChange() {
    if (_isResetting) {
      return;
    }

    final TextEditingValue value = textController.value;
    final String text = value.text;

    _isComposing = value.composing.isValid && !value.composing.isCollapsed;

    if (_isComposing) {
      final String composing = _stripSentinel(text);
      _lastComposingText = composing;
      // Some IMEs keep ASCII letters in the composing state indefinitely, so a
      // held modifier would never fire. Intercept the first letter at once.
      if (_hasModifier && _isAsciiLetter(composing)) {
        _emitModifiedLetter(composing);
        _lastComposingText = null;
        resetToSentinel();
      }
      return;
    }

    // An empty field means the sentinel was deleted: report a backspace.
    if (text.isEmpty) {
      _lastComposingText = null;
      _onSpecialKey('BSpace');
      resetToSentinel();
      return;
    }

    final String committed = _stripSentinel(text);
    if (committed.isEmpty) {
      return;
    }

    // A paired hardware key already forwarded this keystroke; drop the echo.
    if (recentHardwareHandled()) {
      _lastComposingText = null;
      resetToSentinel();
      return;
    }

    _onCommitted(_overlapTrim(committed));
    resetToSentinel();
  }

  /// Handles the field's submit action (soft-keyboard Enter).
  void handleSubmitted() {
    if (recentHardwareHandled()) {
      return;
    }
    _onSpecialKey('Enter');
    resetToSentinel();
  }

  /// Re-arms the zero-width sentinel so the next backspace is detectable.
  void resetToSentinel() {
    _isResetting = true;
    textController.value = const TextEditingValue(
      text: _sentinel,
      // The sentinel is a single UTF-16 code unit, so the caret sits at 1.
      selection: TextSelection.collapsed(offset: 1),
    );
    _isResetting = false;
  }

  /// Records that a hardware key event handled the current keystroke.
  void markHardwareHandled() {
    _lastHardwareHandledAt = _clock();
  }

  /// Whether a hardware key was handled inside the de-dup window.
  bool recentHardwareHandled() {
    final DateTime? handledAt = _lastHardwareHandledAt;
    if (handledAt == null) {
      return false;
    }
    return _clock().difference(handledAt) < _hardwareDedupWindow;
  }

  void dispose() {
    textController.dispose();
  }

  bool get _hasModifier => control || alt;

  // Emits a modified single letter as a tmux chord, else the plain literal.
  void _onCommitted(String committed) {
    if (_hasModifier && _isAsciiLetter(committed)) {
      _emitModifiedLetter(committed);
      return;
    }
    _onLiteral(committed);
    // Any commit consumes a pending modifier exactly once, so a held CTRL/ALT
    // that could not form a chord (a digit, punctuation, or multi-char text)
    // cannot leak onto a later keystroke.
    control = false;
    alt = false;
  }

  // Some IMEs re-commit a growing prefix (e.g. "he" then "hell"); when the
  // commit is longer than and starts with the last composing text, keep the
  // shorter composing text to avoid duplicated characters.
  String _overlapTrim(String committed) {
    final String? composing = _lastComposingText;
    _lastComposingText = null;
    if (composing != null &&
        committed.length > composing.length &&
        committed.startsWith(composing)) {
      return composing;
    }
    return committed;
  }

  void _emitModifiedLetter(String letter) {
    final List<String> modifiers = <String>[];
    if (control) {
      modifiers.add('C');
      control = false;
    }
    if (alt) {
      modifiers.add('M');
      alt = false;
    }
    _onSpecialKey('${modifiers.join('-')}-${letter.toLowerCase()}');
  }

  String _stripSentinel(String text) => text.replaceAll(_sentinel, '');

  bool _isAsciiLetter(String value) =>
      value.length == 1 && _asciiLetter.hasMatch(value);
}
