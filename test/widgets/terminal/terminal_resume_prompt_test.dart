import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/widgets/terminal/terminal_resume_prompt.dart';

void main() {
  testWidgets('confirms or declines a generic resume offer once', (
    WidgetTester tester,
  ) async {
    int resumes = 0;
    int declines = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: TerminalResumePrompt(
          onResume: () {
            resumes += 1;
          },
          onDecline: () {
            declines += 1;
          },
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey<String>('terminal-resume-confirm')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey<String>('terminal-resume-decline')));
    await tester.pump();

    expect(resumes, 1);
    expect(declines, 1);
    expect(find.textContaining(r'$0'), findsNothing);
    expect(find.textContaining('%3'), findsNothing);
  });

  testWidgets('serializes duplicate resume taps while pending', (
    WidgetTester tester,
  ) async {
    int resumes = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: TerminalResumePrompt(
          isPending: true,
          onResume: () {
            resumes += 1;
          },
          onDecline: () {},
        ),
      ),
    );

    final FilledButton button = tester.widget<FilledButton>(
      find.byKey(const ValueKey<String>('terminal-resume-confirm')),
    );
    expect(button.onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey<String>('terminal-resume-confirm')));
    await tester.pump();
    expect(resumes, 0);
  });

  testWidgets('covers the underlying terminal surface and semantics', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    int underlyingTaps = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              Semantics(
                label: 'Underlying terminal output',
                child: Align(
                  alignment: Alignment.topLeft,
                  child: FilledButton(
                    key: const ValueKey<String>('underlying-terminal-action'),
                    onPressed: () {
                      underlyingTaps += 1;
                    },
                    child: const Text('Underlying terminal output'),
                  ),
                ),
              ),
              TerminalResumePrompt(
                onResume: _ignoreResume,
                onDecline: _ignoreDecline,
              ),
            ],
          ),
        ),
      ),
    );

    final Finder promptBarrier = find.byWidgetPredicate(
      (Widget widget) =>
          widget is ModalBarrier &&
          !widget.dismissible &&
          widget.color == Theme.of(tester.element(find.byType(Scaffold)))
              .colorScheme
              .surface,
      description: 'opaque terminal resume barrier',
    );
    expect(promptBarrier, findsOneWidget);
    final ModalBarrier barrier = tester.widget<ModalBarrier>(
      promptBarrier,
    );
    expect(
      barrier.color,
      Theme.of(tester.element(find.byType(Scaffold))).colorScheme.surface,
    );
    expect(find.bySemanticsLabel('Underlying terminal output'), findsNothing);
    expect(
      find.bySemanticsLabel('Resume terminal confirmation'),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('underlying-terminal-action')),
      warnIfMissed: false,
    );
    await tester.pump();

    expect(underlyingTaps, 0);
    semantics.dispose();
  });
}

void _ignoreResume() {}

void _ignoreDecline() {}
