import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/active_live_terminal_intent.dart';

void main() {
  group('ActiveLiveTerminalIntent', () {
    test(
      'keeps stable resume identity separate from in-memory display data',
      () {
        final ActiveLiveTerminalIntent intent = ActiveLiveTerminalIntent(
          profileReference: 'connection-opaque-42',
          sessionId: r'$7',
          paneId: '%12',
          display: const ActiveLiveTerminalDisplay(
            sessionLabel: 'Sensitive Session',
            windowLabel: 'Sensitive Window',
            paneLabel: 'Sensitive Pane',
          ),
          focus: true,
          fitToViewport: true,
          grid: ActiveLiveTerminalGrid(columns: 120, rows: 32),
        );

        expect(intent.profileReference, 'connection-opaque-42');
        expect(intent.sessionId, r'$7');
        expect(intent.paneId, '%12');
        expect(
          intent.toResumeDescriptor().profileReference,
          'connection-opaque-42',
        );
        expect(intent.toResumeDescriptor().sessionId, r'$7');
        expect(intent.toResumeDescriptor().paneId, '%12');
        expect(intent.toString(), isNot(contains('Sensitive')));
        expect(intent.toString(), isNot(contains('connection-opaque-42')));
      },
    );

    test('rejects missing profile references and non-canonical tmux ids', () {
      expect(
        () => ActiveLiveTerminalIntent(
          profileReference: '',
          sessionId: r'$1',
          paneId: '%2',
        ),
        throwsA(isA<ActiveLiveTerminalIntentException>()),
      );
      expect(
        () => ActiveLiveTerminalIntent(
          profileReference: 'connection-opaque-42',
          sessionId: 'session-name',
          paneId: '%2',
        ),
        throwsA(isA<ActiveLiveTerminalIntentException>()),
      );
      expect(
        () => ActiveLiveTerminalIntent(
          profileReference: 'connection-opaque-42',
          sessionId: r'$1',
          paneId: '%pane',
        ),
        throwsA(isA<ActiveLiveTerminalIntentException>()),
      );
    });

    test('rejects invalid initial grids', () {
      expect(
        () => ActiveLiveTerminalGrid(columns: 0, rows: 24),
        throwsA(isA<ActiveLiveTerminalIntentException>()),
      );
      expect(
        () => ActiveLiveTerminalGrid(columns: 80, rows: 501),
        throwsA(isA<ActiveLiveTerminalIntentException>()),
      );
    });
  });
}
