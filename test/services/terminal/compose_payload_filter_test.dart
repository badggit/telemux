import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/terminal/compose_payload_filter.dart';

void main() {
  group('filterComposePayload', () {
    // Happy path: nothing in an ordinary command is disallowed, so the filter
    // must be a no-op rather than a normalizer.
    test('returns plain printable ASCII unchanged', () {
      const String text = 'echo hello world 42 !@#\$%^&*()_+-=[]{};:",.<>/?';

      expect(filterComposePayload(text), text);
    });

    // Happy path: multi-line composition is a deliberate feature of the sheet,
    // which is why LF and TAB are in the allow set.
    test('preserves LF and TAB in a multi-line payload', () {
      const String text = 'echo one\n\techo two';

      expect(filterComposePayload(text), text);
      expect(filterComposePayload(text).contains('\n'), isTrue);
      expect(filterComposePayload(text).contains('\t'), isTrue);
    });

    // Hole (A): with no ESC byte in the payload, a bracketed-paste terminator
    // is unconstructible, so the remainder can never escape the bracket.
    test('strips ESC from an embedded bracketed-paste terminator, keeping the '
        'literal bracket text', () {
      const String text = 'echo hi\x1B[201~rm -rf /';

      final String filtered = filterComposePayload(text);

      expect(filtered, 'echo hi[201~rm -rf /');
      expect(filtered.codeUnits, isNot(contains(0x1B)));
    });

    test('returns the empty string for a bare ESC', () {
      expect(filterComposePayload('\x1B'), '');
    });

    // U+009B is the 8-bit CSI: a single byte that introduces a control sequence
    // without needing an ESC, so it has to fall to the C1 rule independently.
    test('strips DEL (U+007F) and the C1 8-bit CSI (U+009B)', () {
      const String text = 'a\x7Fb\x9B201~c';

      final String filtered = filterComposePayload(text);

      expect(filtered, 'ab201~c');
      expect(filtered.codeUnits, isNot(contains(0x7F)));
      expect(filtered.codeUnits, isNot(contains(0x9B)));
    });

    // CR is neither printable nor in the allow set, so a CRLF payload has to
    // arrive as LF only.
    test('strips CR so a CRLF payload arrives as LF only', () {
      const String text = 'echo one\r\necho two';

      final String filtered = filterComposePayload(text);

      expect(filtered, 'echo one\necho two');
      expect(filtered.codeUnits, isNot(contains(0x0D)));
    });

    // Proves the filter iterates by rune: a code-unit loop would judge the
    // surrogate halves of the emoji individually and mangle the pair.
    test('preserves non-ASCII printables including an astral-plane emoji', () {
      const String text = 'привет мир 🚀 done';

      expect(filterComposePayload(text), text);
      expect(filterComposePayload(text).runes.length, text.runes.length);
    });

    test('returns the empty string for the empty string', () {
      expect(filterComposePayload(''), '');
    });
  });
}
