import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/terminal_engine.dart';
import 'package:telemux/models/terminal_font_size.dart';
import 'package:telemux/models/terminal_input_mode.dart';
import 'package:telemux/models/terminal_refresh_rate.dart';
import 'package:telemux/models/terminal_settings.dart';
import 'package:telemux/providers/terminal_settings_provider.dart';
import 'package:telemux/services/settings/terminal_settings_repository.dart';

void main() {
  group('TerminalSettingsController', () {
    test('loads default settings', () async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository();
      final ProviderContainer container = _container(repository);
      addTearDown(container.dispose);

      final TerminalSettings settings = await container.read(
        terminalSettingsProvider.future,
      );

      expect(settings, TerminalSettings.defaults());
    });

    test('saves protected input mode and updates only that field', () async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository();
      final ProviderContainer container = _container(repository);
      addTearDown(container.dispose);

      await container.read(terminalSettingsProvider.future);
      await container
          .read(terminalSettingsProvider.notifier)
          .saveInputMode(TerminalInputMode.protected);

      final TerminalSettings settings =
          container.read(terminalSettingsProvider).value!;
      expect(settings.inputMode, TerminalInputMode.protected);
      expect(settings.captureLines, TerminalSettings.defaultCaptureLines);
      expect(settings.refreshRate, TerminalRefreshRatePreset.balanced);
      expect(settings.fontSize, TerminalFontSizePreset.medium);
      expect(await repository.loadInputMode(), TerminalInputMode.protected);
    });

    test('saves capture lines without touching other fields', () async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository();
      final ProviderContainer container = _container(repository);
      addTearDown(container.dispose);

      await container.read(terminalSettingsProvider.future);
      await container
          .read(terminalSettingsProvider.notifier)
          .saveCaptureLines(5000);

      final TerminalSettings settings =
          container.read(terminalSettingsProvider).value!;
      expect(settings.captureLines, 5000);
      expect(settings.inputMode, TerminalInputMode.directKey);
      expect(settings.refreshRate, TerminalRefreshRatePreset.balanced);
      expect(settings.fontSize, TerminalFontSizePreset.medium);
    });

    test('sanitizes an out-of-range capture lines request', () async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository();
      final ProviderContainer container = _container(repository);
      addTearDown(container.dispose);

      await container.read(terminalSettingsProvider.future);
      await container
          .read(terminalSettingsProvider.notifier)
          .saveCaptureLines(1500);

      expect(
        container.read(terminalSettingsProvider).value!.captureLines,
        TerminalSettings.defaultCaptureLines,
      );
    });

    test('saves refresh rate without touching other fields', () async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository();
      final ProviderContainer container = _container(repository);
      addTearDown(container.dispose);

      await container.read(terminalSettingsProvider.future);
      await container
          .read(terminalSettingsProvider.notifier)
          .saveRefreshRate(TerminalRefreshRatePreset.fast);

      final TerminalSettings settings =
          container.read(terminalSettingsProvider).value!;
      expect(settings.refreshRate, TerminalRefreshRatePreset.fast);
      expect(settings.inputMode, TerminalInputMode.directKey);
      expect(settings.captureLines, TerminalSettings.defaultCaptureLines);
      expect(settings.fontSize, TerminalFontSizePreset.medium);
    });

    test('saves font size without touching other fields', () async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository();
      final ProviderContainer container = _container(repository);
      addTearDown(container.dispose);

      await container.read(terminalSettingsProvider.future);
      await container
          .read(terminalSettingsProvider.notifier)
          .saveFontSize(TerminalFontSizePreset.large);

      final TerminalSettings settings =
          container.read(terminalSettingsProvider).value!;
      expect(settings.fontSize, TerminalFontSizePreset.large);
      expect(settings.inputMode, TerminalInputMode.directKey);
      expect(settings.captureLines, TerminalSettings.defaultCaptureLines);
      expect(settings.refreshRate, TerminalRefreshRatePreset.balanced);
    });

    test('saves the terminal engine without touching other fields', () async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository();
      final ProviderContainer container = _container(repository);
      addTearDown(container.dispose);

      await container.read(terminalSettingsProvider.future);
      await container
          .read(terminalSettingsProvider.notifier)
          .saveEngine(TerminalEngine.liveStream);

      final TerminalSettings settings =
          container.read(terminalSettingsProvider).value!;
      expect(settings.engine, TerminalEngine.liveStream);
      expect(settings.inputMode, TerminalInputMode.directKey);
      expect(settings.captureLines, TerminalSettings.defaultCaptureLines);
      expect(settings.refreshRate, TerminalRefreshRatePreset.balanced);
      expect(settings.fontSize, TerminalFontSizePreset.medium);
      expect(
        (await repository.loadSettings()).engine,
        TerminalEngine.liveStream,
      );
    });

    test('saves live pane focus without touching other fields', () async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository(
        initialInputMode: TerminalInputMode.protected,
        initialCaptureLines: 5000,
        initialRefreshRate: TerminalRefreshRatePreset.fast,
        initialFontSize: TerminalFontSizePreset.large,
        initialEngine: TerminalEngine.classicCapture,
      );
      final ProviderContainer container = _container(repository);
      addTearDown(container.dispose);

      await container.read(terminalSettingsProvider.future);
      await container
          .read(terminalSettingsProvider.notifier)
          .saveLivePaneFocus(false);

      final TerminalSettings settings =
          container.read(terminalSettingsProvider).value!;
      expect(settings.livePaneFocus, isFalse);
      expect(settings.inputMode, TerminalInputMode.protected);
      expect(settings.captureLines, 5000);
      expect(settings.refreshRate, TerminalRefreshRatePreset.fast);
      expect(settings.fontSize, TerminalFontSizePreset.large);
      expect(settings.engine, TerminalEngine.classicCapture);
      expect((await repository.loadSettings()).livePaneFocus, isFalse);
    });

    test('keeps state when saving live pane focus fails', () async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository(
        saveFailure: StateError('storage unavailable'),
      );
      final ProviderContainer container = _container(repository);
      addTearDown(container.dispose);

      final TerminalSettings before = await container.read(
        terminalSettingsProvider.future,
      );

      await expectLater(
        container.read(terminalSettingsProvider.notifier).saveLivePaneFocus(
              false,
            ),
        throwsA(isA<StateError>()),
      );

      expect(container.read(terminalSettingsProvider).value, before);
      expect((await repository.loadSettings()).livePaneFocus, isTrue);
    });

    test('saves live pane fit without touching other fields', () async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository(
        initialInputMode: TerminalInputMode.protected,
        initialCaptureLines: 5000,
        initialRefreshRate: TerminalRefreshRatePreset.fast,
        initialFontSize: TerminalFontSizePreset.large,
        initialEngine: TerminalEngine.classicCapture,
        initialLivePaneFocus: false,
      );
      final ProviderContainer container = _container(repository);
      addTearDown(container.dispose);

      await container.read(terminalSettingsProvider.future);
      await container
          .read(terminalSettingsProvider.notifier)
          .saveLivePaneFit(false);

      final TerminalSettings settings =
          container.read(terminalSettingsProvider).value!;
      expect(settings.livePaneFit, isFalse);
      expect(settings.livePaneFocus, isFalse);
      expect(settings.inputMode, TerminalInputMode.protected);
      expect(settings.captureLines, 5000);
      expect(settings.refreshRate, TerminalRefreshRatePreset.fast);
      expect(settings.fontSize, TerminalFontSizePreset.large);
      expect(settings.engine, TerminalEngine.classicCapture);
      expect((await repository.loadSettings()).livePaneFit, isFalse);
    });

    test('keeps state when saving live pane fit fails', () async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository(
        saveFailure: StateError('storage unavailable'),
      );
      final ProviderContainer container = _container(repository);
      addTearDown(container.dispose);

      final TerminalSettings before = await container.read(
        terminalSettingsProvider.future,
      );

      await expectLater(
        container.read(terminalSettingsProvider.notifier).saveLivePaneFit(
              false,
            ),
        throwsA(isA<StateError>()),
      );

      expect(container.read(terminalSettingsProvider).value, before);
      expect((await repository.loadSettings()).livePaneFit, isTrue);
    });

    test('saves keep screen on without touching other fields', () async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository(
        initialInputMode: TerminalInputMode.protected,
        initialCaptureLines: 5000,
        initialRefreshRate: TerminalRefreshRatePreset.fast,
        initialFontSize: TerminalFontSizePreset.large,
        initialEngine: TerminalEngine.classicCapture,
        initialLivePaneFocus: false,
        initialLivePaneFit: false,
      );
      final ProviderContainer container = _container(repository);
      addTearDown(container.dispose);

      await container.read(terminalSettingsProvider.future);
      await container
          .read(terminalSettingsProvider.notifier)
          .saveKeepScreenOn(false);

      final TerminalSettings settings =
          container.read(terminalSettingsProvider).value!;
      expect(settings.keepScreenOn, isFalse);
      expect(settings.livePaneFit, isFalse);
      expect(settings.livePaneFocus, isFalse);
      expect(settings.inputMode, TerminalInputMode.protected);
      expect(settings.captureLines, 5000);
      expect(settings.refreshRate, TerminalRefreshRatePreset.fast);
      expect(settings.fontSize, TerminalFontSizePreset.large);
      expect(settings.engine, TerminalEngine.classicCapture);
      expect((await repository.loadSettings()).keepScreenOn, isFalse);
    });

    test('keeps state when saving keep screen on fails', () async {
      final InMemoryTerminalSettingsRepository repository =
          InMemoryTerminalSettingsRepository(
        saveFailure: StateError('storage unavailable'),
      );
      final ProviderContainer container = _container(repository);
      addTearDown(container.dispose);

      final TerminalSettings before = await container.read(
        terminalSettingsProvider.future,
      );

      await expectLater(
        container.read(terminalSettingsProvider.notifier).saveKeepScreenOn(
              false,
            ),
        throwsA(isA<StateError>()),
      );

      expect(container.read(terminalSettingsProvider).value, before);
      expect((await repository.loadSettings()).keepScreenOn, isTrue);
    });
  });
}

ProviderContainer _container(TerminalSettingsRepository repository) {
  return ProviderContainer(
    overrides: [
      terminalSettingsRepositoryProvider.overrideWith((Ref ref) {
        return repository;
      }),
    ],
  );
}
