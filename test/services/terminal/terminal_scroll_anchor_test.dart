import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/terminal/terminal_scroll_anchor.dart';

void main() {
  group('TerminalScrollAnchor.droppedPrefixLineCount', () {
    const TerminalScrollAnchor anchor = TerminalScrollAnchor();

    test('detects a single dropped leading line', () {
      expect(
        anchor.droppedPrefixLineCount(
          oldLines: <String>['a', 'b', 'c'],
          newLines: <String>['b', 'c', 'd'],
        ),
        1,
      );
    });

    test('returns 0 when no leading lines were dropped', () {
      expect(
        anchor.droppedPrefixLineCount(
          oldLines: <String>['a', 'b', 'c'],
          newLines: <String>['a', 'b', 'c', 'd'],
        ),
        0,
      );
    });

    test('returns null when the buffer fully aged out within the bound', () {
      expect(
        anchor.droppedPrefixLineCount(
          oldLines: <String>['a', 'b', 'c'],
          newLines: <String>['x', 'y', 'z'],
          maxShiftChecked: 2,
        ),
        isNull,
      );
    });

    test('returns null for empty old lines', () {
      expect(
        anchor.droppedPrefixLineCount(
          oldLines: <String>[],
          newLines: <String>['a', 'b'],
        ),
        isNull,
      );
    });

    test('resolves a shift of 3 in a 2000-line buffer quickly', () {
      final List<String> oldLines =
          List<String>.generate(2000, (int index) => 'line-$index');
      final List<String> newLines = <String>[
        ...oldLines.sublist(3),
        'line-2000',
        'line-2001',
        'line-2002',
      ];

      final Stopwatch stopwatch = Stopwatch()..start();
      final int? shift = anchor.droppedPrefixLineCount(
        oldLines: oldLines,
        newLines: newLines,
      );
      stopwatch.stop();

      expect(shift, 3);
      expect(stopwatch.elapsedMilliseconds, lessThan(1000));
    });
  });
}
