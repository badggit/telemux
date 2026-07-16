import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/platform/screen_wake_service.dart';
import 'package:telemux/widgets/terminal/keep_screen_on_scope.dart';

void main() {
  group('KeepScreenOnScope', () {
    testWidgets('requests keep-on while mounted enabled', (
      WidgetTester tester,
    ) async {
      final _FakeScreenWakeService service = _FakeScreenWakeService();

      await tester.pumpWidget(_app(service: service, enabled: true));

      expect(service.calls, <bool>[true]);
    });

    testWidgets('releases keep-on when rebuilt disabled', (
      WidgetTester tester,
    ) async {
      final _FakeScreenWakeService service = _FakeScreenWakeService();

      await tester.pumpWidget(_app(service: service, enabled: true));
      await tester.pumpWidget(_app(service: service, enabled: false));

      expect(service.calls, <bool>[true, false]);
    });

    testWidgets('releases keep-on when removed from the tree', (
      WidgetTester tester,
    ) async {
      final _FakeScreenWakeService service = _FakeScreenWakeService();

      await tester.pumpWidget(_app(service: service, enabled: true));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [screenWakeServiceProvider.overrideWithValue(service)],
          child: const MaterialApp(home: SizedBox.shrink()),
        ),
      );

      expect(service.calls, <bool>[true, false]);
    });

    testWidgets('does not request keep-on when mounted disabled', (
      WidgetTester tester,
    ) async {
      final _FakeScreenWakeService service = _FakeScreenWakeService();

      await tester.pumpWidget(_app(service: service, enabled: false));

      expect(service.calls, isNot(contains(true)));
    });

    testWidgets('keeps the flag on until the last overlapping scope releases', (
      WidgetTester tester,
    ) async {
      final _FakeScreenWakeService service = _FakeScreenWakeService();

      // Two enabled scopes sharing one coordinator: only the first acquire
      // flips the flag on.
      await tester.pumpWidget(_twoScopes(service: service, showSecond: true));
      expect(service.calls, <bool>[true]);

      // Removing the second scope must NOT turn the flag off; the first still
      // holds it. This is the capture->live pushReplacement overlap case.
      await tester.pumpWidget(_twoScopes(service: service, showSecond: false));
      expect(service.calls, <bool>[true]);

      // Removing the last holder finally releases the flag.
      await tester.pumpWidget(
        ProviderScope(
          overrides: [screenWakeServiceProvider.overrideWithValue(service)],
          child: const MaterialApp(home: SizedBox.shrink()),
        ),
      );
      expect(service.calls, <bool>[true, false]);
    });
  });
}

Widget _twoScopes({
  required ScreenWakeService service,
  required bool showSecond,
}) {
  return ProviderScope(
    overrides: [screenWakeServiceProvider.overrideWithValue(service)],
    child: MaterialApp(
      home: Column(
        children: <Widget>[
          const KeepScreenOnScope(
            key: ValueKey<String>('first'),
            enabled: true,
            child: SizedBox.shrink(),
          ),
          if (showSecond)
            const KeepScreenOnScope(
              key: ValueKey<String>('second'),
              enabled: true,
              child: SizedBox.shrink(),
            ),
        ],
      ),
    ),
  );
}

Widget _app({required ScreenWakeService service, required bool enabled}) {
  return ProviderScope(
    overrides: [screenWakeServiceProvider.overrideWithValue(service)],
    child: MaterialApp(
      home: KeepScreenOnScope(
        enabled: enabled,
        child: const Text('keep-screen-on-content'),
      ),
    ),
  );
}

final class _FakeScreenWakeService implements ScreenWakeService {
  final List<bool> calls = <bool>[];

  @override
  Future<void> setKeepScreenOn(bool enabled) async {
    calls.add(enabled);
  }
}
