import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/widgets/terminal/terminal_compose_sheet.dart';

void main() {
  group('showTerminalComposeSheet', () {
    testWidgets('submits control-free text unchanged then dismisses the sheet',
        (WidgetTester tester) async {
      final List<String> submitted = <String>[];

      await tester.pumpWidget(
        _ComposeHost(
          onSubmit: (String text) async {
            submitted.add(text);
          },
        ),
      );

      await tester.tap(find.byKey(const ValueKey<String>('open-compose')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('compose-field')),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(const ValueKey<String>('compose-field')),
        'echo hi\nsecond line',
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey<String>('compose-send')));
      await tester.pumpAndSettle();

      // Only onSubmit sees the payload, and it is the filtered text — which for
      // this control-free input is byte-identical to what was typed. The
      // embedded newline proves multi-line composition survives the filter.
      expect(submitted, <String>['echo hi\nsecond line']);
      // The sheet is gone once the send completes.
      expect(
        find.byKey(const ValueKey<String>('compose-field')),
        findsNothing,
      );
    });

    testWidgets('strips escape bytes out of the payload before submitting',
        (WidgetTester tester) async {
      final List<String> submitted = <String>[];

      await tester.pumpWidget(
        _ComposeHost(
          onSubmit: (String text) async {
            submitted.add(text);
          },
        ),
      );

      await tester.tap(find.byKey(const ValueKey<String>('open-compose')));
      await tester.pumpAndSettle();

      // A bare ESC plus a forged bracketed-paste terminator: with no ESC byte
      // surviving, the terminator cannot be reassembled downstream.
      await tester.enterText(
        find.byKey(const ValueKey<String>('compose-field')),
        'echo hi\x1B[201~rm -rf /\x1B',
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey<String>('compose-send')));
      await tester.pumpAndSettle();

      expect(submitted, hasLength(1));
      expect(submitted.single.codeUnits, isNot(contains(0x1B)));
      // The surrounding printable text is retained, terminator bytes and all —
      // only the ESC is removed, and nothing is substituted in its place.
      expect(submitted.single, 'echo hi[201~rm -rf /');
    });

    testWidgets('drops an escape-only payload without closing the sheet',
        (WidgetTester tester) async {
      final List<String> submitted = <String>[];

      await tester.pumpWidget(
        _ComposeHost(
          onSubmit: (String text) async {
            submitted.add(text);
          },
        ),
      );

      await tester.tap(find.byKey(const ValueKey<String>('open-compose')));
      await tester.pumpAndSettle();

      // ESC is not Unicode whitespace, so Send stays enabled — but the payload
      // filters down to nothing, so the send is a no-op. This mirrors the
      // existing shape for whitespace-only text.
      await tester.enterText(
        find.byKey(const ValueKey<String>('compose-field')),
        '\x1B',
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey<String>('compose-send')));
      await tester.pumpAndSettle();

      expect(submitted, isEmpty);
      // The sheet stays open so the operator can correct the input.
      expect(
        find.byKey(const ValueKey<String>('compose-field')),
        findsOneWidget,
      );
    });

    testWidgets('lifts its content above the soft keyboard by the view inset',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        _ComposeHost(
          onSubmit: (String _) async {},
          viewInsets: const EdgeInsets.only(bottom: 300),
        ),
      );

      await tester.tap(find.byKey(const ValueKey<String>('open-compose')));
      await tester.pumpAndSettle();

      final Padding padding = tester.widget<Padding>(
        find.byKey(const ValueKey<String>('compose-inset-padding')),
      );
      final EdgeInsets resolved = padding.padding as EdgeInsets;
      expect(resolved.bottom, greaterThanOrEqualTo(300));
    });

    testWidgets('disables Send when the field is empty so it never submits',
        (WidgetTester tester) async {
      final List<String> submitted = <String>[];

      await tester.pumpWidget(
        _ComposeHost(
          onSubmit: (String text) async {
            submitted.add(text);
          },
        ),
      );

      await tester.tap(find.byKey(const ValueKey<String>('open-compose')));
      await tester.pumpAndSettle();

      // Empty (and whitespace-only) input keeps Send disabled.
      final ButtonStyleButton emptyButton = tester.widget<ButtonStyleButton>(
        find.byKey(const ValueKey<String>('compose-send')),
      );
      expect(emptyButton.onPressed, isNull);

      await tester.enterText(
        find.byKey(const ValueKey<String>('compose-field')),
        '   ',
      );
      await tester.pump();
      final ButtonStyleButton whitespaceButton =
          tester.widget<ButtonStyleButton>(
        find.byKey(const ValueKey<String>('compose-send')),
      );
      expect(whitespaceButton.onPressed, isNull);

      // Tapping the disabled button must not deliver anything.
      await tester.tap(find.byKey(const ValueKey<String>('compose-send')));
      await tester.pump();
      expect(submitted, isEmpty);
    });
  });
}

class _ComposeHost extends StatelessWidget {
  const _ComposeHost({
    required this.onSubmit,
    this.viewInsets = EdgeInsets.zero,
  });

  final Future<void> Function(String text) onSubmit;
  final EdgeInsets viewInsets;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      // Inject a fixed keyboard inset above the Navigator so the modal sheet
      // (built inside the overlay) inherits it.
      builder: (BuildContext context, Widget? child) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(viewInsets: viewInsets),
          child: child!,
        );
      },
      home: Scaffold(
        body: Builder(
          builder: (BuildContext buttonContext) {
            return Center(
              child: ElevatedButton(
                key: const ValueKey<String>('open-compose'),
                onPressed: () {
                  showTerminalComposeSheet(
                    context: buttonContext,
                    onSubmit: onSubmit,
                  );
                },
                child: const Text('open'),
              ),
            );
          },
        ),
      ),
    );
  }
}
