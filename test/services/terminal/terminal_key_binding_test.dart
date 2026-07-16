import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/terminal/terminal_key_binding.dart';
import 'package:xterm/xterm.dart';

void main() {
  group('parseTmuxKeyName', () {
    test('maps a ctrl chord to the letter key with the ctrl modifier', () {
      final ParsedTerminalKey? parsed = parseTmuxKeyName('C-c');

      expect(parsed, isNotNull);
      expect(parsed!.key, TerminalKey.keyC);
      expect(parsed.ctrl, isTrue);
      expect(parsed.alt, isFalse);
      expect(parsed.shift, isFalse);
    });

    test('maps a bare arrow name with no modifiers', () {
      final ParsedTerminalKey? parsed = parseTmuxKeyName('Up');

      expect(parsed, isNotNull);
      expect(parsed!.key, TerminalKey.arrowUp);
      expect(parsed.ctrl, isFalse);
      expect(parsed.alt, isFalse);
      expect(parsed.shift, isFalse);
    });

    test('stacks all three modifiers regardless of the emitted order', () {
      final ParsedTerminalKey? parsed = parseTmuxKeyName('S-C-M-Up');

      expect(parsed, isNotNull);
      expect(parsed!.key, TerminalKey.arrowUp);
      expect(parsed.ctrl, isTrue);
      expect(parsed.alt, isTrue);
      expect(parsed.shift, isTrue);
    });

    test('maps a ctrl+alt letter chord (as the live seam emits it)', () {
      final ParsedTerminalKey? parsed = parseTmuxKeyName('C-M-a');

      expect(parsed, isNotNull);
      expect(parsed!.key, TerminalKey.keyA);
      expect(parsed.ctrl, isTrue);
      expect(parsed.alt, isTrue);
      expect(parsed.shift, isFalse);
    });

    test('maps BTab to backtab', () {
      final ParsedTerminalKey? parsed = parseTmuxKeyName('BTab');

      expect(parsed, isNotNull);
      expect(parsed!.key, TerminalKey.backtab);
      expect(parsed.ctrl, isFalse);
      expect(parsed.alt, isFalse);
      expect(parsed.shift, isFalse);
    });

    test('maps Enter to enter', () {
      final ParsedTerminalKey? parsed = parseTmuxKeyName('Enter');

      expect(parsed, isNotNull);
      expect(parsed!.key, TerminalKey.enter);
      expect(parsed.shift, isFalse);
    });

    test('maps the RET spelling to enter', () {
      final ParsedTerminalKey? parsed = parseTmuxKeyName('RET');

      expect(parsed, isNotNull);
      expect(parsed!.key, TerminalKey.enter);
    });

    test('maps S-Enter to enter with the shift modifier only', () {
      final ParsedTerminalKey? parsed = parseTmuxKeyName('S-Enter');

      expect(parsed, isNotNull);
      expect(parsed!.key, TerminalKey.enter);
      expect(parsed.shift, isTrue);
      expect(parsed.ctrl, isFalse);
      expect(parsed.alt, isFalse);
    });

    test('maps C-Enter to enter with the control modifier only', () {
      final ParsedTerminalKey? parsed = parseTmuxKeyName('C-Enter');

      expect(parsed, isNotNull);
      expect(parsed!.key, TerminalKey.enter);
      expect(parsed.ctrl, isTrue);
      expect(parsed.alt, isFalse);
      expect(parsed.shift, isFalse);
    });

    test('maps Escape to escape', () {
      final ParsedTerminalKey? parsed = parseTmuxKeyName('Escape');

      expect(parsed, isNotNull);
      expect(parsed!.key, TerminalKey.escape);
    });

    test('maps BSpace to backspace', () {
      final ParsedTerminalKey? parsed = parseTmuxKeyName('BSpace');

      expect(parsed, isNotNull);
      expect(parsed!.key, TerminalKey.backspace);
    });

    test('maps both Tab and TAB spellings to tab', () {
      expect(parseTmuxKeyName('Tab')?.key, TerminalKey.tab);
      expect(parseTmuxKeyName('TAB')?.key, TerminalKey.tab);
    });

    test('maps the remaining arrows and navigation base names', () {
      expect(parseTmuxKeyName('Down')?.key, TerminalKey.arrowDown);
      expect(parseTmuxKeyName('Left')?.key, TerminalKey.arrowLeft);
      expect(parseTmuxKeyName('Right')?.key, TerminalKey.arrowRight);
      expect(parseTmuxKeyName('Home')?.key, TerminalKey.home);
      expect(parseTmuxKeyName('End')?.key, TerminalKey.end);
      expect(parseTmuxKeyName('PageUp')?.key, TerminalKey.pageUp);
      expect(parseTmuxKeyName('PageDown')?.key, TerminalKey.pageDown);
      expect(parseTmuxKeyName('Delete')?.key, TerminalKey.delete);
    });

    test('maps F1 to f1 with no modifiers', () {
      final ParsedTerminalKey? parsed = parseTmuxKeyName('F1');

      expect(parsed, isNotNull);
      expect(parsed!.key, TerminalKey.f1);
      expect(parsed.ctrl, isFalse);
      expect(parsed.alt, isFalse);
      expect(parsed.shift, isFalse);
    });

    test('maps F12 to f12', () {
      final ParsedTerminalKey? parsed = parseTmuxKeyName('F12');

      expect(parsed, isNotNull);
      expect(parsed!.key, TerminalKey.f12);
    });

    test('maps S-F5 to f5 with the shift modifier only', () {
      final ParsedTerminalKey? parsed = parseTmuxKeyName('S-F5');

      expect(parsed, isNotNull);
      expect(parsed!.key, TerminalKey.f5);
      expect(parsed.shift, isTrue);
      expect(parsed.ctrl, isFalse);
      expect(parsed.alt, isFalse);
    });

    test('maps a bare single letter to its key', () {
      final ParsedTerminalKey? parsed = parseTmuxKeyName('a');

      expect(parsed, isNotNull);
      expect(parsed!.key, TerminalKey.keyA);
      expect(parsed.ctrl, isFalse);
      expect(parsed.alt, isFalse);
      expect(parsed.shift, isFalse);
    });

    test('returns null for an unknown base name', () {
      expect(parseTmuxKeyName('Nonsense'), isNull);
    });

    test('returns null when only a dangling modifier prefix remains', () {
      expect(parseTmuxKeyName('S-'), isNull);
    });
  });
}
