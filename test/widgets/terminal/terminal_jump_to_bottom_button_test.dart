import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/widgets/terminal/terminal_jump_to_bottom_button.dart';

void main() {
  group('TerminalJumpToBottomButton', () {
    testWidgets('invokes onPressed once when tapped',
        (WidgetTester tester) async {
      int taps = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: TerminalJumpToBottomButton(onPressed: () => taps++),
            ),
          ),
        ),
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('terminal-jump-to-bottom-button')),
      );
      expect(taps, 1);
    });

    testWidgets('shows the new-output badge only when hasNewOutput is true',
        (WidgetTester tester) async {
      const ValueKey<String> badgeKey =
          ValueKey<String>('terminal-jump-to-bottom-new-output-badge');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: TerminalJumpToBottomButton(onPressed: () {}),
            ),
          ),
        ),
      );
      expect(find.byKey(badgeKey), findsNothing);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: TerminalJumpToBottomButton(
                onPressed: () {},
                hasNewOutput: true,
              ),
            ),
          ),
        ),
      );
      expect(find.byKey(badgeKey), findsOneWidget);
    });
  });
}
