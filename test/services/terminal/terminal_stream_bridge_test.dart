import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/terminal/terminal_stream_bridge.dart';

void main() {
  group('TerminalStreamBridge', () {
    // Happy path: plain ASCII decodes to exactly the same characters.
    test('decodes ASCII bytes to the original string', () {
      final TerminalStreamBridge bridge = TerminalStreamBridge();

      expect(bridge.decode(<int>[0x6C, 0x73, 0x0A]), 'ls\n');
    });

    // Edge: a 3-byte codepoint ('│' U+2502 = 0xE2,0x94,0x82) split across two
    // chunks must not be corrupted. The first (incomplete) call emits nothing,
    // the second completes the glyph.
    test('preserves a multibyte codepoint split across two chunks', () {
      final TerminalStreamBridge bridge = TerminalStreamBridge();

      final String first = bridge.decode(<int>[0xE2, 0x94]);
      final String second = bridge.decode(<int>[0x82]);

      expect(first, isEmpty);
      expect(first, isNot(contains('�')));
      expect(first + second, '│');
    });

    // Failure path: a lone invalid byte must not throw and must not desync the
    // decoder; the next valid byte still decodes to itself.
    test('tolerates an invalid byte without throwing or desyncing', () {
      final TerminalStreamBridge bridge = TerminalStreamBridge();

      expect(() => bridge.decode(<int>[0xFF]), returnsNormally);
      expect(bridge.decode(<int>[0x41]), 'A');
    });

    // Boundary: reset() must drop a held partial byte so the next char is clean.
    test('reset() drops a held partial byte so the next char decodes cleanly',
        () {
      final TerminalStreamBridge bridge = TerminalStreamBridge();

      // Feed only the first byte of the 3-byte '│' sequence, then abandon it.
      expect(bridge.decode(<int>[0xE2]), isEmpty);
      bridge.reset();

      // No leftover replacement char from the dropped partial sequence.
      expect(bridge.decode(<int>[0x41]), 'A');
    });

    // Outbound: encode wraps utf8.encode and returns Uint8List bytes.
    test('encode returns the utf8 bytes of the text', () {
      final Uint8List encoded = TerminalStreamBridge.encode('hi');

      expect(encoded, isA<Uint8List>());
      expect(encoded, <int>[104, 105]);
    });
  });
}
