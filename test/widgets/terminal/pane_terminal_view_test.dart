import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/tmux/tmux_parser.dart';
import 'package:telemux/widgets/terminal/pane_terminal_view.dart';
import 'package:telemux/widgets/terminal/terminal_follow_controller.dart';

const ValueKey<String> _scrollKey = ValueKey<String>(
  'pane-terminal-view-scroll',
);
const ValueKey<String> _jumpButtonKey = ValueKey<String>(
  'terminal-jump-to-bottom-button',
);

void main() {
  group('PaneTerminalView', () {
    testWidgets('renders a dark terminal surface and empty state', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(const _TerminalHost(content: null));

      final DecoratedBox surface = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey<String>('pane-terminal-view-surface')),
      );
      final BoxDecoration decoration = surface.decoration as BoxDecoration;

      expect(decoration.color, const Color(0xFF05070A));
      expect(find.text('No terminal output'), findsOneWidget);
    });

    testWidgets('shows generic failure without terminal payload', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const _TerminalHost(
          content: TmuxPaneContent(
            rawText: 'secret token from /home/me',
            plainText: 'secret token from /home/me',
            lines: <String>['secret token from /home/me'],
            hasAnsiCodes: false,
          ),
          hasFailure: true,
        ),
      );

      expect(find.text('Terminal output unavailable'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      expect(find.textContaining('/home/me'), findsNothing);
    });

    testWidgets('renders ANSI content as styled spans', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const _TerminalHost(
          content: TmuxPaneContent(
            rawText: 'plain \x1B[1;31mred\x1B[0m',
            plainText: 'plain red',
            lines: <String>['plain red'],
            hasAnsiCodes: true,
          ),
        ),
      );

      expect(find.textContaining('\x1B'), findsNothing);

      final SelectableText text = tester.widget<SelectableText>(
        find.byType(SelectableText),
      );
      final TextSpan span = text.textSpan!;
      final List<InlineSpan> children = span.children ?? <InlineSpan>[];
      final TextSpan redSpan = children[1] as TextSpan;

      expect(text.data, isNull);
      expect(span.toPlainText(), 'plain red');
      expect(redSpan.text, 'red');
      expect(redSpan.style?.color, const Color(0xFFCD3131));
      expect(redSpan.style?.fontWeight, FontWeight.bold);
    });

    testWidgets('bounds content to the latest visible lines', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _TerminalHost(content: _contentWithLines(12), maxLineCount: 3),
      );

      final SelectableText text = tester.widget<SelectableText>(
        find.byType(SelectableText),
      );

      expect(text.data, 'line-9\nline-10\nline-11');
      expect(find.textContaining('line-0'), findsNothing);
    });

    testWidgets('reports the bounded terminal grid after layout', (
      WidgetTester tester,
    ) async {
      final List<({int cols, int rows})> measurements =
          <({int cols, int rows})>[];

      await tester.pumpWidget(
        _TerminalHost(
          content: _contentWithLines(2),
          height: 420,
          onViewportChanged: (int cols, int rows) {
            measurements.add((cols: cols, rows: rows));
          },
        ),
      );
      await tester.pump();

      expect(measurements, hasLength(1));
      expect(measurements.single.cols, greaterThan(0));
      expect(measurements.single.rows, greaterThan(0));

      await tester.pumpWidget(
        _TerminalHost(
          content: _contentWithLines(2),
          height: 220,
          onViewportChanged: (int cols, int rows) {
            measurements.add((cols: cols, rows: rows));
          },
        ),
      );
      await tester.pump();

      expect(measurements, hasLength(2));
      expect(measurements.last.cols, measurements.first.cols);
      expect(measurements.last.rows, lessThan(measurements.first.rows));
    });

    testWidgets('keeps long terminal output scrolled to the bottom', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _TerminalHost(content: _contentWithLines(140), height: 180),
      );
      await tester.pump();

      final ScrollPosition position = _readPosition(tester);

      expect(position.maxScrollExtent, greaterThan(0));
      expect(position.pixels, closeTo(position.maxScrollExtent, 0.1));
    });

    testWidgets('does not yank a paused reader to the bottom on updates', (
      WidgetTester tester,
    ) async {
      final TerminalFollowController controller = TerminalFollowController()
        ..noteUserPosition(atBottom: false);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _TerminalHost(
          content: _contentWithLines(140),
          height: 180,
          followController: controller,
        ),
      );
      await tester.pump();

      final ScrollPosition position = _readPosition(tester);
      expect(position.maxScrollExtent, greaterThan(0));
      expect(position.pixels, lessThan(position.maxScrollExtent - 1));
      expect(find.byKey(_jumpButtonKey), findsOneWidget);
    });

    testWidgets('jump-to-bottom button snaps to tail and hides itself', (
      WidgetTester tester,
    ) async {
      final TerminalFollowController controller = TerminalFollowController()
        ..noteUserPosition(atBottom: false);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _TerminalHost(
          content: _contentWithLines(140),
          height: 180,
          followController: controller,
        ),
      );
      await tester.pump();

      expect(find.byKey(_jumpButtonKey), findsOneWidget);
      await tester.tap(find.byKey(_jumpButtonKey));
      await tester.pumpAndSettle();

      final ScrollPosition position = _readPosition(tester);
      expect(position.pixels, closeTo(position.maxScrollExtent, 0.1));
      expect(find.byKey(_jumpButtonKey), findsNothing);
      expect(controller.following, isTrue);
    });

    testWidgets('a user drag toggles follow/paused both ways', (
      WidgetTester tester,
    ) async {
      final TerminalFollowController controller = TerminalFollowController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _TerminalHost(
          content: _contentWithLines(140),
          height: 180,
          followController: controller,
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.following, isTrue);
      expect(find.byKey(_jumpButtonKey), findsNothing);

      await tester.drag(find.byKey(_scrollKey), const Offset(0, 120));
      await tester.pumpAndSettle();
      expect(controller.following, isFalse);
      expect(find.byKey(_jumpButtonKey), findsOneWidget);

      await tester.drag(find.byKey(_scrollKey), const Offset(0, -3000));
      await tester.pumpAndSettle();
      expect(controller.following, isTrue);
      expect(find.byKey(_jumpButtonKey), findsNothing);
    });

    testWidgets('a user fling reaching tail resumes following and hides jump', (
      WidgetTester tester,
    ) async {
      final TerminalFollowController controller = TerminalFollowController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _TerminalHost(
          content: _contentWithLines(240),
          height: 180,
          followController: controller,
        ),
      );
      await tester.pumpAndSettle();

      await tester.drag(find.byKey(_scrollKey), const Offset(0, 300));
      await tester.pumpAndSettle();
      expect(controller.following, isFalse);
      expect(find.byKey(_jumpButtonKey), findsOneWidget);

      await tester.fling(find.byKey(_scrollKey), const Offset(0, -1800), 5000);
      await tester.pumpAndSettle();

      final ScrollPosition position = _readPosition(tester);
      expect(position.pixels, closeTo(position.maxScrollExtent, 0.1));
      expect(controller.following, isTrue);
      expect(find.byKey(_jumpButtonKey), findsNothing);
    });

    testWidgets('a programmatic resume from paused returns to tail', (
      WidgetTester tester,
    ) async {
      final TerminalFollowController controller = TerminalFollowController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _TerminalHost(
          content: _contentWithLines(140),
          height: 180,
          followController: controller,
        ),
      );
      await tester.pumpAndSettle();

      await tester.drag(find.byKey(_scrollKey), const Offset(0, 180));
      await tester.pumpAndSettle();
      expect(controller.following, isFalse);
      expect(find.byKey(_jumpButtonKey), findsOneWidget);

      controller.requestResume();
      await tester.pumpAndSettle();

      final ScrollPosition position = _readPosition(tester);
      expect(position.pixels, closeTo(position.maxScrollExtent, 0.1));
      expect(controller.following, isTrue);
      expect(find.byKey(_jumpButtonKey), findsNothing);
    });

    testWidgets('programmatic scroll-to-bottom never flips into paused', (
      WidgetTester tester,
    ) async {
      final TerminalFollowController controller = TerminalFollowController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _TerminalHost(
          content: _contentWithLines(140),
          height: 180,
          followController: controller,
        ),
      );
      await tester.pump();

      for (int extra = 1; extra <= 3; extra++) {
        await tester.pumpWidget(
          _TerminalHost(
            content: _contentWithLines(140 + extra),
            height: 180,
            followController: controller,
          ),
        );
        await tester.pump();
      }

      expect(controller.following, isTrue);
      expect(find.byKey(_jumpButtonKey), findsNothing);
    });

    testWidgets('paused offset compensates for a trimmed top prefix', (
      WidgetTester tester,
    ) async {
      final TerminalFollowController controller = TerminalFollowController()
        ..noteUserPosition(atBottom: false);
      addTearDown(controller.dispose);

      final TmuxPaneContent oldContent = _contentWithLines(140);
      await tester.pumpWidget(
        _TerminalHost(
          content: oldContent,
          height: 180,
          followController: controller,
        ),
      );
      await tester.pump();

      final ScrollPosition position = _readPosition(tester);
      position.jumpTo(500);
      await tester.pump();
      final double before = position.pixels;
      expect(before, closeTo(500, 0.1));

      const int dropped = 5;
      final List<String> newLines = <String>[
        ...oldContent.lines.sublist(dropped),
        'line-140',
        'line-141',
        'line-142',
        'line-143',
        'line-144',
      ];
      await tester.pumpWidget(
        _TerminalHost(
          content: _contentFromLines(newLines),
          height: 180,
          followController: controller,
        ),
      );
      await tester.pump();

      final ScrollPosition after = _readPosition(tester);
      expect(after.pixels, lessThan(before));
      expect(after.pixels, isNot(closeTo(after.maxScrollExtent, 0.1)));
      expect(controller.following, isFalse);
    });

    testWidgets('paused offset is held when the shift is inconclusive', (
      WidgetTester tester,
    ) async {
      final TerminalFollowController controller = TerminalFollowController()
        ..noteUserPosition(atBottom: false);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        _TerminalHost(
          content: _contentWithLines(140),
          height: 180,
          followController: controller,
        ),
      );
      await tester.pump();

      final ScrollPosition position = _readPosition(tester);
      position.jumpTo(500);
      await tester.pump();
      final double before = position.pixels;

      final List<String> unrelated = List<String>.generate(
        140,
        (int index) => 'x-$index',
      );
      await tester.pumpWidget(
        _TerminalHost(
          content: _contentFromLines(unrelated),
          height: 180,
          followController: controller,
        ),
      );
      await tester.pump();

      final ScrollPosition after = _readPosition(tester);
      expect(after.pixels, closeTo(before, 0.1));
      expect(after.pixels, isNot(closeTo(after.maxScrollExtent, 0.1)));
    });

    testWidgets('scales the terminal text style by fontScale', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _TerminalHost(content: _contentWithLines(3), fontScale: 1.5),
      );
      await tester.pump();

      final Element element = tester.element(find.byType(SelectableText));
      final double? baseSize = Theme.of(element).textTheme.bodySmall?.fontSize;
      final SelectableText text = tester.widget<SelectableText>(
        find.byType(SelectableText),
      );

      expect(text.style?.fontSize, closeTo((baseSize ?? 12) * 1.5, 0.01));
    });

    testWidgets('reuses the rendered text widget for identical content', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(_TerminalHost(content: _contentWithLines(3)));
      await tester.pump();
      final SelectableText first = tester.widget<SelectableText>(
        find.byType(SelectableText),
      );

      await tester.pumpWidget(_TerminalHost(content: _contentWithLines(3)));
      await tester.pump();
      final SelectableText second = tester.widget<SelectableText>(
        find.byType(SelectableText),
      );

      expect(identical(first, second), isTrue);
    });
  });
}

ScrollPosition _readPosition(WidgetTester tester) {
  final SingleChildScrollView scrollView = tester.widget<SingleChildScrollView>(
    find.byKey(_scrollKey),
  );
  return scrollView.controller!.position;
}

TmuxPaneContent _contentWithLines(int count) {
  final List<String> lines = List<String>.generate(count, (int index) {
    return 'line-$index';
  });
  return _contentFromLines(lines);
}

TmuxPaneContent _contentFromLines(List<String> lines) {
  final String text = lines.join('\n');
  return TmuxPaneContent(
    rawText: text,
    plainText: text,
    lines: lines,
    hasAnsiCodes: false,
  );
}

class _TerminalHost extends StatelessWidget {
  const _TerminalHost({
    required this.content,
    this.hasFailure = false,
    this.maxLineCount = 1000,
    this.height = 420,
    this.fontScale = 1.0,
    this.followController,
    this.onViewportChanged,
  });

  final TmuxPaneContent? content;
  final bool hasFailure;
  final int maxLineCount;
  final double height;
  final double fontScale;
  final TerminalFollowController? followController;
  final void Function(int cols, int rows)? onViewportChanged;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 420,
          height: height,
          child: PaneTerminalView(
            content: content,
            hasFailure: hasFailure,
            maxLineCount: maxLineCount,
            fontScale: fontScale,
            followController: followController,
            onViewportChanged: onViewportChanged,
          ),
        ),
      ),
    );
  }
}
