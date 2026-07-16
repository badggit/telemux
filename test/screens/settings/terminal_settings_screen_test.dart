import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/app_theme_variant.dart';
import 'package:telemux/models/terminal_engine.dart';
import 'package:telemux/models/terminal_font_size.dart';
import 'package:telemux/models/terminal_input_mode.dart';
import 'package:telemux/models/terminal_refresh_rate.dart';
import 'package:telemux/models/terminal_settings.dart';
import 'package:telemux/providers/app_theme_provider.dart';
import 'package:telemux/providers/terminal_settings_provider.dart';
import 'package:telemux/screens/settings/terminal_settings_screen.dart';
import 'package:telemux/services/settings/app_theme_repository.dart';
import 'package:telemux/services/settings/terminal_settings_repository.dart';

void main() {
  group('TerminalSettingsScreen', () {
    testWidgets(
      'renders capture/refresh/font segments with the defaults selected',
      (WidgetTester tester) async {
        _useTallSurface(tester);
        // Seed classic so the poll-only capture/refresh segments are laid out.
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository(
          initialEngine: TerminalEngine.classicCapture,
        );

        await tester.pumpWidget(_app(repository));
        await tester.pumpAndSettle();

        expect(find.text('Terminal settings'), findsOneWidget);
        expect(find.text('Capture lines'), findsOneWidget);
        expect(find.text('Refresh rate'), findsOneWidget);
        expect(find.text('Font size'), findsOneWidget);

        expect(find.text('500'), findsOneWidget);
        expect(find.text('1k'), findsOneWidget);
        expect(find.text('2k'), findsOneWidget);
        expect(find.text('5k'), findsOneWidget);
        expect(find.text('Fast'), findsOneWidget);
        expect(find.text('Balanced'), findsOneWidget);
        expect(find.text('Power saver'), findsOneWidget);
        expect(find.text('Small'), findsOneWidget);
        expect(find.text('Medium'), findsOneWidget);
        expect(find.text('Large'), findsOneWidget);

        expect(
          _selectedCaptureLines(tester),
          TerminalSettings.defaultCaptureLines,
        );
        expect(
            _selectedRefreshRate(tester), TerminalRefreshRatePreset.balanced);
        expect(_selectedFontSize(tester), TerminalFontSizePreset.medium);
      },
    );

    testWidgets(
      'renders the engine section with the live pane selected by default',
      (WidgetTester tester) async {
        _useTallSurface(tester);
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository();

        await tester.pumpWidget(_app(repository));
        await tester.pumpAndSettle();

        // The engine section is now titled "Pane view mode" and the old
        // "Terminal engine" heading is gone.
        expect(find.text('Pane view mode'), findsOneWidget);
        expect(find.text('Terminal engine'), findsNothing);
        expect(find.text('Capture (adaptive)'), findsOneWidget);
        expect(find.text('Live pane'), findsOneWidget);
        expect(_selectedEngine(tester), TerminalEngine.liveStream);
        expect(find.text('Keep screen on'), findsOneWidget);
        expect(_keepScreenOnSwitch(tester).value, isTrue);
        expect(find.text('Focus live pane'), findsOneWidget);
        expect(find.text('Fit Live window to screen'), findsOneWidget);
        expect(
          find.text(
            'Applies after reopening Live. Temporarily resizes the shared '
            'tmux window to fit this screen and restores it when you leave.',
          ),
          findsOneWidget,
        );
        expect(_livePaneFocusSwitch(tester).value, isTrue);
        expect(_livePaneFitSwitch(tester).value, isTrue);
        // The poll-only sections are hidden while the live pane is the default.
        expect(find.text('Capture lines'), findsNothing);
        expect(find.text('Refresh rate'), findsNothing);
      },
    );

    testWidgets(
      'hides Live controls in Capture without changing their saved values',
      (WidgetTester tester) async {
        _useTallSurface(tester);
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository();

        await tester.pumpWidget(_app(repository));
        await tester.pumpAndSettle();

        await tester.tap(_livePaneFitSwitchFinder());
        await tester.pumpAndSettle();
        expect((await repository.loadSettings()).livePaneFit, isFalse);
        expect((await repository.loadSettings()).livePaneFocus, isTrue);

        await tester.tap(find.text('Capture (adaptive)'));
        await tester.pumpAndSettle();

        expect(find.text('Focus live pane'), findsNothing);
        expect(find.text('Fit Live window to screen'), findsNothing);
        expect((await repository.loadSettings()).livePaneFit, isFalse);
        expect((await repository.loadSettings()).livePaneFocus, isTrue);

        await tester.tap(find.text('Live pane'));
        await tester.pumpAndSettle();

        expect(_livePaneFocusSwitch(tester).value, isTrue);
        expect(_livePaneFitSwitch(tester).value, isFalse);
      },
    );

    testWidgets(
      'persists the Live focus preference through the shared save guard',
      (WidgetTester tester) async {
        _useTallSurface(tester);
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository();

        await tester.pumpWidget(_app(repository));
        await tester.pumpAndSettle();

        await tester.tap(_livePaneFocusSwitchFinder());
        await tester.pumpAndSettle();

        expect((await repository.loadSettings()).livePaneFocus, isFalse);
        expect(_livePaneFocusSwitch(tester).value, isFalse);
      },
    );

    testWidgets(
      'persists the Live fit preference through the shared save guard',
      (WidgetTester tester) async {
        _useTallSurface(tester);
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository();

        await tester.pumpWidget(_app(repository));
        await tester.pumpAndSettle();

        await tester.tap(_livePaneFitSwitchFinder());
        await tester.pumpAndSettle();

        expect((await repository.loadSettings()).livePaneFit, isFalse);
        expect(_livePaneFitSwitch(tester).value, isFalse);
      },
    );

    testWidgets(
      'persists the keep screen on preference through the shared save guard',
      (WidgetTester tester) async {
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository();

        await tester.pumpWidget(_app(repository));
        await tester.pumpAndSettle();

        expect(_keepScreenOnSwitch(tester).value, isTrue);

        await tester.tap(_keepScreenOnSwitchFinder());
        await tester.pumpAndSettle();

        expect((await repository.loadSettings()).keepScreenOn, isFalse);
        expect(_keepScreenOnSwitch(tester).value, isFalse);
      },
    );

    testWidgets(
      'renders the theme selector with dark selected and persists a change',
      (WidgetTester tester) async {
        _useTallSurface(tester);
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository();
        final InMemoryAppThemeRepository themeRepository =
            InMemoryAppThemeRepository();

        await tester.pumpWidget(
          _app(repository, themeRepository: themeRepository),
        );
        await tester.pumpAndSettle();

        expect(find.text('Theme'), findsOneWidget);
        expect(find.text('Dark'), findsOneWidget);
        expect(find.text('Light'), findsOneWidget);
        expect(find.text('Pink'), findsOneWidget);
        expect(_selectedThemeVariant(tester), AppThemeVariant.dark);

        await tester.tap(find.text('Pink'));
        await tester.pumpAndSettle();

        expect(await themeRepository.loadThemeVariant(), AppThemeVariant.pink);
        expect(_selectedThemeVariant(tester), AppThemeVariant.pink);
      },
    );

    testWidgets(
      'shows the generic error and re-enables Live focus after a failed save',
      (WidgetTester tester) async {
        _useTallSurface(tester);
        const String sensitiveFailure = 'platform path /home/me token';
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository(
          saveFailure: Exception(sensitiveFailure),
        );

        await tester.pumpWidget(_app(repository));
        await tester.pumpAndSettle();

        await tester.tap(_livePaneFocusSwitchFinder());
        await tester.pumpAndSettle();

        expect(
          find.text('Terminal setting could not be saved'),
          findsOneWidget,
        );
        expect(find.textContaining(sensitiveFailure), findsNothing);
        expect(_livePaneFocusSwitch(tester).value, isTrue);
        expect(_livePaneFocusSwitch(tester).onChanged, isNotNull);
      },
    );

    testWidgets(
      'shows the generic error and re-enables Live fit after a failed save',
      (WidgetTester tester) async {
        _useTallSurface(tester);
        const String sensitiveFailure = 'platform path /home/me token';
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository(
          saveFailure: Exception(sensitiveFailure),
        );

        await tester.pumpWidget(_app(repository));
        await tester.pumpAndSettle();

        await tester.tap(_livePaneFitSwitchFinder());
        await tester.pumpAndSettle();

        expect(
          find.text('Terminal setting could not be saved'),
          findsOneWidget,
        );
        expect(find.textContaining(sensitiveFailure), findsNothing);
        expect(_livePaneFitSwitch(tester).value, isTrue);
        expect(_livePaneFitSwitch(tester).onChanged, isNotNull);
      },
    );

    testWidgets(
      'blocks concurrent Live focus saves while a save is in flight',
      (WidgetTester tester) async {
        _useTallSurface(tester);
        final _GatedEngineSaveRepository repository =
            _GatedEngineSaveRepository(
                initialEngine: TerminalEngine.liveStream);

        await tester.pumpWidget(_app(repository));
        await tester.pumpAndSettle();

        final ValueChanged<bool> saveLivePaneFocus =
            _livePaneFocusSwitch(tester).onChanged!;
        saveLivePaneFocus(false);
        await tester.pump();

        expect(repository.livePaneFocusSaveCalls, 1);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        expect(_livePaneFocusSwitch(tester).onChanged, isNull);

        saveLivePaneFocus(false);
        await tester.pump();
        expect(repository.livePaneFocusSaveCalls, 1);

        repository.completeLivePaneFocusSave();
        await tester.pumpAndSettle();

        expect((await repository.loadSettings()).livePaneFocus, isFalse);
        expect(_livePaneFocusSwitch(tester).value, isFalse);
        expect(_livePaneFocusSwitch(tester).onChanged, isNotNull);
      },
    );

    testWidgets(
      'blocks concurrent Live fit saves while a save is in flight',
      (WidgetTester tester) async {
        _useTallSurface(tester);
        final _GatedEngineSaveRepository repository =
            _GatedEngineSaveRepository(
                initialEngine: TerminalEngine.liveStream);

        await tester.pumpWidget(_app(repository));
        await tester.pumpAndSettle();

        final ValueChanged<bool> saveLivePaneFit =
            _livePaneFitSwitch(tester).onChanged!;
        saveLivePaneFit(false);
        await tester.pump();

        expect(repository.livePaneFitSaveCalls, 1);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        expect(_livePaneFitSwitch(tester).onChanged, isNull);

        saveLivePaneFit(false);
        await tester.pump();
        expect(repository.livePaneFitSaveCalls, 1);

        repository.completeLivePaneFitSave();
        await tester.pumpAndSettle();

        expect((await repository.loadSettings()).livePaneFit, isFalse);
        expect(_livePaneFitSwitch(tester).value, isFalse);
        expect(_livePaneFitSwitch(tester).onChanged, isNotNull);
      },
    );

    testWidgets(
      'selecting live stream persists it and hides the poll-only sections',
      (WidgetTester tester) async {
        _useTallSurface(tester);
        // Seed classic so tapping "Live pane" is a genuine engine transition.
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository(
          initialEngine: TerminalEngine.classicCapture,
        );

        await tester.pumpWidget(_app(repository));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Live pane'));
        await tester.pumpAndSettle();

        expect(
          (await repository.loadSettings()).engine,
          TerminalEngine.liveStream,
        );
        expect(_selectedEngine(tester), TerminalEngine.liveStream);
        // Capture lines and refresh rate are meaningless for the live stream.
        expect(find.text('Capture lines'), findsNothing);
        expect(find.text('Refresh rate'), findsNothing);
        // Font size still applies to both engines.
        expect(find.text('Font size'), findsOneWidget);
      },
    );

    testWidgets(
      'a failed engine save shows the generic message and keeps the selection',
      (WidgetTester tester) async {
        const String sensitiveFailure = 'platform path /home/me token';
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository(
          // Seed classic so tapping "Live pane" triggers a (failing) save.
          initialEngine: TerminalEngine.classicCapture,
          saveFailure: Exception(sensitiveFailure),
        );

        await tester.pumpWidget(_app(repository));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Live pane'));
        await tester.pumpAndSettle();

        expect(
          find.text('Terminal setting could not be saved'),
          findsOneWidget,
        );
        expect(find.textContaining(sensitiveFailure), findsNothing);
        expect(_selectedEngine(tester), TerminalEngine.classicCapture);
      },
    );

    testWidgets(
      'blocks leaving the screen while an engine save is still in flight',
      (WidgetTester tester) async {
        final _GatedEngineSaveRepository repository =
            _GatedEngineSaveRepository();

        await _pushSettings(tester, repository);
        expect(find.byType(TerminalSettingsScreen), findsOneWidget);

        await tester.tap(find.text('Live pane'));
        await tester.pump();

        // The gated save is still pending, so the back guard prevents leaving.
        await tester.pageBack();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(TerminalSettingsScreen), findsOneWidget);

        // Once the save settles, leaving is allowed and the console below would
        // read the freshly persisted engine.
        repository.completeEngineSave();
        await tester.pumpAndSettle();
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(TerminalSettingsScreen), findsNothing);
      },
    );

    testWidgets(
      'a save delayed beyond five seconds keeps controls and back locked until '
      'real completion',
      (WidgetTester tester) async {
        _useTallSurface(tester);
        final _GatedEngineSaveRepository repository =
            _GatedEngineSaveRepository();

        await _pushSettings(tester, repository);

        await tester.tap(find.text('Live pane'));
        await tester.pump();

        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        expect(
          tester
              .widget<SegmentedButton<TerminalEngine>>(
                find.byType(SegmentedButton<TerminalEngine>),
              )
              .onSelectionChanged,
          isNull,
        );

        await tester.pageBack();
        await tester.pump();
        expect(find.byType(TerminalSettingsScreen), findsOneWidget);

        // Advancing beyond the former timeout must not report a false failure or
        // unlock UI around a storage Future that is still running.
        await tester.pump(const Duration(seconds: 6));
        await tester.pump();
        expect(find.byType(TerminalSettingsScreen), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        expect(
          find.text('Terminal setting could not be saved'),
          findsNothing,
        );
        expect(
          tester
              .widget<SegmentedButton<TerminalEngine>>(
                find.byType(SegmentedButton<TerminalEngine>),
              )
              .onSelectionChanged,
          isNull,
        );

        await tester.pageBack();
        await tester.pump();
        expect(find.byType(TerminalSettingsScreen), findsOneWidget);

        repository.completeEngineSave();
        await tester.pumpAndSettle();

        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(_selectedEngine(tester), TerminalEngine.liveStream);
        expect(
          (await repository.loadSettings()).engine,
          TerminalEngine.liveStream,
        );
        expect(
          tester
              .widget<SegmentedButton<TerminalEngine>>(
                find.byType(SegmentedButton<TerminalEngine>),
              )
              .onSelectionChanged,
          isNotNull,
        );

        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(TerminalSettingsScreen), findsNothing);
      },
    );

    testWidgets(
      'no longer renders the removed input-mode radio',
      (WidgetTester tester) async {
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository();

        await tester.pumpWidget(_app(repository));
        await tester.pumpAndSettle();

        expect(find.text('Input mode'), findsNothing);
        expect(find.text('Direct key input'), findsNothing);
        expect(find.text('Protected paste/input'), findsNothing);
      },
    );

    testWidgets(
      'persists each control change independently through the provider',
      (WidgetTester tester) async {
        _useTallSurface(tester);
        // Seed classic so the capture/refresh segments are present to tap.
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository(
          initialEngine: TerminalEngine.classicCapture,
        );

        await tester.pumpWidget(_app(repository));
        await tester.pumpAndSettle();

        await tester.tap(find.text('5k'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Fast'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Large'));
        await tester.pumpAndSettle();

        final TerminalSettings stored = await repository.loadSettings();
        expect(stored.captureLines, 5000);
        expect(stored.refreshRate, TerminalRefreshRatePreset.fast);
        expect(stored.fontSize, TerminalFontSizePreset.large);

        // Every segment reflects the persisted value; the others are unchanged.
        expect(_selectedCaptureLines(tester), 5000);
        expect(_selectedRefreshRate(tester), TerminalRefreshRatePreset.fast);
        expect(_selectedFontSize(tester), TerminalFontSizePreset.large);
      },
    );

    testWidgets(
      'shows a generic save failure and keeps the previous selection',
      (WidgetTester tester) async {
        _useTallSurface(tester);
        const String sensitiveFailure = 'platform path /home/me token';
        final InMemoryTerminalSettingsRepository repository =
            InMemoryTerminalSettingsRepository(
          // Seed classic so the "5k" capture-lines segment is present to tap.
          initialEngine: TerminalEngine.classicCapture,
          saveFailure: Exception(sensitiveFailure),
        );

        await tester.pumpWidget(_app(repository));
        await tester.pumpAndSettle();

        await tester.tap(find.text('5k'));
        await tester.pumpAndSettle();

        expect(
          find.text('Terminal setting could not be saved'),
          findsOneWidget,
        );
        expect(find.textContaining(sensitiveFailure), findsNothing);
        expect(find.textContaining('/home/me'), findsNothing);
        expect(
          _selectedCaptureLines(tester),
          TerminalSettings.defaultCaptureLines,
        );
      },
    );
  });
}

// Gives the scrollable settings list a tall (phone-like) surface so every
// section — including the bottom Font size one, now pushed down by the added
// engine section — is laid out and findable without scrolling.
void _useTallSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1000, 2200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _app(
  TerminalSettingsRepository repository, {
  AppThemeRepository? themeRepository,
}) {
  final AppThemeRepository effectiveThemeRepository =
      themeRepository ?? InMemoryAppThemeRepository();
  return ProviderScope(
    overrides: [
      terminalSettingsRepositoryProvider.overrideWith((Ref ref) {
        return repository;
      }),
      appThemeRepositoryProvider.overrideWith((Ref ref) {
        return effectiveThemeRepository;
      }),
    ],
    child: const MaterialApp(home: TerminalSettingsScreen()),
  );
}

// Pushes the settings screen on top of a trivial host route so a real back
// (pageBack) can be attempted and observed.
Future<void> _pushSettings(
  WidgetTester tester,
  TerminalSettingsRepository repository,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        terminalSettingsRepositoryProvider.overrideWith((Ref ref) {
          return repository;
        }),
        appThemeRepositoryProvider.overrideWith((Ref ref) {
          return InMemoryAppThemeRepository();
        }),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) {
              return ElevatedButton(
                onPressed: () => Navigator.of(context).push<void>(
                  MaterialPageRoute<void>(
                    builder: (BuildContext context) =>
                        const TerminalSettingsScreen(),
                  ),
                ),
                child: const Text('open'),
              );
            },
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

// Wraps an in-memory repository and gates saves on explicit signals so tests
// can hold a settings write in flight and observe the shared save guard.
final class _GatedEngineSaveRepository implements TerminalSettingsRepository {
  // Seed classic so tapping "Live pane" is a real change whose (gated) save the
  // back-guard can hold in flight.
  _GatedEngineSaveRepository({
    TerminalEngine initialEngine = TerminalEngine.classicCapture,
  }) : _inner = InMemoryTerminalSettingsRepository(
          initialEngine: initialEngine,
        );

  final InMemoryTerminalSettingsRepository _inner;
  final Completer<void> _engineGate = Completer<void>();
  final Completer<void> _livePaneFocusGate = Completer<void>();
  final Completer<void> _livePaneFitGate = Completer<void>();
  int livePaneFocusSaveCalls = 0;
  int livePaneFitSaveCalls = 0;

  void completeEngineSave() {
    if (!_engineGate.isCompleted) {
      _engineGate.complete();
    }
  }

  void completeLivePaneFocusSave() {
    if (!_livePaneFocusGate.isCompleted) {
      _livePaneFocusGate.complete();
    }
  }

  void completeLivePaneFitSave() {
    if (!_livePaneFitGate.isCompleted) {
      _livePaneFitGate.complete();
    }
  }

  @override
  Future<void> saveEngine(TerminalEngine engine) async {
    await _engineGate.future;
    await _inner.saveEngine(engine);
  }

  @override
  Future<void> saveLivePaneFocus(bool enabled) async {
    livePaneFocusSaveCalls += 1;
    await _livePaneFocusGate.future;
    await _inner.saveLivePaneFocus(enabled);
  }

  @override
  Future<void> saveLivePaneFit(bool enabled) async {
    livePaneFitSaveCalls += 1;
    await _livePaneFitGate.future;
    await _inner.saveLivePaneFit(enabled);
  }

  @override
  Future<TerminalInputMode> loadInputMode() => _inner.loadInputMode();

  @override
  Future<void> saveInputMode(TerminalInputMode mode) =>
      _inner.saveInputMode(mode);

  @override
  Future<TerminalSettings> loadSettings() => _inner.loadSettings();

  @override
  Future<void> saveCaptureLines(int captureLines) =>
      _inner.saveCaptureLines(captureLines);

  @override
  Future<void> saveRefreshRate(TerminalRefreshRatePreset preset) =>
      _inner.saveRefreshRate(preset);

  @override
  Future<void> saveFontSize(TerminalFontSizePreset preset) =>
      _inner.saveFontSize(preset);

  @override
  Future<void> saveKeepScreenOn(bool enabled) =>
      _inner.saveKeepScreenOn(enabled);
}

TerminalEngine _selectedEngine(WidgetTester tester) {
  return tester
      .widget<SegmentedButton<TerminalEngine>>(
        find.byType(SegmentedButton<TerminalEngine>),
      )
      .selected
      .first;
}

AppThemeVariant _selectedThemeVariant(WidgetTester tester) {
  return tester
      .widget<SegmentedButton<AppThemeVariant>>(
        find.byType(SegmentedButton<AppThemeVariant>),
      )
      .selected
      .first;
}

int _selectedCaptureLines(WidgetTester tester) {
  return tester
      .widget<SegmentedButton<int>>(find.byType(SegmentedButton<int>))
      .selected
      .first;
}

TerminalRefreshRatePreset _selectedRefreshRate(WidgetTester tester) {
  return tester
      .widget<SegmentedButton<TerminalRefreshRatePreset>>(
        find.byType(SegmentedButton<TerminalRefreshRatePreset>),
      )
      .selected
      .first;
}

TerminalFontSizePreset _selectedFontSize(WidgetTester tester) {
  return tester
      .widget<SegmentedButton<TerminalFontSizePreset>>(
        find.byType(SegmentedButton<TerminalFontSizePreset>),
      )
      .selected
      .first;
}

Finder _livePaneFocusSwitchFinder() {
  return find.descendant(
    of: find.ancestor(
      of: find.text('Focus live pane'),
      matching: find.byType(SwitchListTile),
    ),
    matching: find.byType(Switch),
  );
}

Finder _livePaneFitSwitchFinder() {
  return find.descendant(
    of: find.ancestor(
      of: find.text('Fit Live window to screen'),
      matching: find.byType(SwitchListTile),
    ),
    matching: find.byType(Switch),
  );
}

Finder _keepScreenOnSwitchFinder() {
  return find.descendant(
    of: find.ancestor(
      of: find.text('Keep screen on'),
      matching: find.byType(SwitchListTile),
    ),
    matching: find.byType(Switch),
  );
}

Switch _livePaneFocusSwitch(WidgetTester tester) {
  return tester.widget<Switch>(_livePaneFocusSwitchFinder());
}

Switch _livePaneFitSwitch(WidgetTester tester) {
  return tester.widget<Switch>(_livePaneFitSwitchFinder());
}

Switch _keepScreenOnSwitch(WidgetTester tester) {
  return tester.widget<Switch>(_keepScreenOnSwitchFinder());
}
