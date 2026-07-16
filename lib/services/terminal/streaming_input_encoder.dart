import 'package:xterm/xterm.dart';

import 'package:telemux/services/terminal/terminal_key_binding.dart';

/// Encodes streaming terminal input into the byte sequences xterm forwards to
/// [Terminal.onOutput], which the streaming transport relays to the remote pty.
///
/// Every method routes through the matching xterm entry point so mode-aware
/// encoding (application cursor keys, bracketed paste, newline mode) stays in
/// sync with what xterm renders locally.
class StreamingInputEncoder {
  StreamingInputEncoder(this._terminal);

  final Terminal _terminal;

  void sendLiteral(String text) {
    _terminal.textInput(text);
  }

  // Resolves a tmux key name to an xterm key event and dispatches it so xterm
  // encodes it against the terminal's live DEC modes. Unknown names are ignored
  // so an unrecognized chord never reaches the remote as garbage bytes.
  void sendSpecialKey(String tmuxKeyName) {
    // M-Enter (meta-return) is the single "insert a newline, do not submit"
    // chord the newline key emits. A plain terminal encodes Enter as a bare
    // carriage return that submits, so route the meta-return chord to a soft
    // newline instead.
    if (tmuxKeyName == 'M-Enter') {
      _sendSoftNewline();
      return;
    }
    final ParsedTerminalKey? parsed = parseTmuxKeyName(tmuxKeyName);
    if (parsed == null) {
      return;
    }
    _terminal.keyInput(
      parsed.key,
      ctrl: parsed.ctrl,
      alt: parsed.alt,
      shift: parsed.shift,
    );
  }

  // Emits meta-return (ESC + CR, i.e. Alt/Option+Enter), which Claude Code and
  // similar TUIs treat as an in-field newline while a plain CR submits. It
  // survives tmux (forwarded as M-Enter) and, unlike a bare LF, never submits in
  // a plain shell, so it is the safe encoding for the newline key.
  void _sendSoftNewline() {
    _terminal.textInput('\x1B\r');
  }

  // Lets xterm add bracketed-paste framing when the remote enabled DECSET 2004,
  // and fall back to a plain literal send otherwise.
  void sendPaste(String text) {
    _terminal.paste(text);
  }

  // Sends a plain Enter, which xterm encodes as a carriage return (0x0D).
  void sendEnter() {
    _terminal.keyInput(TerminalKey.enter);
  }
}
