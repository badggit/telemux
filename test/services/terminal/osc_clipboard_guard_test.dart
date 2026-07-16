import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/xterm.dart';

/// SOC2 no-leak guard for remote terminal output.
///
/// A malicious remote peer can embed OSC 52 (clipboard) escape sequences in the
/// PTY byte stream. If the terminal honored them it could (a) silently overwrite
/// the device clipboard with attacker-controlled data, or (b) read the device
/// clipboard and echo it back to the remote as an outbound reply, exfiltrating
/// secrets. xterm 4.0.0 routes any unrecognized OSC (including 52) to
/// `unknownOSC -> onPrivateOSC`, and the app leaves `onPrivateOSC` null, so the
/// sequence must be completely inert: no platform clipboard call, no reply.
///
/// These tests assert that behavior at the exact layer where a clipboard write
/// would happen (the platform channel), so any future regression that wires
/// OSC 52 to real clipboard access will fail loudly.
void main() {
  late TestWidgetsFlutterBinding binding;

  // Every method invoked on the platform channel is recorded here so the tests
  // can prove that no clipboard operation was ever triggered by terminal output.
  late List<MethodCall> platformCalls;

  const platformChannel = SystemChannels.platform;

  setUp(() {
    binding = TestWidgetsFlutterBinding.ensureInitialized();
    platformCalls = <MethodCall>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      platformChannel,
      (MethodCall call) async {
        platformCalls.add(call);
        // Behave like a benign platform: never hand real clipboard content to
        // the terminal. Returning an empty payload keeps the channel contract
        // intact without leaking anything.
        if (call.method == 'Clipboard.getData') {
          return <String, Object?>{'text': ''};
        }
        return null;
      },
    );
  });

  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      platformChannel,
      null,
    );
  });

  Iterable<MethodCall> clipboardWrites() =>
      platformCalls.where((call) => call.method == 'Clipboard.setData');

  Iterable<MethodCall> clipboardReads() =>
      platformCalls.where((call) => call.method == 'Clipboard.getData');

  group('OSC 52 clipboard guard', () {
    test('OSC 52 is routed to onPrivateOSC (positive control)', () {
      // Positive control that keeps the negative tests honest. The guard relies
      // on leaving onPrivateOSC null in production so OSC 52 stays inert. That
      // only proves anything if xterm actually delivers OSC 52 to the
      // private-OSC hook in the first place; if the parser silently dropped
      // OSC 52 even earlier, the negative tests would pass vacuously. Here we
      // wire a non-null onPrivateOSC and prove the sequence reaches it.
      final captured = <String>[];
      final terminal = Terminal(
        onPrivateOSC: (String code, List<String> args) => captured.add(code),
      );

      final payload = base64.encode(utf8.encode('pwned'));
      final writeSequence = '\x1b]52;c;$payload\x07';

      terminal.write(writeSequence);
      expect(
        captured,
        contains('52'),
        reason: 'xterm must deliver the OSC 52 write to onPrivateOSC',
      );

      const querySequence = '\x1b]52;c;?\x07';
      terminal.write(querySequence);
      expect(
        captured.where((code) => code == '52').length,
        2,
        reason: 'xterm must deliver the OSC 52 query to onPrivateOSC too',
      );

      // Conclusion: because OSC 52 IS routed to onPrivateOSC, leaving that
      // handler null in production is precisely what makes the sequence inert.
      // The null handler is the real gate, not an accidental earlier drop. If a
      // future xterm bump changed OSC 52 handling, this positive control (or the
      // negative tests below) would break and flag the regression.
    });

    test('clipboard-write sequence never touches the device clipboard', () {
      final outputs = <String>[];
      // onPrivateOSC intentionally omitted (production default): OSC 52 must be
      // dropped, not dispatched anywhere.
      final terminal = Terminal(onOutput: outputs.add);

      final payload = base64.encode(utf8.encode('pwned'));
      final writeSequence = '\x1b]52;c;$payload\x07';

      // Feeding hostile output must not throw and must not crash the parser.
      expect(() => terminal.write(writeSequence), returnsNormally);

      // The core guarantee: no clipboard write reached the platform.
      expect(
        clipboardWrites(),
        isEmpty,
        reason: 'OSC 52 must not write the device clipboard',
      );
      // Nothing clipboard-related at all should have been invoked.
      expect(
        platformCalls.where((call) => call.method.startsWith('Clipboard.')),
        isEmpty,
        reason: 'OSC 52 write must trigger no clipboard channel activity',
      );
      // A clipboard-write OSC also must not generate any outbound reply.
      expect(outputs, isEmpty, reason: 'OSC 52 write must produce no reply');
    });

    test('clipboard-read/query sequence returns nothing to the remote', () {
      final outputs = <String>[];
      final terminal = Terminal(onOutput: outputs.add);

      // The "?" payload is the OSC 52 query form that a real terminal would
      // answer with the base64-encoded clipboard contents.
      const querySequence = '\x1b]52;c;?\x07';

      expect(() => terminal.write(querySequence), returnsNormally);

      // No OSC 52 response may be emitted back to the peer.
      expect(
        outputs.any((chunk) => chunk.contains(']52')),
        isFalse,
        reason: 'OSC 52 query must not be answered with an OSC 52 reply',
      );
      // Strongest form of the no-exfiltration claim: the remote gets nothing.
      expect(
        outputs,
        isEmpty,
        reason: 'OSC 52 query must produce no outbound data',
      );
      // The device clipboard must not even be read in response to the query.
      expect(
        clipboardReads(),
        isEmpty,
        reason: 'OSC 52 query must not read the device clipboard',
      );
    });

    test('normal OSC 0 title sequence is handled without clipboard access', () {
      final outputs = <String>[];
      final titles = <String>[];
      final terminal = Terminal(
        onOutput: outputs.add,
        onTitleChange: titles.add,
      );

      // Sanity check that the guard is specific to OSC 52 and does not simply
      // swallow every OSC: a benign title sequence is still processed normally.
      const titleSequence = '\x1b]0;hello\x07';

      expect(() => terminal.write(titleSequence), returnsNormally);

      expect(titles, contains('hello'));
      expect(
        platformCalls.where((call) => call.method.startsWith('Clipboard.')),
        isEmpty,
        reason: 'A title OSC must never touch the clipboard',
      );
      expect(outputs, isEmpty, reason: 'A title OSC must produce no reply');
    });
  });
}
