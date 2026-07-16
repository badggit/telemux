import 'package:shared_preferences/shared_preferences.dart';
import 'package:telemux/models/terminal_engine.dart';
import 'package:telemux/models/terminal_font_size.dart';
import 'package:telemux/models/terminal_input_mode.dart';
import 'package:telemux/models/terminal_refresh_rate.dart';
import 'package:telemux/models/terminal_settings.dart';

abstract interface class TerminalSettingsStore {
  Future<String?> getString(String key);

  Future<void> setString(String key, String value);
}

abstract interface class TerminalSettingsRepository {
  Future<TerminalInputMode> loadInputMode();

  Future<void> saveInputMode(TerminalInputMode mode);

  Future<TerminalSettings> loadSettings();

  Future<void> saveCaptureLines(int captureLines);

  Future<void> saveRefreshRate(TerminalRefreshRatePreset preset);

  Future<void> saveFontSize(TerminalFontSizePreset preset);

  Future<void> saveEngine(TerminalEngine engine);

  Future<void> saveLivePaneFocus(bool enabled);

  Future<void> saveLivePaneFit(bool enabled);

  Future<void> saveKeepScreenOn(bool enabled);
}

final class InMemoryTerminalSettingsRepository
    implements TerminalSettingsRepository {
  InMemoryTerminalSettingsRepository({
    TerminalInputMode? initialInputMode,
    int? initialCaptureLines,
    TerminalRefreshRatePreset? initialRefreshRate,
    TerminalFontSizePreset? initialFontSize,
    TerminalEngine? initialEngine,
    bool? initialLivePaneFocus,
    bool? initialLivePaneFit,
    bool? initialKeepScreenOn,
    this.loadFailure,
    this.saveFailure,
  })  : _inputMode = initialInputMode,
        _captureLines = TerminalSettings.sanitizeCaptureLines(
          initialCaptureLines,
        ),
        _refreshRate = initialRefreshRate ?? TerminalRefreshRatePreset.balanced,
        _fontSize = initialFontSize ?? TerminalFontSizePreset.medium,
        _engine = initialEngine ?? TerminalSettings.defaults().engine,
        _livePaneFocus =
            initialLivePaneFocus ?? TerminalSettings.defaultLivePaneFocus,
        _livePaneFit =
            initialLivePaneFit ?? TerminalSettings.defaultLivePaneFit,
        _keepScreenOn =
            initialKeepScreenOn ?? TerminalSettings.defaultKeepScreenOn;

  TerminalInputMode? _inputMode;
  int _captureLines;
  TerminalRefreshRatePreset _refreshRate;
  TerminalFontSizePreset _fontSize;
  TerminalEngine _engine;
  bool _livePaneFocus;
  bool _livePaneFit;
  bool _keepScreenOn;
  final Object? loadFailure;
  final Object? saveFailure;

  @override
  Future<TerminalInputMode> loadInputMode() async {
    final Object? failure = loadFailure;
    if (failure != null) {
      throw failure;
    }

    return _inputMode ?? TerminalInputMode.directKey;
  }

  @override
  Future<void> saveInputMode(TerminalInputMode mode) async {
    final Object? failure = saveFailure;
    if (failure != null) {
      throw failure;
    }

    _inputMode = mode;
  }

  @override
  Future<TerminalSettings> loadSettings() async {
    final Object? failure = loadFailure;
    if (failure != null) {
      throw failure;
    }

    return TerminalSettings(
      inputMode: _inputMode ?? TerminalInputMode.directKey,
      captureLines: _captureLines,
      refreshRate: _refreshRate,
      fontSize: _fontSize,
      engine: _engine,
      livePaneFocus: _livePaneFocus,
      livePaneFit: _livePaneFit,
      keepScreenOn: _keepScreenOn,
    );
  }

  @override
  Future<void> saveCaptureLines(int captureLines) async {
    final Object? failure = saveFailure;
    if (failure != null) {
      throw failure;
    }

    _captureLines = TerminalSettings.sanitizeCaptureLines(captureLines);
  }

  @override
  Future<void> saveRefreshRate(TerminalRefreshRatePreset preset) async {
    final Object? failure = saveFailure;
    if (failure != null) {
      throw failure;
    }

    _refreshRate = preset;
  }

  @override
  Future<void> saveFontSize(TerminalFontSizePreset preset) async {
    final Object? failure = saveFailure;
    if (failure != null) {
      throw failure;
    }

    _fontSize = preset;
  }

  @override
  Future<void> saveEngine(TerminalEngine engine) async {
    final Object? failure = saveFailure;
    if (failure != null) {
      throw failure;
    }

    _engine = engine;
  }

  @override
  Future<void> saveLivePaneFocus(bool enabled) async {
    final Object? failure = saveFailure;
    if (failure != null) {
      throw failure;
    }

    _livePaneFocus = enabled;
  }

  @override
  Future<void> saveLivePaneFit(bool enabled) async {
    final Object? failure = saveFailure;
    if (failure != null) {
      throw failure;
    }

    _livePaneFit = enabled;
  }

  @override
  Future<void> saveKeepScreenOn(bool enabled) async {
    final Object? failure = saveFailure;
    if (failure != null) {
      throw failure;
    }

    _keepScreenOn = enabled;
  }
}

final class SharedPreferencesTerminalSettingsRepository
    implements TerminalSettingsRepository {
  SharedPreferencesTerminalSettingsRepository({
    TerminalSettingsStore? store,
  }) : _store = store ?? SharedPreferencesTerminalSettingsStore();

  static const String inputModeKey = 'telemux.terminal.input_mode.v1';
  static const String captureLinesKey = 'telemux.terminal.capture_lines.v1';
  static const String refreshRateKey = 'telemux.terminal.refresh_rate.v1';
  static const String fontSizeKey = 'telemux.terminal.font_size.v1';
  static const String engineKey = 'telemux.terminal.engine.v1';
  static const String livePaneFocusKey = 'telemux.terminal.live_pane_focus.v1';
  static const String livePaneFitKey = 'telemux.terminal.live_pane_fit.v1';
  static const String keepScreenOnKey = 'telemux.terminal.keep_screen_on.v1';
  static const String _livePaneFocusEnabledValue = 'enabled';
  static const String _livePaneFocusDisabledValue = 'disabled';
  static const String _livePaneFitEnabledValue = 'enabled';
  static const String _livePaneFitDisabledValue = 'disabled';

  final TerminalSettingsStore _store;

  @override
  Future<TerminalInputMode> loadInputMode() async {
    try {
      final String? storedValue = await _store.getString(inputModeKey);
      return TerminalInputMode.fromStorageValue(storedValue);
    } on Object {
      return TerminalInputMode.directKey;
    }
  }

  @override
  Future<void> saveInputMode(TerminalInputMode mode) async {
    await _store.setString(inputModeKey, mode.storageValue);
  }

  @override
  Future<TerminalSettings> loadSettings() async {
    try {
      final TerminalInputMode inputMode = await loadInputMode();
      final String? captureLinesValue = await _store.getString(captureLinesKey);
      final String? refreshRateValue = await _store.getString(refreshRateKey);
      final String? fontSizeValue = await _store.getString(fontSizeKey);
      final String? engineValue = await _store.getString(engineKey);
      final bool livePaneFocus = await _loadLivePaneFocus();
      final bool livePaneFit = await _loadLivePaneFit();
      final bool keepScreenOn = await _loadKeepScreenOn();

      return TerminalSettings(
        inputMode: inputMode,
        captureLines: TerminalSettings.sanitizeCaptureLines(
          int.tryParse(captureLinesValue ?? ''),
        ),
        refreshRate: TerminalRefreshRatePreset.fromStorageValue(
          refreshRateValue,
        ),
        fontSize: TerminalFontSizePreset.fromStorageValue(fontSizeValue),
        engine: TerminalEngine.fromStorageValue(engineValue),
        livePaneFocus: livePaneFocus,
        livePaneFit: livePaneFit,
        keepScreenOn: keepScreenOn,
      );
    } on Object {
      return TerminalSettings.defaults();
    }
  }

  @override
  Future<void> saveCaptureLines(int captureLines) async {
    final int sanitized = TerminalSettings.sanitizeCaptureLines(captureLines);
    await _store.setString(captureLinesKey, sanitized.toString());
  }

  @override
  Future<void> saveRefreshRate(TerminalRefreshRatePreset preset) async {
    await _store.setString(refreshRateKey, preset.storageValue);
  }

  @override
  Future<void> saveFontSize(TerminalFontSizePreset preset) async {
    await _store.setString(fontSizeKey, preset.storageValue);
  }

  @override
  Future<void> saveEngine(TerminalEngine engine) async {
    await _store.setString(engineKey, engine.storageValue);
  }

  @override
  Future<void> saveLivePaneFocus(bool enabled) async {
    await _store.setString(
      livePaneFocusKey,
      enabled ? _livePaneFocusEnabledValue : _livePaneFocusDisabledValue,
    );
  }

  @override
  Future<void> saveLivePaneFit(bool enabled) async {
    await _store.setString(
      livePaneFitKey,
      enabled ? _livePaneFitEnabledValue : _livePaneFitDisabledValue,
    );
  }

  @override
  Future<void> saveKeepScreenOn(bool enabled) async {
    await _store.setString(
      keepScreenOnKey,
      enabled ? _livePaneFitEnabledValue : _livePaneFitDisabledValue,
    );
  }

  Future<bool> _loadLivePaneFocus() async {
    try {
      final String? storedValue = await _store.getString(livePaneFocusKey);
      return switch (storedValue) {
        _livePaneFocusEnabledValue => true,
        _livePaneFocusDisabledValue => false,
        _ => TerminalSettings.defaultLivePaneFocus,
      };
    } on Object {
      return TerminalSettings.defaultLivePaneFocus;
    }
  }

  Future<bool> _loadLivePaneFit() async {
    try {
      final String? storedValue = await _store.getString(livePaneFitKey);
      return switch (storedValue) {
        _livePaneFitEnabledValue => true,
        _livePaneFitDisabledValue => false,
        _ => TerminalSettings.defaultLivePaneFit,
      };
    } on Object {
      return TerminalSettings.defaultLivePaneFit;
    }
  }

  Future<bool> _loadKeepScreenOn() async {
    try {
      final String? storedValue = await _store.getString(keepScreenOnKey);
      return switch (storedValue) {
        _livePaneFitEnabledValue => true,
        _livePaneFitDisabledValue => false,
        _ => TerminalSettings.defaultKeepScreenOn,
      };
    } on Object {
      return TerminalSettings.defaultKeepScreenOn;
    }
  }
}

final class SharedPreferencesTerminalSettingsStore
    implements TerminalSettingsStore {
  SharedPreferencesTerminalSettingsStore({
    SharedPreferencesAsync? preferences,
  }) : _preferences = preferences ?? SharedPreferencesAsync();

  final SharedPreferencesAsync _preferences;

  @override
  Future<String?> getString(String key) {
    return _preferences.getString(key);
  }

  @override
  Future<void> setString(String key, String value) {
    return _preferences.setString(key, value);
  }
}
