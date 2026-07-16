import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/widgets/terminal/direct_input_field.dart';

void main() {
  group('DirectInputField', () {
    testWidgets('entering a character streams a single literal',
        (WidgetTester tester) async {
      final List<String> literals = <String>[];

      await tester.pumpWidget(_FieldHost(onLiteral: literals.add));
      await tester.pump();

      // The controller holds a zero-width sentinel; typing a letter after it is
      // the change the field forwards as a literal.
      await tester.enterText(find.byType(TextField), '​a');
      await tester.pump();

      expect(literals, <String>['a']);
    });

    testWidgets('shows the integrated LIVE badge and no legacy mode pill',
        (WidgetTester tester) async {
      await tester.pumpWidget(const _FieldHost());
      await tester.pump();

      expect(
        find.byKey(const ValueKey<String>('direct-input-live-badge')),
        findsOneWidget,
      );
      expect(find.text('LIVE'), findsOneWidget);
      // The badge is the only live indicator: the retired pill must be gone.
      expect(
        find.byKey(const ValueKey<String>('terminal-input-mode-pill')),
        findsNothing,
      );
    });

    testWidgets('renders no blinking caret (showCursor is false)',
        (WidgetTester tester) async {
      await tester.pumpWidget(const _FieldHost());
      await tester.pump();

      final TextField field = tester.widget<TextField>(find.byType(TextField));
      expect(field.showCursor, isFalse);
    });

    testWidgets('drops the editable-field affordances and shows a static label',
        (WidgetTester tester) async {
      await tester.pumpWidget(const _FieldHost());
      await tester.pump();

      // The old inviting hint is gone: nothing suggests composing a phrase.
      expect(find.text('Type here…'), findsNothing);
      // A static, non-editable explanation takes its place.
      expect(
        find.textContaining('straight to the terminal'),
        findsOneWidget,
      );
    });

    testWidgets('keeps the captured text fully transparent',
        (WidgetTester tester) async {
      await tester.pumpWidget(const _FieldHost());
      await tester.pump();

      final TextField field = tester.widget<TextField>(find.byType(TextField));
      expect(field.style?.color, Colors.transparent);
    });

    testWidgets('forwards a hardware Escape as a special key (not dropped)',
        (WidgetTester tester) async {
      final List<String> specials = <String>[];

      await tester.pumpWidget(_FieldHost(onSpecialKey: specials.add));
      // Give the autofocused field a frame to claim focus so the wrapping
      // Focus handler receives the hardware key event.
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      expect(specials, <String>['Escape']);
    });

    testWidgets('clears bar modifiers after a control chord commit',
        (WidgetTester tester) async {
      final List<String> specials = <String>[];
      int consumed = 0;

      await tester.pumpWidget(
        _FieldHost(
          control: true,
          onSpecialKey: specials.add,
          onModifiersConsumed: () => consumed += 1,
        ),
      );
      await tester.pump();

      await tester.enterText(find.byType(TextField), '​c');
      await tester.pump();

      expect(specials, <String>['C-c']);
      expect(consumed, 1);
    });
  });
}

class _FieldHost extends StatelessWidget {
  const _FieldHost({
    this.onLiteral,
    this.onSpecialKey,
    this.onModifiersConsumed,
    this.control = false,
  });

  final void Function(String literal)? onLiteral;
  final void Function(String tmuxKeyName)? onSpecialKey;
  final VoidCallback? onModifiersConsumed;
  final bool control;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topCenter,
          child: DirectInputField(
            onLiteral: onLiteral ?? (String _) {},
            onSpecialKey: onSpecialKey ?? (String _) {},
            control: control,
            alt: false,
            onModifiersConsumed: onModifiersConsumed ?? () {},
          ),
        ),
      ),
    );
  }
}
