import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/quick_command.dart';
import 'package:telemux/widgets/terminal/quick_command_editor_sheet.dart';

void main() {
  group('showQuickCommandEditorSheet', () {
    testWidgets('saves edited text and toggle, then closes',
        (WidgetTester tester) async {
      final List<QuickCommand> saved = <QuickCommand>[];

      await _openSheet(
        tester,
        command: const QuickCommand(
          slot: 1,
          text: 'old text',
          label: 'old',
          sendEnterAfter: true,
        ),
        onSave: (QuickCommand updated) async => saved.add(updated),
      );

      await tester.enterText(
        find.byKey(const ValueKey<String>('quick-command-text-field')),
        'new command',
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('quick-command-enter-toggle')),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey<String>('quick-command-save')));
      await tester.pumpAndSettle();

      expect(saved, hasLength(1));
      expect(saved.single.slot, 1);
      expect(saved.single.text, 'new command');
      expect(saved.single.sendEnterAfter, isFalse);
      // Sheet closed.
      expect(
        find.byKey(const ValueKey<String>('quick-command-save')),
        findsNothing,
      );
    });

    testWidgets('saving blank text on an empty command still calls onSave',
        (WidgetTester tester) async {
      final List<QuickCommand> saved = <QuickCommand>[];

      await _openSheet(
        tester,
        command: QuickCommand.empty(2),
        onSave: (QuickCommand updated) async => saved.add(updated),
      );

      await tester.tap(find.byKey(const ValueKey<String>('quick-command-save')));
      await tester.pumpAndSettle();

      expect(saved, hasLength(1));
      expect(saved.single.slot, 2);
      expect(saved.single.isEmpty, isTrue);
    });

    testWidgets('clear empties text/label but preserves the Enter toggle',
        (WidgetTester tester) async {
      final List<QuickCommand> saved = <QuickCommand>[];

      await _openSheet(
        tester,
        command: const QuickCommand(
          slot: 3,
          text: 'keep me',
          label: 'lbl',
          sendEnterAfter: false,
        ),
        onSave: (QuickCommand updated) async => saved.add(updated),
      );

      await tester.tap(find.byKey(const ValueKey<String>('quick-command-clear')));
      await tester.pumpAndSettle();

      expect(saved, hasLength(1));
      expect(saved.single.text, isEmpty);
      expect(saved.single.label, isEmpty);
      expect(saved.single.sendEnterAfter, isFalse);
    });

    testWidgets('a throwing onSave keeps the sheet open without crashing',
        (WidgetTester tester) async {
      await _openSheet(
        tester,
        command: const QuickCommand(slot: 1, text: 'boom'),
        onSave: (QuickCommand updated) async {
          throw Exception('save failed');
        },
      );

      await tester.tap(find.byKey(const ValueKey<String>('quick-command-save')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      // Sheet stays open so the edit can be retried.
      expect(
        find.byKey(const ValueKey<String>('quick-command-save')),
        findsOneWidget,
      );
    });
  });
}

Future<void> _openSheet(
  WidgetTester tester, {
  required QuickCommand command,
  required Future<void> Function(QuickCommand updated) onSave,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (BuildContext context) {
            return Center(
              child: ElevatedButton(
                key: const ValueKey<String>('open-sheet'),
                onPressed: () => showQuickCommandEditorSheet(
                  context: context,
                  command: command,
                  onSave: onSave,
                ),
                child: const Text('open'),
              ),
            );
          },
        ),
      ),
    ),
  );

  await tester.tap(find.byKey(const ValueKey<String>('open-sheet')));
  await tester.pumpAndSettle();
}
