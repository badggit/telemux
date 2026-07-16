import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/tmux/tmux_parser.dart';

void main() {
  group('TmuxParser', () {
    test('parses a full session tree and ignores malformed rows', () {
      final List<TmuxSession> sessions = TmuxParser.parseFullTree(
        'main\t\$0\t1\t@1\tshell\t1\t2\t0\t%1\t1\t120\t32\n'
        'main\t\$0\t1\t@1\tshell\t1\t2\t1\t%2\t0\t120\t32\n'
        'malformed\n',
      );

      expect(sessions, hasLength(1));
      expect(sessions.single.name, 'main');
      expect(sessions.single.windows, hasLength(1));
      expect(sessions.single.windows.single.index, 1);
      expect(sessions.single.windows.single.panes, hasLength(2));
      expect(sessions.single.windows.single.panes.first.id, '%1');
      expect(sessions.single.windows.single.panes.last.id, '%2');
      expect(sessions.single.windows.single.panes.first.width, 120);
      expect(sessions.single.windows.single.panes.first.height, 32);
    });

    test('skips a row carrying more fields than the format requests', () {
      final List<TmuxSession> sessions = TmuxParser.parseFullTree(
        'main\t\$0\t1\t@1\tshell\t1\t2\t0\t%1\t1\t120\t32\textra\n',
      );

      expect(sessions, isEmpty);
    });

    test('keeps a window whose name carries the old delimiter sequence', () {
      // tmux escapes control characters but not ordinary punctuation, so a
      // window name can still arrive carrying '|||'. Once the delimiter is a
      // byte no requested field can hold, that sequence is inert data rather
      // than extra fields that would drop the pane, its window and its session
      // out of the UI.
      final List<TmuxSession> sessions = TmuxParser.parseFullTree(
        '${_fullPaneRow(windowName: 'wo|||rk')}\n',
      );

      expect(sessions, hasLength(1));
      expect(sessions.single.windows, hasLength(1));
      expect(sessions.single.windows.single.panes, hasLength(1));
      expect(sessions.single.windows.single.name, 'wo|||rk');
    });

    test('keeps a session name carrying tmux escaped newline form', () {
      // tmux emits a newline inside a session name as the two literal
      // characters backslash and 'n', which cannot split a row. This pin passes
      // both before and after the delimiter move: it guards existing behaviour
      // against a future regression, it does not fix anything.
      final List<TmuxSession> sessions = TmuxParser.parseFullTree(
        '${_fullPaneRow(sessionName: r'ma\nin')}\n',
      );

      expect(sessions, hasLength(1));
      expect(sessions.single.name, r'ma\nin');
      expect(sessions.single.windows.single.panes, hasLength(1));
    });

    test('strips ansi codes and parses pane content', () {
      const String output = 'plain \x1B[31mred\x1B[0m\nnext\n';
      final TmuxPaneContent content = TmuxParser.parsePaneContent(output);

      expect(TmuxParser.stripAnsiCodes(output), 'plain red\nnext\n');
      expect(content.hasAnsiCodes, isTrue);
      expect(content.lines, <String>['plain red', 'next']);
      expect(content.rawText, output);
    });

    test('stripAnsiCodes removes every escape and keeps printable text', () {
      const String output =
          '\x1B[1;32mok\x1B[0m plain \x1B[31mred\x1B[0m\n\x1B[2Jtail\n';

      expect(TmuxParser.stripAnsiCodes(output), 'ok plain red\ntail\n');
    });

    test('stripAnsiCodes returns escape-free input unchanged', () {
      const String plain = 'no escapes here\nsecond line\n';

      expect(TmuxParser.stripAnsiCodes(plain), plain);
      expect(TmuxParser.stripAnsiCodes(''), '');
    });

    // Pins that the pattern holds no cross-call state: a shared/hoisted RegExp
    // must not let one call's match position leak into the next.
    test('stripAnsiCodes is stable across consecutive and interleaved calls',
        () {
      const String inputA = 'a\x1B[31mred\x1B[0m\n';
      const String inputB = '\x1B[1mb\x1B[0mbold\x1B[32mgreen\x1B[0m\n';

      expect(TmuxParser.stripAnsiCodes(inputA), 'ared\n');
      expect(TmuxParser.stripAnsiCodes(inputA), 'ared\n');

      expect(TmuxParser.stripAnsiCodes(inputB), 'bboldgreen\n');
      expect(TmuxParser.stripAnsiCodes(inputA), 'ared\n');
      expect(TmuxParser.stripAnsiCodes(inputB), 'bboldgreen\n');
    });
  });
}

// Joins the twelve requested fields with the shared delimiter, so a pin feeds a
// row the format really produces rather than one hard-coded to a separator.
String _fullPaneRow({
  String sessionName = 'main',
  String windowName = 'shell',
}) {
  return <String>[
    sessionName,
    r'$0',
    '1',
    '@1',
    windowName,
    '1',
    '1',
    '0',
    '%1',
    '1',
    '120',
    '32',
  ].join(TmuxParser.delimiter);
}
