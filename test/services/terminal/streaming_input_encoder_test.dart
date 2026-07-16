import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/terminal/streaming_input_encoder.dart';
import 'package:xterm/xterm.dart';

void main() {
  group('StreamingInputEncoder', () {
    late Terminal terminal;
    late List<String> collected;
    late StreamingInputEncoder encoder;

    setUp(() {
      collected = <String>[];
      terminal = Terminal()..onOutput = collected.add;
      encoder = StreamingInputEncoder(terminal);
    });

    // Joins every chunk xterm forwarded to onOutput and returns the exact bytes,
    // so byte-level assertions (CR vs LF, control codes) can be made directly.
    List<int> emittedBytes() => utf8.encode(collected.join());

    test('sendLiteral forwards the text verbatim', () {
      encoder.sendLiteral('ab');

      expect(collected.join(), 'ab');
    });

    test('sendEnter emits a carriage return (0x0D), not a line feed', () {
      encoder.sendEnter();

      expect(emittedBytes(), contains(0x0D));
      expect(emittedBytes(), isNot(contains(0x0A)));
    });

    test('sendSpecialKey encodes Ctrl-C as ETX (0x03)', () {
      encoder.sendSpecialKey('C-c');

      expect(emittedBytes(), <int>[0x03]);
    });

    test('sendSpecialKey encodes the newline chord as meta-return (ESC + CR)',
        () {
      encoder.sendSpecialKey('M-Enter');

      expect(emittedBytes(), <int>[0x1B, 0x0D]);
    });

    test('sendSpecialKey consults the terminal application-key mode for arrows',
        () {
      // Normal keypad mode: xterm encodes Up as CSI A (ESC [ A).
      encoder.sendSpecialKey('Up');
      expect(collected.join(), '\x1b[A');

      collected.clear();

      // DECKPAM (ESC =) enables application keypad mode. xterm 4.0.0's input
      // handler gates arrow-key application encoding on that state, so the same
      // key now resolves to SS3 A (ESC O A). This proves keyInput reads the
      // terminal's live DEC mode rather than a fixed table.
      terminal.write('\x1b=');
      encoder.sendSpecialKey('Up');
      expect(collected.join(), '\x1bOA');
    });

    test('sendSpecialKey ignores an unknown key name without throwing', () {
      encoder.sendSpecialKey('Nonsense');

      expect(collected, isEmpty);
    });

    test('sendPaste forwards text when bracketed paste is disabled', () {
      encoder.sendPaste('hello');

      expect(collected.join(), 'hello');
    });
  });
}
