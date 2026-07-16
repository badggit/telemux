import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/quick_command.dart';
import 'package:telemux/widgets/terminal/direct_input_field.dart';
import 'package:telemux/widgets/terminal/terminal_console_keys_bar.dart';

void main() {
  group('TerminalConsoleKeysBar', () {
    testWidgets(
        'renders Row 1 in visual and hit-test order and sends special keys',
        (WidgetTester tester) async {
      final List<String> specials = <String>[];

      await tester.pumpWidget(
        _KeysBarHost(onSpecialKeyPressed: specials.add),
      );

      final List<String?> row1Labels = tester
          .widgetList<Text>(
            find.descendant(
              of: find.byKey(const ValueKey<String>('keys-row-1')),
              matching: find.byType(Text),
            ),
          )
          .map((Text text) => text.data)
          .toList();
      expect(
        row1Labels,
        <String>[
          'MODE',
          'C-b',
          'ESC',
          'TAB',
          'CTRL',
          'ALT',
          '⌫',
          r'\n',
          'RET'
        ],
      );

      // The removed fixed Return chords are gone; one newline key replaces them.
      expect(find.byKey(const ValueKey<String>('keys-cret')), findsNothing);
      expect(find.byKey(const ValueKey<String>('keys-sret')), findsNothing);

      final List<double> centers = <String>[
        'keys-backspace',
        'keys-newline',
        'keys-ret',
      ]
          .map(
            (String keyName) => tester
                .getCenter(find.byKey(ValueKey<String>(keyName)))
                .dx,
          )
          .toList();
      for (int index = 0; index < centers.length - 1; index++) {
        expect(centers[index], lessThan(centers[index + 1]));
      }

      await tester.tap(find.byKey(const ValueKey<String>('keys-mode')));
      await tester.tap(find.byKey(const ValueKey<String>('keys-backspace')));
      await tester.tap(find.byKey(const ValueKey<String>('keys-newline')));
      await tester.tap(find.byKey(const ValueKey<String>('keys-ret')));
      await tester.pump();

      expect(specials, <String>['BTab', 'BSpace', 'M-Enter', 'Enter']);
    });

    testWidgets('C-b sends a fixed chord and clears a latched CTRL indicator',
        (WidgetTester tester) async {
      final List<String> specials = <String>[];

      await tester.pumpWidget(
        _KeysBarHost(onSpecialKeyPressed: specials.add),
      );

      final Color? inactive = _cellColor(tester, 'keys-ctrl');

      await tester.tap(find.byKey(const ValueKey<String>('keys-ctrl')));
      await tester.pump();
      expect(_cellColor(tester, 'keys-ctrl'), isNot(equals(inactive)));

      // C-b is a fixed chord: no modifier prefix, and it clears CTRL.
      await tester.tap(find.byKey(const ValueKey<String>('keys-prefix')));
      await tester.pump();

      expect(specials, <String>['C-b']);
      expect(_cellColor(tester, 'keys-ctrl'), equals(inactive));
    });

    testWidgets('backspace sends BSpace and honors a latched CTRL modifier',
        (WidgetTester tester) async {
      final List<String> specials = <String>[];

      await tester.pumpWidget(
        _KeysBarHost(onSpecialKeyPressed: specials.add),
      );

      await tester.tap(find.byKey(const ValueKey<String>('keys-backspace')));
      await tester.pump();
      expect(specials, <String>['BSpace']);

      await tester.tap(find.byKey(const ValueKey<String>('keys-ctrl')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey<String>('keys-backspace')));
      await tester.pump();
      expect(specials, <String>['BSpace', 'C-BSpace']);
    });

    testWidgets('CTRL plus RET sends Ctrl+Enter and clears modifiers',
        (WidgetTester tester) async {
      final List<String> specials = <String>[];

      await tester.pumpWidget(
        _KeysBarHost(onSpecialKeyPressed: specials.add),
      );

      final Color? inactive = _cellColor(tester, 'keys-ctrl');

      await tester.tap(find.byKey(const ValueKey<String>('keys-ctrl')));
      await tester.pump();
      final Color? active = _cellColor(tester, 'keys-ctrl');
      expect(active, isNot(equals(inactive)));

      await tester.tap(find.byKey(const ValueKey<String>('keys-ret')));
      await tester.pump();

      expect(specials, <String>['C-Enter']);
      expect(_cellColor(tester, 'keys-ctrl'), equals(inactive));
    });

    testWidgets('the newline chord clears sticky modifiers without applying them',
        (WidgetTester tester) async {
      final List<String> specials = <String>[];

      await tester.pumpWidget(
        _KeysBarHost(onSpecialKeyPressed: specials.add),
      );

      final Color? inactiveControl = _cellColor(tester, 'keys-ctrl');
      final Color? inactiveAlt = _cellColor(tester, 'keys-alt');

      await tester.tap(find.byKey(const ValueKey<String>('keys-ctrl')));
      await tester.pump();
      expect(_cellColor(tester, 'keys-ctrl'), isNot(equals(inactiveControl)));

      // The newline key is fixed: it emits the bare M-Enter chord (no C- prefix)
      // and still clears the latched CTRL indicator.
      await tester.tap(find.byKey(const ValueKey<String>('keys-newline')));
      await tester.pump();

      expect(specials, <String>['M-Enter']);
      expect(_cellColor(tester, 'keys-ctrl'), equals(inactiveControl));

      await tester.tap(find.byKey(const ValueKey<String>('keys-alt')));
      await tester.pump();
      expect(_cellColor(tester, 'keys-alt'), isNot(equals(inactiveAlt)));

      await tester.tap(find.byKey(const ValueKey<String>('keys-newline')));
      await tester.pump();

      expect(specials, <String>['M-Enter', 'M-Enter']);
      expect(_cellColor(tester, 'keys-alt'), equals(inactiveAlt));
    });

    testWidgets('Row 2 shape is identical in both modes',
        (WidgetTester tester) async {
      const List<String> row2Keys = <String>[
        'keys-arrow-left',
        'keys-arrow-up',
        'keys-arrow-down',
        'keys-arrow-right',
        'keys-quick-1',
        'keys-quick-2',
        'keys-quick-3',
        'keys-quick-4',
        'keys-live-toggle',
        'keys-compose',
      ];

      for (final bool live in <bool>[false, true]) {
        await tester.pumpWidget(
          _KeysBarHost(directInputEnabled: live),
        );
        await tester.pump();

        for (final String key in row2Keys) {
          expect(
            find.byKey(ValueKey<String>(key)),
            findsOneWidget,
            reason: '$key missing when live=$live',
          );
        }
        // The old, mode-specific cells are gone.
        expect(
          find.byKey(const ValueKey<String>('keys-input-button')),
          findsNothing,
        );
        for (final String digit in <String>['1', '2', '3', '4']) {
          expect(
            find.byKey(ValueKey<String>('keys-num-$digit')),
            findsNothing,
          );
        }
      }
    });

    testWidgets(
        'arrows render left-to-right and the compose button opens input',
        (WidgetTester tester) async {
      int inputTaps = 0;

      await tester.pumpWidget(
        _KeysBarHost(onInputTap: () => inputTaps += 1),
      );

      final double leftX = tester
          .getTopLeft(find.byKey(const ValueKey<String>('keys-arrow-left')))
          .dx;
      final double upX = tester
          .getTopLeft(find.byKey(const ValueKey<String>('keys-arrow-up')))
          .dx;
      final double downX = tester
          .getTopLeft(find.byKey(const ValueKey<String>('keys-arrow-down')))
          .dx;
      final double rightX = tester
          .getTopLeft(find.byKey(const ValueKey<String>('keys-arrow-right')))
          .dx;
      expect(leftX < upX, isTrue);
      expect(upX < downX, isTrue);
      expect(downX < rightX, isTrue);

      await tester.tap(find.byKey(const ValueKey<String>('keys-compose')));
      await tester.pump();
      expect(inputTaps, 1);
    });

    testWidgets('empty quick slot taps to edit; filled slot taps to fire',
        (WidgetTester tester) async {
      final List<QuickCommand> fired = <QuickCommand>[];
      final List<QuickCommand> edited = <QuickCommand>[];

      await tester.pumpWidget(
        _KeysBarHost(
          quickCommands: <QuickCommand>[
            const QuickCommand(slot: 1, text: 'echo hi', label: 'hi'),
            QuickCommand.empty(2),
            QuickCommand.empty(3),
            QuickCommand.empty(4),
          ],
          onQuickCommandFire: fired.add,
          onQuickCommandEdit: edited.add,
        ),
      );

      // Empty slot tap opens the editor.
      await tester.tap(find.byKey(const ValueKey<String>('keys-quick-2')));
      await tester.pump();
      expect(edited.single.slot, 2);
      expect(fired, isEmpty);

      // Filled slot tap fires.
      await tester.tap(find.byKey(const ValueKey<String>('keys-quick-1')));
      await tester.pump();
      expect(fired.single.slot, 1);
      expect(edited.length, 1);
    });

    testWidgets('long-press always opens the editor (filled or empty)',
        (WidgetTester tester) async {
      final List<QuickCommand> fired = <QuickCommand>[];
      final List<QuickCommand> edited = <QuickCommand>[];

      await tester.pumpWidget(
        _KeysBarHost(
          quickCommands: <QuickCommand>[
            const QuickCommand(slot: 1, text: 'echo hi'),
            QuickCommand.empty(2),
            QuickCommand.empty(3),
            QuickCommand.empty(4),
          ],
          onQuickCommandFire: fired.add,
          onQuickCommandEdit: edited.add,
        ),
      );

      await tester
          .longPress(find.byKey(const ValueKey<String>('keys-quick-1')));
      await tester.pump();
      await tester
          .longPress(find.byKey(const ValueKey<String>('keys-quick-2')));
      await tester.pump();

      expect(edited.map((QuickCommand c) => c.slot).toList(), <int>[1, 2]);
      expect(fired, isEmpty);
    });

    testWidgets('a filled slot renders the Enter marker only when enabled',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        _KeysBarHost(
          quickCommands: <QuickCommand>[
            const QuickCommand(slot: 1, text: 'run', sendEnterAfter: true),
            const QuickCommand(slot: 2, text: 'ins', sendEnterAfter: false),
            QuickCommand.empty(3),
            QuickCommand.empty(4),
          ],
        ),
      );

      // Slot 1 (sendEnterAfter) carries the ⏎ marker; slot 2 does not.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('keys-quick-1')),
          matching: find.byIcon(Icons.keyboard_return),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('keys-quick-2')),
          matching: find.byIcon(Icons.keyboard_return),
        ),
        findsNothing,
      );
    });

    testWidgets('Row 2 never overflows on a narrow 360dp phone',
        (WidgetTester tester) async {
      _setSurfaceWidth(tester, 360);

      for (final bool live in <bool>[false, true]) {
        await tester.pumpWidget(
          _KeysBarHost(directInputEnabled: live),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        for (int slot = 1; slot <= 4; slot++) {
          expect(
              find.byKey(ValueKey<String>('keys-quick-$slot')), findsOneWidget);
        }
        expect(
            find.byKey(const ValueKey<String>('keys-compose')), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('keys-live-toggle')),
          findsOneWidget,
        );
      }
    });

    testWidgets('key rows never overflow on an extra-narrow 320dp phone',
        (WidgetTester tester) async {
      _setSurfaceWidth(tester, 320);

      for (final bool live in <bool>[false, true]) {
        await tester.pumpWidget(
          _KeysBarHost(directInputEnabled: live),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        for (final String keyName in <String>[
          'keys-prefix',
          'keys-esc',
          'keys-tab',
          'keys-ctrl',
          'keys-alt',
          'keys-backspace',
          'keys-newline',
          'keys-ret',
        ]) {
          expect(find.byKey(ValueKey<String>(keyName)), findsOneWidget);
        }
        for (int slot = 1; slot <= 4; slot++) {
          expect(
              find.byKey(ValueKey<String>('keys-quick-$slot')), findsOneWidget);
        }
        expect(
            find.byKey(const ValueKey<String>('keys-compose')), findsOneWidget);
        expect(
          find.byKey(const ValueKey<String>('keys-live-toggle')),
          findsOneWidget,
        );
      }
    });

    testWidgets('renders the live direct-input field when live mode is on',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        _KeysBarHost(directInputEnabled: true),
      );
      await tester.pump();

      expect(find.byType(DirectInputField), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('direct-input-live-badge')),
        findsOneWidget,
      );
    });

    testWidgets('has no direct-input field while live mode is off',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        _KeysBarHost(),
      );

      expect(find.byType(DirectInputField), findsNothing);
    });

    testWidgets('disabled bar no-ops the buttons', (WidgetTester tester) async {
      final List<String> specials = <String>[];
      final List<QuickCommand> fired = <QuickCommand>[];

      await tester.pumpWidget(
        _KeysBarHost(
          enabled: false,
          onSpecialKeyPressed: specials.add,
          onQuickCommandFire: fired.add,
          quickCommands: <QuickCommand>[
            const QuickCommand(slot: 1, text: 'echo hi'),
            QuickCommand.empty(2),
            QuickCommand.empty(3),
            QuickCommand.empty(4),
          ],
        ),
      );

      await tester.tap(find.byKey(const ValueKey<String>('keys-esc')));
      await tester.tap(find.byKey(const ValueKey<String>('keys-prefix')));
      await tester.tap(find.byKey(const ValueKey<String>('keys-backspace')));
      await tester.tap(find.byKey(const ValueKey<String>('keys-newline')));
      await tester.tap(find.byKey(const ValueKey<String>('keys-ret')));
      await tester.tap(find.byKey(const ValueKey<String>('keys-quick-1')));
      await tester.pump();

      expect(specials, isEmpty);
      expect(fired, isEmpty);
    });
  });
}

// Pins the logical surface width for a single test so RenderFlex overflow on a
// real phone becomes reproducible, then restores the default surface afterwards.
void _setSurfaceWidth(WidgetTester tester, double logicalWidth) {
  const double dpr = 3.0;
  tester.view.devicePixelRatio = dpr;
  tester.view.physicalSize = Size(logicalWidth * dpr, 800 * dpr);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Color? _cellColor(WidgetTester tester, String keyName) {
  final Container container = tester.widget<Container>(
    find.descendant(
      of: find.byKey(ValueKey<String>(keyName)),
      matching: find.byType(Container),
    ),
  );
  final Decoration? decoration = container.decoration;
  return decoration is BoxDecoration ? decoration.color : null;
}

class _KeysBarHost extends StatelessWidget {
  _KeysBarHost({
    this.onSpecialKeyPressed,
    this.onInputTap,
    this.directInputEnabled = false,
    this.enabled = true,
    List<QuickCommand>? quickCommands,
    this.onQuickCommandFire,
    this.onQuickCommandEdit,
  }) : quickCommands = quickCommands ??
            List<QuickCommand>.generate(
              4,
              (int i) => QuickCommand.empty(i + 1),
            );

  final void Function(String tmuxKeyName)? onSpecialKeyPressed;
  final VoidCallback? onInputTap;
  final bool directInputEnabled;
  final bool enabled;
  final List<QuickCommand> quickCommands;
  final void Function(QuickCommand command)? onQuickCommandFire;
  final void Function(QuickCommand command)? onQuickCommandEdit;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topCenter,
          child: TerminalConsoleKeysBar(
            onKeyPressed: (String _) {},
            onSpecialKeyPressed: onSpecialKeyPressed ?? (String _) {},
            onInputTap: onInputTap ?? () {},
            onDirectInputToggle: () {},
            directInputEnabled: directInputEnabled,
            enabled: enabled,
            quickCommands: quickCommands,
            onQuickCommandFire: onQuickCommandFire ?? (QuickCommand _) {},
            onQuickCommandEdit: onQuickCommandEdit ?? (QuickCommand _) {},
            hapticFeedback: false,
          ),
        ),
      ),
    );
  }
}
