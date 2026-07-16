import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/app_version.dart';
import 'package:telemux/widgets/app_version_label.dart';

void main() {
  group('AppVersionLabel', () {
    testWidgets('renders the semantic version without the build number', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: AppVersionLabel())),
      );

      final String semanticVersion = appVersion.split('+').first;
      expect(find.text('v$semanticVersion'), findsOneWidget);
      expect(find.textContaining('+'), findsNothing);
    });

    testWidgets('uses the muted outline color of the active theme', (
      WidgetTester tester,
    ) async {
      final ThemeData theme = ThemeData(brightness: Brightness.dark);

      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: const Scaffold(body: AppVersionLabel()),
        ),
      );

      final Text text = tester.widget<Text>(find.byType(Text));
      expect(text.style?.color, theme.colorScheme.outline);
    });

    testWidgets('aligns to the left edge', (WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: AppVersionLabel())),
      );

      final Align align = tester.widget<Align>(
        find.ancestor(
          of: find.byType(Text),
          matching: find.byType(Align),
        ).first,
      );
      expect(align.alignment, Alignment.centerLeft);
    });
  });
}
