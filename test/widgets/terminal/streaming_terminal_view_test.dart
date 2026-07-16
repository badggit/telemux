import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/widgets/terminal/streaming_terminal_view.dart';
import 'package:xterm/xterm.dart';

void main() {
  group('StreamingTerminalView', () {
    testWidgets('terminal replacement clears selection and re-arms resize', (
      WidgetTester tester,
    ) async {
      final Terminal first = Terminal();
      final Terminal second = Terminal();
      final TerminalController terminalController = TerminalController();
      final ScrollController scrollController = ScrollController();
      final List<(int, int)> initialResizes = <(int, int)>[];

      await tester.pumpWidget(
        _app(
          terminal: first,
          terminalController: terminalController,
          scrollController: scrollController,
          onInitialViewportResize: (int cols, int rows) {
            initialResizes.add((cols, rows));
          },
        ),
      );
      await tester.pump();
      terminalController.setSelection(
        first.buffer.createAnchor(0, 0),
        first.buffer.createAnchor(1, 0),
      );
      expect(terminalController.selection, isNotNull);
      expect(initialResizes, hasLength(1));

      await tester.pumpWidget(
        _app(
          terminal: second,
          terminalController: terminalController,
          scrollController: scrollController,
          onInitialViewportResize: (int cols, int rows) {
            initialResizes.add((cols, rows));
          },
        ),
      );
      await tester.pump();

      expect(terminalController.selection, isNull);
      expect(initialResizes, hasLength(2));
      expect(
        initialResizes.every(
          ((int, int) resize) => resize.$1 > 0 && resize.$2 > 0,
        ),
        isTrue,
      );

      await tester.pumpWidget(const SizedBox());
      terminalController.dispose();
      scrollController.dispose();
    });

    testWidgets(
      'stale post-frame resize is dropped after terminal replacement',
      (WidgetTester tester) async {
        final TerminalController terminalController = TerminalController();
        final ScrollController scrollController = ScrollController();
        final List<(int, int)> initialResizes = <(int, int)>[];

        await tester.pumpWidget(
          _app(
            terminal: Terminal(),
            terminalController: terminalController,
            scrollController: scrollController,
          ),
        );

        final TestWidgetsFlutterBinding binding = tester.binding;
        final Widget staleTree = binding.wrapWithDefaultView(
          _app(
            terminal: Terminal(),
            terminalController: terminalController,
            scrollController: scrollController,
            onInitialViewportResize: (int cols, int rows) {
              initialResizes.add((cols, rows));
            },
          ),
        );
        binding.attachRootWidget(staleTree);
        binding.drawFrame();
        expect(initialResizes, isEmpty);

        final Widget currentTree = binding.wrapWithDefaultView(
          _app(
            terminal: Terminal(),
            terminalController: terminalController,
            scrollController: scrollController,
            onInitialViewportResize: (int cols, int rows) {
              initialResizes.add((cols, rows));
            },
          ),
        );
        binding.attachRootWidget(currentTree);
        binding.drawFrame();
        expect(initialResizes, isEmpty);

        await tester.pump();
        expect(initialResizes, hasLength(1));

        await tester.pumpWidget(const SizedBox());
        terminalController.dispose();
        scrollController.dispose();
      },
    );

    testWidgets('a finger drag scrolls normal-buffer terminal history', (
      WidgetTester tester,
    ) async {
      final Terminal terminal = Terminal();
      final TerminalController terminalController = TerminalController();
      final ScrollController scrollController = ScrollController();
      var alternateScrollCount = 0;
      addTearDown(terminalController.dispose);
      addTearDown(scrollController.dispose);
      terminal.write(
        List<String>.generate(120, (int index) => 'line-$index').join('\r\n'),
      );

      await tester.pumpWidget(
        _app(
          terminal: terminal,
          terminalController: terminalController,
          scrollController: scrollController,
          onAlternateBufferScroll: (double deltaPixels) {
            alternateScrollCount += 1;
          },
        ),
      );
      await tester.pump();

      final ScrollPosition position = scrollController.position;
      expect(position.maxScrollExtent, greaterThan(0));
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
      final double before = position.pixels;

      await tester.drag(
        find.byKey(const ValueKey<String>('streaming-terminal-touch-scroll')),
        const Offset(0, 120),
      );
      await tester.pump();

      expect(position.pixels, lessThan(before));
      expect(alternateScrollCount, 0);
    });

    testWidgets(
      'plain-shell alternate buffer does not receive tmux scrolling',
      (WidgetTester tester) async {
        final Terminal terminal = Terminal()..useAltBuffer();
        final TerminalController terminalController = TerminalController();
        final ScrollController scrollController = ScrollController();
        addTearDown(terminalController.dispose);
        addTearDown(scrollController.dispose);

        await tester.pumpWidget(
          _app(
            terminal: terminal,
            terminalController: terminalController,
            scrollController: scrollController,
          ),
        );
        await tester.pump();

        expect(
          find.byKey(
            const ValueKey<String>('streaming-terminal-alternate-touch-scroll'),
          ),
          findsNothing,
        );
        expect(
          tester.widget<TerminalView>(find.byType(TerminalView)).simulateScroll,
          isTrue,
        );
      },
    );

    testWidgets(
      'pane-targeted alternate buffer forwards vertical drag callback',
      (WidgetTester tester) async {
        final Terminal terminal = Terminal()..useAltBuffer();
        final TerminalController terminalController = TerminalController();
        final ScrollController scrollController = ScrollController();
        final List<double> alternateDeltas = <double>[];
        addTearDown(terminalController.dispose);
        addTearDown(scrollController.dispose);

        await tester.pumpWidget(
          _app(
            terminal: terminal,
            terminalController: terminalController,
            scrollController: scrollController,
            onAlternateBufferScroll: alternateDeltas.add,
          ),
        );
        await tester.pump();

        expect(
          tester.widget<TerminalView>(find.byType(TerminalView)).simulateScroll,
          isFalse,
        );

        await tester.drag(
          find.byKey(
            const ValueKey<String>('streaming-terminal-alternate-touch-scroll'),
          ),
          const Offset(0, -120),
        );
        await tester.pump();

        expect(alternateDeltas, isNotEmpty);
        expect(alternateDeltas.every((double delta) => delta < 0), isTrue);
      },
    );
  });
}

Widget _app({
  required Terminal terminal,
  required TerminalController terminalController,
  required ScrollController scrollController,
  void Function(int cols, int rows)? onInitialViewportResize,
  void Function(double deltaPixels)? onAlternateBufferScroll,
}) {
  return MaterialApp(
    home: SizedBox(
      width: 400,
      height: 240,
      child: StreamingTerminalView(
        terminal: terminal,
        controller: terminalController,
        scrollController: scrollController,
        onInitialViewportResize: onInitialViewportResize,
        onAlternateBufferScroll: onAlternateBufferScroll,
      ),
    ),
  );
}
