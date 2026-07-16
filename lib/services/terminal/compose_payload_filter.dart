/// Filters the compose sheet's payload down to text that can only ever be read
/// as data by the remote, never as terminal control input.
///
/// The sheet's text reaches a remote shell through two sinks, and neither can be
/// relied on to frame it safely:
///
/// * The live/streaming route brackets the paste only if the **remote** enabled
///   DECSET 2004. That flag defaults to off and the app never reads it, so the
///   "protected" send silently degrades to raw passthrough.
/// * The pane/capture route disables bracketing outright.
///
/// The contract is therefore mode-independent: it holds whether or not
/// bracketing is on. Stripping ESC additionally makes a bracketed-paste
/// terminator (`ESC[201~`) unconstructible, so a payload cannot close the
/// bracket early and have its remainder execute as keystrokes.
library;

const int _tab = 0x09;
const int _lineFeed = 0x0A;
const int _space = 0x20;
const int _delete = 0x7F;
const int _c1Start = 0x80;
const int _c1End = 0x9F;

// TAB and LF are allowed because multi-line composition with indentation is a
// deliberate feature of the sheet. Everything below U+0020 that is not one of
// those two -- CR and ESC included -- is a control code with no business in a
// text payload, as are DEL and the C1 range (whose U+009B is an 8-bit CSI).
bool _isAllowed(int rune) {
  if (rune == _tab || rune == _lineFeed) {
    return true;
  }
  if (rune < _space || rune == _delete) {
    return false;
  }
  return rune < _c1Start || rune > _c1End;
}

/// Returns [text] with every disallowed code point removed.
///
/// Removed, not replaced: no substitution character is inserted, so a stripped
/// byte leaves no trace the remote could act on. Iterates by rune rather than by
/// code unit so a surrogate pair survives intact instead of being judged one
/// half at a time.
String filterComposePayload(String text) {
  final StringBuffer buffer = StringBuffer();
  for (final int rune in text.runes) {
    if (_isAllowed(rune)) {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString();
}
