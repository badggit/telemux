import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/tmux/tmux_parser.dart';
import 'package:telemux/widgets/terminal/pane_capture_view.dart';

void main() {
  group('PaneCaptureView', () {
    testWidgets('shows select-pane state', (WidgetTester tester) async {
      await tester.pumpWidget(
        _CaptureHost(
          content: null,
          hasSelectedPane: false,
          isCapturing: false,
          hasFailure: false,
        ),
      );

      expect(find.text('Select a pane'), findsOneWidget);
    });

    testWidgets('shows sanitized failure state', (WidgetTester tester) async {
      await tester.pumpWidget(
        const _CaptureHost(
          content: TmuxPaneContent(
            rawText: 'secret terminal payload',
            plainText: 'secret terminal payload',
            lines: <String>['secret terminal payload'],
            hasAnsiCodes: false,
          ),
          hasSelectedPane: true,
          isCapturing: false,
          hasFailure: true,
        ),
      );

      expect(find.text('Pane capture unavailable'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
    });

    testWidgets('renders plain captured content as before',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const _CaptureHost(
          content: TmuxPaneContent(
            rawText: 'first\nsecond\n',
            plainText: 'first\nsecond\n',
            lines: <String>['first', 'second'],
            hasAnsiCodes: false,
          ),
          hasSelectedPane: true,
          isCapturing: false,
          hasFailure: false,
        ),
      );

      expect(find.text('first\nsecond'), findsOneWidget);
      final SelectableText text = tester.widget<SelectableText>(
        find.byType(SelectableText),
      );
      expect(text.data, 'first\nsecond');
      expect(text.textSpan, isNull);
    });

    testWidgets('renders ANSI red bold content as styled span',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const _CaptureHost(
          content: TmuxPaneContent(
            rawText: '\x1B[1;31mred\x1B[0m plain',
            plainText: 'red plain',
            lines: <String>['red plain'],
            hasAnsiCodes: true,
          ),
          hasSelectedPane: true,
          isCapturing: false,
          hasFailure: false,
        ),
      );

      expect(find.textContaining('\x1B'), findsNothing);

      final SelectableText text = tester.widget<SelectableText>(
        find.byType(SelectableText),
      );
      final TextSpan span = text.textSpan!;
      final List<InlineSpan> children = span.children ?? <InlineSpan>[];
      final TextSpan redSpan = children[0] as TextSpan;
      final TextSpan plainSpan = children[1] as TextSpan;

      expect(text.data, isNull);
      expect(span.toPlainText(), 'red plain');
      expect(children, hasLength(2));
      expect(redSpan.text, 'red');
      expect(redSpan.style?.color, const Color(0xFFCD3131));
      expect(redSpan.style?.fontWeight, FontWeight.bold);
      expect(plainSpan.text, ' plain');
      expect(plainSpan.style?.color, isNull);
      expect(plainSpan.style?.fontWeight, FontWeight.normal);
    });

    testWidgets('falls back to plain rendering when content has no ANSI codes',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        const _CaptureHost(
          content: TmuxPaneContent(
            rawText: '[31m literal text',
            plainText: '[31m literal text',
            lines: <String>['[31m literal text'],
            hasAnsiCodes: false,
          ),
          hasSelectedPane: true,
          isCapturing: false,
          hasFailure: false,
        ),
      );

      final SelectableText text = tester.widget<SelectableText>(
        find.byType(SelectableText),
      );

      expect(find.text('[31m literal text'), findsOneWidget);
      expect(text.data, '[31m literal text');
      expect(text.textSpan, isNull);
    });

    testWidgets('scrolls captured preview to the bottom',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        _CaptureHost(
          content: _contentWithLines(140),
          hasSelectedPane: true,
          isCapturing: false,
          hasFailure: false,
        ),
      );
      await tester.pump();

      final SingleChildScrollView scrollView =
          tester.widget<SingleChildScrollView>(
        find.byType(SingleChildScrollView),
      );
      final ScrollPosition position = scrollView.controller!.position;

      expect(position.maxScrollExtent, greaterThan(0));
      expect(
        position.pixels,
        closeTo(position.maxScrollExtent, 0.1),
      );
    });
  });
}

TmuxPaneContent _contentWithLines(int count) {
  final List<String> lines = List<String>.generate(count, (int index) {
    return 'line-$index';
  });
  final String text = lines.join('\n');

  return TmuxPaneContent(
    rawText: text,
    plainText: text,
    lines: lines,
    hasAnsiCodes: false,
  );
}

class _CaptureHost extends StatelessWidget {
  const _CaptureHost({
    required this.content,
    required this.hasSelectedPane,
    required this.isCapturing,
    required this.hasFailure,
  });

  final TmuxPaneContent? content;
  final bool hasSelectedPane;
  final bool isCapturing;
  final bool hasFailure;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 420,
          height: 640,
          child: PaneCaptureView(
            content: content,
            hasSelectedPane: hasSelectedPane,
            isCapturing: isCapturing,
            hasFailure: hasFailure,
            onCapture: () {},
          ),
        ),
      ),
    );
  }
}
