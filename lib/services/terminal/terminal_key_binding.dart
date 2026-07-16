import 'package:xterm/xterm.dart';

/// A tmux key name resolved into an xterm [TerminalKey] plus its modifier state.
///
/// Produced by [parseTmuxKeyName] and consumed by the terminal input encoder to
/// drive xterm's key handling for keystrokes the live/console seams emit as
/// tmux key names (e.g. `Escape`, `C-c`, `S-C-M-Up`, `BTab`).
class ParsedTerminalKey {
  const ParsedTerminalKey(
    this.key, {
    this.ctrl = false,
    this.alt = false,
    this.shift = false,
  });

  final TerminalKey key;
  final bool ctrl;
  final bool alt;
  final bool shift;
}

// Base tmux key names (after modifier prefixes are stripped) mapped to their
// xterm key. Both spellings the seams emit are covered (Enter/RET, Tab/TAB,
// Escape/Esc) so the parser accepts either form.
const Map<String, TerminalKey> _baseKeyNames = <String, TerminalKey>{
  'Enter': TerminalKey.enter,
  'RET': TerminalKey.enter,
  'Escape': TerminalKey.escape,
  'Esc': TerminalKey.escape,
  'Tab': TerminalKey.tab,
  'TAB': TerminalKey.tab,
  'BTab': TerminalKey.backtab,
  'BSpace': TerminalKey.backspace,
  'Up': TerminalKey.arrowUp,
  'Down': TerminalKey.arrowDown,
  'Left': TerminalKey.arrowLeft,
  'Right': TerminalKey.arrowRight,
  'Home': TerminalKey.home,
  'End': TerminalKey.end,
  'PageUp': TerminalKey.pageUp,
  'PageDown': TerminalKey.pageDown,
  'Delete': TerminalKey.delete,
  // Function keys, spelled exactly as the direct-input seam emits them
  // ('F1'..'F12', capital F, no space). Modified variants (e.g. 'S-F5') are
  // handled by the shared prefix stripping before this lookup.
  'F1': TerminalKey.f1,
  'F2': TerminalKey.f2,
  'F3': TerminalKey.f3,
  'F4': TerminalKey.f4,
  'F5': TerminalKey.f5,
  'F6': TerminalKey.f6,
  'F7': TerminalKey.f7,
  'F8': TerminalKey.f8,
  'F9': TerminalKey.f9,
  'F10': TerminalKey.f10,
  'F11': TerminalKey.f11,
  'F12': TerminalKey.f12,
};

// Single ASCII letters mapped to their xterm key. The chord seams emit the
// letter in lower case (e.g. `C-c`), so lookups lower-case the base first.
const Map<String, TerminalKey> _letterKeyNames = <String, TerminalKey>{
  'a': TerminalKey.keyA,
  'b': TerminalKey.keyB,
  'c': TerminalKey.keyC,
  'd': TerminalKey.keyD,
  'e': TerminalKey.keyE,
  'f': TerminalKey.keyF,
  'g': TerminalKey.keyG,
  'h': TerminalKey.keyH,
  'i': TerminalKey.keyI,
  'j': TerminalKey.keyJ,
  'k': TerminalKey.keyK,
  'l': TerminalKey.keyL,
  'm': TerminalKey.keyM,
  'n': TerminalKey.keyN,
  'o': TerminalKey.keyO,
  'p': TerminalKey.keyP,
  'q': TerminalKey.keyQ,
  'r': TerminalKey.keyR,
  's': TerminalKey.keyS,
  't': TerminalKey.keyT,
  'u': TerminalKey.keyU,
  'v': TerminalKey.keyV,
  'w': TerminalKey.keyW,
  'x': TerminalKey.keyX,
  'y': TerminalKey.keyY,
  'z': TerminalKey.keyZ,
};

/// Parses a tmux key name (as emitted by the terminal input seams) into a
/// [ParsedTerminalKey], or returns null when the base name is unknown so the
/// caller can fall back to another encoding path.
///
/// Modifier prefixes `C-` (ctrl), `S-` (shift) and `M-` (alt) may be stacked in
/// the order the seam emits them (e.g. `S-C-M-Up`); every leading prefix is
/// stripped before the remaining base name is mapped. Pure and deterministic:
/// no side effects and no logging.
ParsedTerminalKey? parseTmuxKeyName(String name) {
  bool ctrl = false;
  bool alt = false;
  bool shift = false;

  String base = name;
  // Peel stacked two-character modifier tokens from the front. A leading char
  // followed by '-' that is not C/S/M ends the prefix run and starts the base.
  while (base.length >= 2 && base[1] == '-') {
    final String token = base[0];
    if (token == 'C') {
      ctrl = true;
    } else if (token == 'S') {
      shift = true;
    } else if (token == 'M') {
      alt = true;
    } else {
      break;
    }
    base = base.substring(2);
  }

  final TerminalKey? key = _resolveBaseKey(base);
  if (key == null) {
    return null;
  }
  return ParsedTerminalKey(key, ctrl: ctrl, alt: alt, shift: shift);
}

// Resolves a modifier-stripped base name to its xterm key: named keys first,
// then a single ASCII letter. Returns null for anything else.
TerminalKey? _resolveBaseKey(String base) {
  final TerminalKey? named = _baseKeyNames[base];
  if (named != null) {
    return named;
  }
  if (base.length == 1) {
    return _letterKeyNames[base.toLowerCase()];
  }
  return null;
}
