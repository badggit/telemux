import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/terminal/tmux_pane_content_text_span.dart';
import 'package:telemux/services/tmux/tmux_parser.dart';

void main() {
  group('TmuxPaneContentTextSpanBuilder', () {
    test('builds plain span from parsed lines when no ansi is present', () {
      const TextStyle baseStyle = TextStyle(fontFamily: 'monospace');
      const TmuxPaneContent content = TmuxPaneContent(
        rawText: 'first\nsecond\n',
        plainText: 'first\nsecond\n',
        lines: <String>['first', 'second'],
        hasAnsiCodes: false,
      );

      final TextSpan span = const TmuxPaneContentTextSpanBuilder().build(
        content,
        style: baseStyle,
      );

      expect(span.text, 'first\nsecond');
      expect(span.style, baseStyle);
      expect(span.children, isNull);
    });

    test('builds styled span from ansi raw text', () {
      const TextStyle baseStyle = TextStyle(fontFamily: 'monospace');
      const TmuxPaneContent content = TmuxPaneContent(
        rawText: 'plain \x1B[1;31mred\x1B[0m',
        plainText: 'plain red',
        lines: <String>['plain red'],
        hasAnsiCodes: true,
      );

      final TextSpan span = const TmuxPaneContentTextSpanBuilder().build(
        content,
        style: baseStyle,
      );
      final List<InlineSpan> children = span.children ?? <InlineSpan>[];

      expect(span.style, baseStyle);
      expect(children, hasLength(2));
      expect((children[0] as TextSpan).text, 'plain ');
      expect((children[1] as TextSpan).text, 'red');
      expect((children[1] as TextSpan).style?.fontWeight, FontWeight.bold);
      expect((children[1] as TextSpan).style?.color, const Color(0xFFCD3131));
      for (final InlineSpan child in children) {
        final TextSpan childSpan = child as TextSpan;
        expect(childSpan.text, isNot(contains('\x1B')));
      }
    });

    test('omits unsupported ansi escape text from styled spans', () {
      const TmuxPaneContent content = TmuxPaneContent(
        rawText: 'before\x1B[Kafter',
        plainText: 'beforeafter',
        lines: <String>['beforeafter'],
        hasAnsiCodes: true,
      );

      final TextSpan span = const TmuxPaneContentTextSpanBuilder().build(
        content,
      );
      final String renderedText = (span.children ?? <InlineSpan>[])
          .whereType<TextSpan>()
          .map((TextSpan child) => child.text ?? '')
          .join();

      expect(renderedText, 'beforeafter');
      expect(renderedText, isNot(contains('\x1B')));
    });
  });
}
