import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/terminal/ansi_parser.dart';

void main() {
  group('AnsiParser', () {
    test('parses basic styles and reset', () {
      final List<AnsiSegment> segments = AnsiParser().parse(
        'a\x1B[1;2;3;4;7;31;44mstyled\x1B[0mplain',
      );

      expect(segments, hasLength(3));
      expect(segments[0].text, 'a');
      expect(segments[1].text, 'styled');
      expect(segments[1].style.bold, isTrue);
      expect(segments[1].style.dim, isTrue);
      expect(segments[1].style.italic, isTrue);
      expect(segments[1].style.underline, isTrue);
      expect(segments[1].style.inverse, isTrue);
      expect(segments[1].style.foreground, const Color(0xFFCD3131));
      expect(segments[1].style.background, const Color(0xFF2472C8));
      expect(segments[2].style, same(AnsiStyle.plain));
    });

    test('empty sgr and selective reset codes clear active style', () {
      final List<AnsiSegment> emptyResetSegments = const AnsiParser().parse(
        '\x1B[31mred\x1B[mplain',
      );

      expect(emptyResetSegments, hasLength(2));
      expect(emptyResetSegments[0].style.foreground, const Color(0xFFCD3131));
      expect(emptyResetSegments[1].text, 'plain');
      expect(emptyResetSegments[1].style, same(AnsiStyle.plain));

      final List<AnsiSegment> selectiveResetSegments = const AnsiParser().parse(
        '\x1B[1;2;3;4;7;31;44mstyled'
        '\x1B[22;23;24;27;39;49mplain',
      );

      expect(selectiveResetSegments, hasLength(2));
      expect(selectiveResetSegments[0].style.bold, isTrue);
      expect(selectiveResetSegments[0].style.dim, isTrue);
      expect(selectiveResetSegments[0].style.italic, isTrue);
      expect(selectiveResetSegments[0].style.underline, isTrue);
      expect(selectiveResetSegments[0].style.inverse, isTrue);
      expect(selectiveResetSegments[0].style.foreground, isNotNull);
      expect(selectiveResetSegments[0].style.background, isNotNull);
      expect(selectiveResetSegments[1].text, 'plain');
      expect(selectiveResetSegments[1].style, same(AnsiStyle.plain));
    });

    test('parses bright foreground and background colors', () {
      final List<AnsiSegment> segments = AnsiParser().parse(
        '\x1B[91;104mbright',
      );

      expect(segments.single.style.foreground, const Color(0xFFF14C4C));
      expect(segments.single.style.background, const Color(0xFF3B8EEA));
    });

    test('parses 256 color foreground and background', () {
      final List<AnsiSegment> segments = AnsiParser().parse(
        '\x1B[38;5;196;48;5;232mcolor',
      );

      expect(segments.single.style.foreground, const Color(0xFFFF0000));
      expect(segments.single.style.background, const Color(0xFF080808));
    });

    test('parses truecolor foreground and background', () {
      final List<AnsiSegment> segments = AnsiParser().parse(
        '\x1B[38;2;12;34;56;48;2;200;210;220mtrue',
      );

      expect(segments.single.style.foreground, const Color(0xFF0C2238));
      expect(segments.single.style.background, const Color(0xFFC8D2DC));
    });

    test('builds text spans from parsed segments', () {
      const TextStyle baseStyle = TextStyle(fontFamily: 'monospace');
      final TextSpan span = AnsiParser().parseTextSpan(
        '\x1B[32mok',
        style: baseStyle,
      );

      expect(span.style, baseStyle);
      expect(span.children, isNotNull);
      expect(span.children, hasLength(1));
    });

    test('omits unsupported csi escapes without changing active style', () {
      final List<AnsiSegment> segments = const AnsiParser().parse(
        'a\x1B[31mred\x1B[Kstill-red\x1B[0mplain\x1B[?25l',
      );

      expect(
        segments.map((AnsiSegment segment) => segment.text).join(),
        'aredstill-redplain',
      );
      expect(segments[1].style.foreground, const Color(0xFFCD3131));
      expect(segments[2].style.foreground, const Color(0xFFCD3131));
      expect(segments.last.style, same(AnsiStyle.plain));
      for (final AnsiSegment segment in segments) {
        expect(segment.text, isNot(contains('\x1B')));
      }
    });

    test('malformed sgr text does not produce payload-bearing exceptions', () {
      const String terminalText = 'terminal-output';
      Object? caughtError;

      try {
        const AnsiParser().parse('safe\x1B[?25m$terminalText');
      } on Object catch (error) {
        caughtError = error;
      }

      if (caughtError != null) {
        expect(caughtError.toString(), isNot(contains(terminalText)));
      }
      expect(caughtError, isNull);
    });

    group('segment cap', () {
      const int escapeCount = 25000;
      final String escapeDenseInput = '\x1B[31mx' * escapeCount;

      test('caps the segment count an escape-dense capture can produce', () {
        final List<AnsiSegment> segments = const AnsiParser().parse(
          escapeDenseInput,
        );

        expect(segments, hasLength(AnsiParser.maxSegments + 1));
      });

      test('keeps every character of an escape-dense capture', () {
        final List<AnsiSegment> segments = const AnsiParser().parse(
          escapeDenseInput,
        );

        expect(
          segments.map((AnsiSegment segment) => segment.text).join(),
          'x' * escapeCount,
        );
      });

      test('emits the capped remainder as a single plain segment', () {
        final List<AnsiSegment> segments = const AnsiParser().parse(
          escapeDenseInput,
        );

        expect(segments.last.style, same(AnsiStyle.plain));
        expect(segments.last.style.foreground, isNull);
        expect(segments.last.text.length, greaterThan(1));
      });

      test('never emits escape bytes below or above the cap', () {
        final List<AnsiSegment> belowCap = const AnsiParser().parse(
          '\x1B[31mred\x1B[0mplain',
        );
        final List<AnsiSegment> aboveCap = const AnsiParser().parse(
          escapeDenseInput,
        );

        for (final AnsiSegment segment in belowCap) {
          expect(segment.text, isNot(contains('\x1B')));
        }
        for (final AnsiSegment segment in aboveCap) {
          expect(segment.text, isNot(contains('\x1B')));
        }
      });

      test('keeps the trailing style when the cap is reached but not crossed',
          () {
        // Exactly maxSegments segments come out of the loop here, so the
        // remainder was never cut and must keep the style parsing ended on.
        final String input =
            '${'\x1B[31mx' * (AnsiParser.maxSegments + 1)}trailing';

        final List<AnsiSegment> segments = const AnsiParser().parse(input);

        expect(segments, hasLength(AnsiParser.maxSegments + 1));
        expect(segments.last.text, 'xtrailing');
        expect(segments.last.style.foreground, const Color(0xFFCD3131));
      });

      test('strips stray escape bytes from the capped remainder', () {
        // A lone ESC that is not part of a CSI sequence lands in the tail past
        // the cap; the capped remainder must drop it the way the styled path
        // drops its escapes, so no control byte survives into the output.
        final String input = '$escapeDenseInput\x1Bplain\x1B\x1B[31mmore\x1B';

        final List<AnsiSegment> segments = const AnsiParser().parse(input);

        for (final AnsiSegment segment in segments) {
          expect(segment.text, isNot(contains('\x1B')));
        }
        expect(segments.last.text, contains('plain'));
        expect(segments.last.text, contains('more'));
      });
    });
  });
}
