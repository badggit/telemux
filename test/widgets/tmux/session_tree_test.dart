import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/tmux/tmux_parser.dart';
import 'package:telemux/widgets/tmux/session_tree.dart';

void main() {
  group('SessionTree', () {
    testWidgets('shows empty state', (WidgetTester tester) async {
      await tester.pumpWidget(
        _TreeHost(
          sessions: const <TmuxSession>[],
          selectedSessionId: null,
          selectedWindowId: null,
          selectedPaneId: null,
        ),
      );

      expect(find.text('No tmux sessions'), findsOneWidget);
    });

    testWidgets('renders sessions, windows, panes, and handles selection',
        (WidgetTester tester) async {
      String? selectedSessionId;
      String? selectedWindowId;
      String? selectedPaneId;
      String? openedPaneId;

      await tester.pumpWidget(
        _TreeHost(
          sessions: _sessions(),
          selectedSessionId: '\$0',
          selectedWindowId: '@1',
          selectedPaneId: '%1',
          onSessionSelected: (String id) {
            selectedSessionId = id;
          },
          onWindowSelected: (String id) {
            selectedWindowId = id;
          },
          onPaneSelected: (String id) {
            selectedPaneId = id;
          },
          onPaneConsoleOpened: (String id) {
            openedPaneId = id;
          },
        ),
      );

      expect(find.text('main (0)'), findsOneWidget);
      expect(find.text('0: shell'), findsOneWidget);
      expect(find.text('Pane 1'), findsOneWidget);
      expect(find.text('Pane 2'), findsOneWidget);
      expect(find.textContaining('%1'), findsNothing);
      expect(find.textContaining('%2'), findsNothing);

      await tester.tap(find.widgetWithText(ListTile, 'Pane 2'));
      await tester.pumpAndSettle();

      expect(selectedSessionId, isNull);
      expect(selectedWindowId, isNull);
      expect(selectedPaneId, '%2');
      expect(openedPaneId, isNull);

      await tester.tap(find.byTooltip('Open pane console').last);
      await tester.pumpAndSettle();

      expect(openedPaneId, '%2');
    });

    testWidgets('expands selected session and window after selection changes',
        (WidgetTester tester) async {
      await tester.pumpWidget(
        _TreeHost(
          sessions: _twoSessions(),
          selectedSessionId: '\$0',
          selectedWindowId: '@1',
          selectedPaneId: '%1',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Pane 1'), findsOneWidget);
      expect(find.text('Pane 3'), findsNothing);

      await tester.pumpWidget(
        _TreeHost(
          sessions: _twoSessions(),
          selectedSessionId: '\$1',
          selectedWindowId: '@2',
          selectedPaneId: '%3',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Pane 1'), findsNothing);
      expect(find.text('Pane 3'), findsOneWidget);
    });
  });
}

class _TreeHost extends StatelessWidget {
  const _TreeHost({
    required this.sessions,
    required this.selectedSessionId,
    required this.selectedWindowId,
    required this.selectedPaneId,
    this.onSessionSelected,
    this.onWindowSelected,
    this.onPaneSelected,
    this.onPaneConsoleOpened,
  });

  final List<TmuxSession> sessions;
  final String? selectedSessionId;
  final String? selectedWindowId;
  final String? selectedPaneId;
  final ValueChanged<String>? onSessionSelected;
  final ValueChanged<String>? onWindowSelected;
  final ValueChanged<String>? onPaneSelected;
  final ValueChanged<String>? onPaneConsoleOpened;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 420,
          height: 640,
          child: SessionTree(
            sessions: sessions,
            selectedSessionId: selectedSessionId,
            selectedWindowId: selectedWindowId,
            selectedPaneId: selectedPaneId,
            onSessionSelected: onSessionSelected ?? (String id) {},
            onWindowSelected: onWindowSelected ?? (String id) {},
            onPaneSelected: onPaneSelected ?? (String id) {},
            onPaneConsoleOpened: onPaneConsoleOpened,
          ),
        ),
      ),
    );
  }
}

List<TmuxSession> _sessions() {
  return const <TmuxSession>[
    TmuxSession(
      name: 'main',
      id: '\$0',
      created: 0,
      attached: true,
      windowCount: 1,
      windows: <TmuxWindow>[
        TmuxWindow(
          index: 0,
          id: '@1',
          name: 'shell',
          active: true,
          paneCount: 2,
          panes: <TmuxPane>[
            TmuxPane(
              index: 1,
              id: '%1',
              active: true,
              width: 120,
              height: 32,
            ),
            TmuxPane(
              index: 2,
              id: '%2',
              active: false,
              width: 120,
              height: 32,
            ),
          ],
        ),
      ],
    ),
  ];
}

List<TmuxSession> _twoSessions() {
  return <TmuxSession>[
    ..._sessions(),
    const TmuxSession(
      name: 'logs',
      id: '\$1',
      created: 0,
      attached: false,
      windowCount: 1,
      windows: <TmuxWindow>[
        TmuxWindow(
          index: 1,
          id: '@2',
          name: 'tail',
          active: true,
          paneCount: 1,
          panes: <TmuxPane>[
            TmuxPane(
              index: 3,
              id: '%3',
              active: true,
              width: 100,
              height: 24,
            ),
          ],
        ),
      ],
    ),
  ];
}
