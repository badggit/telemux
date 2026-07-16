import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/terminal_engine.dart';
import 'package:telemux/models/terminal_font_size.dart';
import 'package:telemux/models/terminal_input_mode.dart';
import 'package:telemux/models/terminal_refresh_rate.dart';
import 'package:telemux/models/terminal_settings.dart';
import 'package:telemux/services/settings/terminal_settings_repository.dart';

void main() {
  group('SharedPreferencesTerminalSettingsRepository', () {
    test('saves and loads protected input mode', () async {
      final _FakeTerminalSettingsStore store = _FakeTerminalSettingsStore();
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(store: store);

      await repository.saveInputMode(TerminalInputMode.protected);

      expect(
        store.values[SharedPreferencesTerminalSettingsRepository.inputModeKey],
        TerminalInputMode.protected.storageValue,
      );
      expect(await repository.loadInputMode(), TerminalInputMode.protected);
    });

    test('missing input mode defaults to direct key mode', () async {
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(
        store: _FakeTerminalSettingsStore(),
      );

      expect(await repository.loadInputMode(), TerminalInputMode.directKey);
    });

    test('invalid stored input mode defaults to direct key mode', () async {
      final _FakeTerminalSettingsStore store = _FakeTerminalSettingsStore(
        values: <String, String>{
          SharedPreferencesTerminalSettingsRepository.inputModeKey: 'invalid',
        },
      );
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(store: store);

      expect(await repository.loadInputMode(), TerminalInputMode.directKey);
    });

    test('storage read failure defaults without leaking platform details',
        () async {
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(
        store: _FakeTerminalSettingsStore(
          getFailure: Exception('platform path /home/me leaked'),
        ),
      );

      expect(await repository.loadInputMode(), TerminalInputMode.directKey);
    });
  });

  group('SharedPreferencesTerminalSettingsRepository settings', () {
    test('missing keys load the defaults', () async {
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(
        store: _FakeTerminalSettingsStore(),
      );

      expect(await repository.loadSettings(), TerminalSettings.defaults());
    });

    test(
        'round-trips capture lines, refresh rate, font size, and live settings',
        () async {
      final _FakeTerminalSettingsStore store = _FakeTerminalSettingsStore();
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(store: store);

      await repository.saveInputMode(TerminalInputMode.protected);
      await repository.saveCaptureLines(5000);
      await repository.saveRefreshRate(TerminalRefreshRatePreset.fast);
      await repository.saveFontSize(TerminalFontSizePreset.large);
      await repository.saveLivePaneFocus(false);
      await repository.saveLivePaneFit(false);
      await repository.saveKeepScreenOn(false);

      final TerminalSettings settings = await repository.loadSettings();
      expect(settings.inputMode, TerminalInputMode.protected);
      expect(settings.captureLines, 5000);
      expect(settings.refreshRate, TerminalRefreshRatePreset.fast);
      expect(settings.fontSize, TerminalFontSizePreset.large);
      expect(settings.livePaneFocus, isFalse);
      expect(settings.livePaneFit, isFalse);
      expect(settings.keepScreenOn, isFalse);
      expect(
        store.values[
            SharedPreferencesTerminalSettingsRepository.captureLinesKey],
        '5000',
      );
      expect(
        store.values[
            SharedPreferencesTerminalSettingsRepository.livePaneFocusKey],
        'disabled',
      );
      expect(
        store
            .values[SharedPreferencesTerminalSettingsRepository.livePaneFitKey],
        'disabled',
      );
    });

    test('invalid stored values fall back to defaults per field', () async {
      final _FakeTerminalSettingsStore store = _FakeTerminalSettingsStore(
        values: <String, String>{
          SharedPreferencesTerminalSettingsRepository.captureLinesKey: '1500',
          SharedPreferencesTerminalSettingsRepository.refreshRateKey: 'bogus',
          SharedPreferencesTerminalSettingsRepository.fontSizeKey: 'bogus',
          SharedPreferencesTerminalSettingsRepository.engineKey: 'bogus',
          SharedPreferencesTerminalSettingsRepository.livePaneFocusKey: 'bogus',
          SharedPreferencesTerminalSettingsRepository.livePaneFitKey: 'bogus',
          SharedPreferencesTerminalSettingsRepository.keepScreenOnKey: 'bogus',
        },
      );
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(store: store);

      final TerminalSettings settings = await repository.loadSettings();
      expect(settings.captureLines, TerminalSettings.defaultCaptureLines);
      expect(settings.refreshRate, TerminalRefreshRatePreset.balanced);
      expect(settings.fontSize, TerminalFontSizePreset.medium);
      expect(settings.engine, TerminalEngine.liveStream);
      expect(settings.livePaneFocus, isTrue);
      expect(settings.livePaneFit, isTrue);
      expect(settings.keepScreenOn, isTrue);
    });

    test('missing live pane focus defaults without changing other settings',
        () async {
      final _FakeTerminalSettingsStore store = _FakeTerminalSettingsStore(
        values: <String, String>{
          SharedPreferencesTerminalSettingsRepository.inputModeKey:
              TerminalInputMode.protected.storageValue,
          SharedPreferencesTerminalSettingsRepository.captureLinesKey: '5000',
          SharedPreferencesTerminalSettingsRepository.refreshRateKey:
              TerminalRefreshRatePreset.fast.storageValue,
          SharedPreferencesTerminalSettingsRepository.fontSizeKey:
              TerminalFontSizePreset.large.storageValue,
          SharedPreferencesTerminalSettingsRepository.engineKey:
              TerminalEngine.classicCapture.storageValue,
        },
      );
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(store: store);

      final TerminalSettings settings = await repository.loadSettings();

      expect(settings.inputMode, TerminalInputMode.protected);
      expect(settings.captureLines, 5000);
      expect(settings.refreshRate, TerminalRefreshRatePreset.fast);
      expect(settings.fontSize, TerminalFontSizePreset.large);
      expect(settings.engine, TerminalEngine.classicCapture);
      expect(settings.livePaneFocus, isTrue);
    });

    test('malformed live pane focus defaults without changing other settings',
        () async {
      final _FakeTerminalSettingsStore store = _FakeTerminalSettingsStore(
        values: <String, String>{
          SharedPreferencesTerminalSettingsRepository.inputModeKey:
              TerminalInputMode.protected.storageValue,
          SharedPreferencesTerminalSettingsRepository.captureLinesKey: '5000',
          SharedPreferencesTerminalSettingsRepository.refreshRateKey:
              TerminalRefreshRatePreset.fast.storageValue,
          SharedPreferencesTerminalSettingsRepository.fontSizeKey:
              TerminalFontSizePreset.large.storageValue,
          SharedPreferencesTerminalSettingsRepository.engineKey:
              TerminalEngine.classicCapture.storageValue,
          SharedPreferencesTerminalSettingsRepository.livePaneFocusKey:
              'unexpected',
        },
      );
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(store: store);

      final TerminalSettings settings = await repository.loadSettings();

      expect(settings.inputMode, TerminalInputMode.protected);
      expect(settings.captureLines, 5000);
      expect(settings.refreshRate, TerminalRefreshRatePreset.fast);
      expect(settings.fontSize, TerminalFontSizePreset.large);
      expect(settings.engine, TerminalEngine.classicCapture);
      expect(settings.livePaneFocus, isTrue);
    });

    test(
        'a live pane focus read failure defaults without changing other settings',
        () async {
      final _FakeTerminalSettingsStore store = _FakeTerminalSettingsStore(
        values: <String, String>{
          SharedPreferencesTerminalSettingsRepository.inputModeKey:
              TerminalInputMode.protected.storageValue,
          SharedPreferencesTerminalSettingsRepository.captureLinesKey: '5000',
          SharedPreferencesTerminalSettingsRepository.refreshRateKey:
              TerminalRefreshRatePreset.fast.storageValue,
          SharedPreferencesTerminalSettingsRepository.fontSizeKey:
              TerminalFontSizePreset.large.storageValue,
          SharedPreferencesTerminalSettingsRepository.engineKey:
              TerminalEngine.classicCapture.storageValue,
        },
        getFailures: <String, Object>{
          SharedPreferencesTerminalSettingsRepository.livePaneFocusKey:
              StateError('unavailable'),
        },
      );
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(store: store);

      final TerminalSettings settings = await repository.loadSettings();

      expect(settings.inputMode, TerminalInputMode.protected);
      expect(settings.captureLines, 5000);
      expect(settings.refreshRate, TerminalRefreshRatePreset.fast);
      expect(settings.fontSize, TerminalFontSizePreset.large);
      expect(settings.engine, TerminalEngine.classicCapture);
      expect(settings.livePaneFocus, isTrue);
    });

    test('round-trips both live pane focus values', () async {
      final _FakeTerminalSettingsStore store = _FakeTerminalSettingsStore();
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(store: store);

      await repository.saveLivePaneFocus(false);
      expect((await repository.loadSettings()).livePaneFocus, isFalse);

      await repository.saveLivePaneFocus(true);
      expect((await repository.loadSettings()).livePaneFocus, isTrue);
      expect(
        store.values[
            SharedPreferencesTerminalSettingsRepository.livePaneFocusKey],
        'enabled',
      );
    });

    test('missing live pane fit defaults without changing other settings',
        () async {
      final _FakeTerminalSettingsStore store = _FakeTerminalSettingsStore(
        values: <String, String>{
          SharedPreferencesTerminalSettingsRepository.inputModeKey:
              TerminalInputMode.protected.storageValue,
          SharedPreferencesTerminalSettingsRepository.captureLinesKey: '5000',
          SharedPreferencesTerminalSettingsRepository.refreshRateKey:
              TerminalRefreshRatePreset.fast.storageValue,
          SharedPreferencesTerminalSettingsRepository.fontSizeKey:
              TerminalFontSizePreset.large.storageValue,
          SharedPreferencesTerminalSettingsRepository.engineKey:
              TerminalEngine.classicCapture.storageValue,
          SharedPreferencesTerminalSettingsRepository.livePaneFocusKey:
              'disabled',
        },
      );
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(store: store);

      final TerminalSettings settings = await repository.loadSettings();

      expect(settings.inputMode, TerminalInputMode.protected);
      expect(settings.captureLines, 5000);
      expect(settings.refreshRate, TerminalRefreshRatePreset.fast);
      expect(settings.fontSize, TerminalFontSizePreset.large);
      expect(settings.engine, TerminalEngine.classicCapture);
      expect(settings.livePaneFocus, isFalse);
      expect(settings.livePaneFit, isTrue);
    });

    test('malformed live pane fit defaults without changing other settings',
        () async {
      final _FakeTerminalSettingsStore store = _FakeTerminalSettingsStore(
        values: <String, String>{
          SharedPreferencesTerminalSettingsRepository.inputModeKey:
              TerminalInputMode.protected.storageValue,
          SharedPreferencesTerminalSettingsRepository.captureLinesKey: '5000',
          SharedPreferencesTerminalSettingsRepository.refreshRateKey:
              TerminalRefreshRatePreset.fast.storageValue,
          SharedPreferencesTerminalSettingsRepository.fontSizeKey:
              TerminalFontSizePreset.large.storageValue,
          SharedPreferencesTerminalSettingsRepository.engineKey:
              TerminalEngine.classicCapture.storageValue,
          SharedPreferencesTerminalSettingsRepository.livePaneFocusKey:
              'disabled',
          SharedPreferencesTerminalSettingsRepository.livePaneFitKey:
              'unexpected',
        },
      );
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(store: store);

      final TerminalSettings settings = await repository.loadSettings();

      expect(settings.inputMode, TerminalInputMode.protected);
      expect(settings.captureLines, 5000);
      expect(settings.refreshRate, TerminalRefreshRatePreset.fast);
      expect(settings.fontSize, TerminalFontSizePreset.large);
      expect(settings.engine, TerminalEngine.classicCapture);
      expect(settings.livePaneFocus, isFalse);
      expect(settings.livePaneFit, isTrue);
    });

    test(
        'a live pane fit read failure defaults without changing other settings',
        () async {
      final _FakeTerminalSettingsStore store = _FakeTerminalSettingsStore(
        values: <String, String>{
          SharedPreferencesTerminalSettingsRepository.inputModeKey:
              TerminalInputMode.protected.storageValue,
          SharedPreferencesTerminalSettingsRepository.captureLinesKey: '5000',
          SharedPreferencesTerminalSettingsRepository.refreshRateKey:
              TerminalRefreshRatePreset.fast.storageValue,
          SharedPreferencesTerminalSettingsRepository.fontSizeKey:
              TerminalFontSizePreset.large.storageValue,
          SharedPreferencesTerminalSettingsRepository.engineKey:
              TerminalEngine.classicCapture.storageValue,
          SharedPreferencesTerminalSettingsRepository.livePaneFocusKey:
              'disabled',
        },
        getFailures: <String, Object>{
          SharedPreferencesTerminalSettingsRepository.livePaneFitKey:
              StateError('unavailable'),
        },
      );
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(store: store);

      final TerminalSettings settings = await repository.loadSettings();

      expect(settings.inputMode, TerminalInputMode.protected);
      expect(settings.captureLines, 5000);
      expect(settings.refreshRate, TerminalRefreshRatePreset.fast);
      expect(settings.fontSize, TerminalFontSizePreset.large);
      expect(settings.engine, TerminalEngine.classicCapture);
      expect(settings.livePaneFocus, isFalse);
      expect(settings.livePaneFit, isTrue);
    });

    test('round-trips both live pane fit values', () async {
      final _FakeTerminalSettingsStore store = _FakeTerminalSettingsStore();
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(store: store);

      await repository.saveLivePaneFit(false);
      expect((await repository.loadSettings()).livePaneFit, isFalse);

      await repository.saveLivePaneFit(true);
      expect((await repository.loadSettings()).livePaneFit, isTrue);
      expect(
        store
            .values[SharedPreferencesTerminalSettingsRepository.livePaneFitKey],
        'enabled',
      );
    });

    test('missing keep screen on defaults to true', () async {
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(
        store: _FakeTerminalSettingsStore(),
      );

      expect((await repository.loadSettings()).keepScreenOn, isTrue);
    });

    test('round-trips both keep screen on values', () async {
      final _FakeTerminalSettingsStore store = _FakeTerminalSettingsStore();
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(store: store);

      await repository.saveKeepScreenOn(false);
      expect((await repository.loadSettings()).keepScreenOn, isFalse);

      await repository.saveKeepScreenOn(true);
      expect((await repository.loadSettings()).keepScreenOn, isTrue);
      expect(
        store
            .values[SharedPreferencesTerminalSettingsRepository.keepScreenOnKey],
        'enabled',
      );
    });

    test('round-trips the terminal engine preference', () async {
      final _FakeTerminalSettingsStore store = _FakeTerminalSettingsStore();
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(store: store);

      await repository.saveEngine(TerminalEngine.liveStream);

      expect(
        store.values[SharedPreferencesTerminalSettingsRepository.engineKey],
        TerminalEngine.liveStream.storageValue,
      );
      expect(
        (await repository.loadSettings()).engine,
        TerminalEngine.liveStream,
      );
    });

    test('non-numeric capture lines fall back to the default', () async {
      final _FakeTerminalSettingsStore store = _FakeTerminalSettingsStore(
        values: <String, String>{
          SharedPreferencesTerminalSettingsRepository.captureLinesKey: 'abc',
        },
      );
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(store: store);

      expect(
        (await repository.loadSettings()).captureLines,
        TerminalSettings.defaultCaptureLines,
      );
    });

    test('storage read failure loads defaults without leaking details',
        () async {
      final SharedPreferencesTerminalSettingsRepository repository =
          SharedPreferencesTerminalSettingsRepository(
        store: _FakeTerminalSettingsStore(
          getFailure: Exception('platform path /home/me leaked'),
        ),
      );

      expect(await repository.loadSettings(), TerminalSettings.defaults());
    });
  });

  group('InMemoryTerminalSettingsRepository', () {
    test('defaults and saves mode for provider tests', () async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository();

      expect(await repository.loadInputMode(), TerminalInputMode.directKey);

      await repository.saveInputMode(TerminalInputMode.protected);

      expect(await repository.loadInputMode(), TerminalInputMode.protected);
    });

    test('round-trips the full settings object', () async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository();

      expect(
        await repository.loadSettings(),
        TerminalSettings.defaults(),
      );

      await repository.saveCaptureLines(2000);
      await repository.saveRefreshRate(TerminalRefreshRatePreset.powerSaver);
      await repository.saveFontSize(TerminalFontSizePreset.small);
      await repository.saveLivePaneFocus(false);
      await repository.saveLivePaneFit(false);
      await repository.saveKeepScreenOn(false);

      final TerminalSettings settings = await repository.loadSettings();
      expect(settings.captureLines, 2000);
      expect(settings.refreshRate, TerminalRefreshRatePreset.powerSaver);
      expect(settings.fontSize, TerminalFontSizePreset.small);
      expect(settings.livePaneFocus, isFalse);
      expect(settings.livePaneFit, isFalse);
      expect(settings.keepScreenOn, isFalse);
    });

    test('honors seeded initial settings', () async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository(
        initialCaptureLines: 5000,
        initialRefreshRate: TerminalRefreshRatePreset.fast,
        initialFontSize: TerminalFontSizePreset.large,
        initialEngine: TerminalEngine.liveStream,
        initialLivePaneFocus: false,
        initialLivePaneFit: false,
        initialKeepScreenOn: false,
      );

      final TerminalSettings settings = await repository.loadSettings();
      expect(settings.captureLines, 5000);
      expect(settings.refreshRate, TerminalRefreshRatePreset.fast);
      expect(settings.fontSize, TerminalFontSizePreset.large);
      expect(settings.engine, TerminalEngine.liveStream);
      expect(settings.livePaneFocus, isFalse);
      expect(settings.livePaneFit, isFalse);
      expect(settings.keepScreenOn, isFalse);
    });

    test('defaults the engine to the model default and round-trips a save',
        () async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository();

      expect(
        (await repository.loadSettings()).engine,
        TerminalSettings.defaults().engine,
      );

      await repository.saveEngine(TerminalEngine.liveStream);
      await repository.saveLivePaneFocus(false);
      await repository.saveLivePaneFit(false);

      expect(
        (await repository.loadSettings()).engine,
        TerminalEngine.liveStream,
      );
      expect((await repository.loadSettings()).livePaneFocus, isFalse);
      expect((await repository.loadSettings()).livePaneFit, isFalse);
    });
  });
}

final class _FakeTerminalSettingsStore implements TerminalSettingsStore {
  _FakeTerminalSettingsStore({
    Map<String, String>? values,
    this.getFailure,
    Map<String, Object>? getFailures,
  })  : values = values == null
            ? <String, String>{}
            : Map<String, String>.of(values),
        getFailures = getFailures == null
            ? <String, Object>{}
            : Map<String, Object>.of(getFailures);

  final Map<String, String> values;
  final Object? getFailure;
  final Map<String, Object> getFailures;

  @override
  Future<String?> getString(String key) async {
    final Object? failure = getFailure;
    if (failure != null) {
      throw failure;
    }

    final Object? keyFailure = getFailures[key];
    if (keyFailure != null) {
      throw keyFailure;
    }

    return values[key];
  }

  @override
  Future<void> setString(String key, String value) async {
    values[key] = value;
  }
}
