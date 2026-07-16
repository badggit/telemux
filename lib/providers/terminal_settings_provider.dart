import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/models/terminal_engine.dart';
import 'package:telemux/models/terminal_font_size.dart';
import 'package:telemux/models/terminal_input_mode.dart';
import 'package:telemux/models/terminal_refresh_rate.dart';
import 'package:telemux/models/terminal_settings.dart';
import 'package:telemux/services/settings/terminal_settings_repository.dart';

final Provider<TerminalSettingsRepository> terminalSettingsRepositoryProvider =
    Provider<TerminalSettingsRepository>((Ref ref) {
  return SharedPreferencesTerminalSettingsRepository();
});

final AsyncNotifierProvider<TerminalSettingsController, TerminalSettings>
    terminalSettingsProvider =
    AsyncNotifierProvider<TerminalSettingsController, TerminalSettings>(
  TerminalSettingsController.new,
);

final class TerminalSettingsController extends AsyncNotifier<TerminalSettings> {
  @override
  Future<TerminalSettings> build() {
    return ref.watch(terminalSettingsRepositoryProvider).loadSettings();
  }

  Future<void> saveInputMode(TerminalInputMode mode) => _saveField(
        (TerminalSettingsRepository repository) =>
            repository.saveInputMode(mode),
        (TerminalSettings current) => current.copyWith(inputMode: mode),
      );

  Future<void> saveCaptureLines(int captureLines) {
    final int sanitized = TerminalSettings.sanitizeCaptureLines(captureLines);
    return _saveField(
      (TerminalSettingsRepository repository) =>
          repository.saveCaptureLines(sanitized),
      (TerminalSettings current) => current.copyWith(captureLines: sanitized),
    );
  }

  Future<void> saveRefreshRate(TerminalRefreshRatePreset preset) => _saveField(
        (TerminalSettingsRepository repository) =>
            repository.saveRefreshRate(preset),
        (TerminalSettings current) => current.copyWith(refreshRate: preset),
      );

  Future<void> saveFontSize(TerminalFontSizePreset preset) => _saveField(
        (TerminalSettingsRepository repository) =>
            repository.saveFontSize(preset),
        (TerminalSettings current) => current.copyWith(fontSize: preset),
      );

  Future<void> saveEngine(TerminalEngine engine) => _saveField(
        (TerminalSettingsRepository repository) =>
            repository.saveEngine(engine),
        (TerminalSettings current) => current.copyWith(engine: engine),
      );

  Future<void> saveLivePaneFocus(bool enabled) => _saveField(
        (TerminalSettingsRepository repository) =>
            repository.saveLivePaneFocus(enabled),
        (TerminalSettings current) => current.copyWith(livePaneFocus: enabled),
      );

  Future<void> saveLivePaneFit(bool enabled) => _saveField(
        (TerminalSettingsRepository repository) =>
            repository.saveLivePaneFit(enabled),
        (TerminalSettings current) => current.copyWith(livePaneFit: enabled),
      );

  Future<void> saveKeepScreenOn(bool enabled) => _saveField(
        (TerminalSettingsRepository repository) =>
            repository.saveKeepScreenOn(enabled),
        (TerminalSettings current) => current.copyWith(keepScreenOn: enabled),
      );

  Future<void> _saveField(
    Future<void> Function(TerminalSettingsRepository repository) persist,
    TerminalSettings Function(TerminalSettings current) apply,
  ) async {
    final TerminalSettingsRepository repository = ref.read(
      terminalSettingsRepositoryProvider,
    );
    await persist(repository);
    final TerminalSettings current =
        state.value ?? await repository.loadSettings();
    state = AsyncData<TerminalSettings>(apply(current));
  }
}
