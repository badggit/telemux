import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/widgets/terminal/live_reconnect_banner.dart';

void main() {
  testWidgets('offers generic reconnect and workspace exit actions', (
    WidgetTester tester,
  ) async {
    int reconnects = 0;
    int exits = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: LiveReconnectBanner(
          onReconnect: () {
            reconnects += 1;
          },
          onBackToWorkspace: () {
            exits += 1;
          },
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey<String>('live-reconnect-button')));
    await tester.tap(find.byKey(const ValueKey<String>('live-back-to-workspace')));
    await tester.pump();

    expect(reconnects, 1);
    expect(exits, 1);
    expect(find.textContaining('sensitive-host-marker'), findsNothing);
  });

  testWidgets('disables duplicate reconnect while allowing an explicit exit', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: LiveReconnectBanner(
          isPending: true,
          onReconnect: () {},
          onBackToWorkspace: () {},
        ),
      ),
    );

    final FilledButton reconnect = tester.widget<FilledButton>(
      find.byKey(const ValueKey<String>('live-reconnect-button')),
    );
    final TextButton back = tester.widget<TextButton>(
      find.byKey(const ValueKey<String>('live-back-to-workspace')),
    );
    expect(reconnect.onPressed, isNull);
    expect(back.onPressed, isNotNull);
  });
}
