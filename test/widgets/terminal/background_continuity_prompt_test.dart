import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/widgets/terminal/background_continuity_prompt.dart';

void main() {
  testWidgets('explains the visible notification requirement before actions', (
    WidgetTester tester,
  ) async {
    int requests = 0;
    int foregroundOnly = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: BackgroundContinuityPrompt(
          onEnableNotifications: () {
            requests += 1;
          },
          onContinueWithoutBackground: () {
            foregroundOnly += 1;
          },
        ),
      ),
    );

    expect(
      find.textContaining('visible notification'),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('background-continuity-enable')),
    );
    await tester.tap(
      find.byKey(
        const ValueKey<String>('background-continuity-foreground-only'),
      ),
    );
    await tester.pump();

    expect(requests, 1);
    expect(foregroundOnly, 1);
  });

  testWidgets('does not allow a duplicate permission request while pending', (
    WidgetTester tester,
  ) async {
    int requests = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: BackgroundContinuityPrompt(
          isRequesting: true,
          onEnableNotifications: () {
            requests += 1;
          },
          onContinueWithoutBackground: () {},
        ),
      ),
    );

    final FilledButton button = tester.widget<FilledButton>(
      find.byKey(const ValueKey<String>('background-continuity-enable')),
    );
    expect(button.onPressed, isNull);
    await tester.tap(
      find.byKey(const ValueKey<String>('background-continuity-enable')),
    );
    await tester.pump();
    expect(requests, 0);
  });
}
