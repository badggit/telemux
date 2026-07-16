import 'package:telemux/models/terminal_engine.dart';
import 'package:telemux/models/terminal_font_size.dart';
import 'package:telemux/models/terminal_input_mode.dart';
import 'package:telemux/models/terminal_refresh_rate.dart';
import 'package:telemux/services/tmux/tmux_commands.dart';

final class TerminalSettings {
  const TerminalSettings({
    required this.inputMode,
    required this.captureLines,
    required this.refreshRate,
    required this.fontSize,
    required this.engine,
    required this.livePaneFocus,
    required this.livePaneFit,
    required this.keepScreenOn,
  });

  // Reuses TmuxCommands.paneConsoleLineLimit instead of a duplicated literal
  // 1000 so the default can never numerically drift from the historical
  // capture/render cap that existing tests assert against.
  static const int defaultCaptureLines = TmuxCommands.paneConsoleLineLimit;
  static const List<int> captureLinesChoices = <int>[500, 1000, 2000, 5000];
  static const bool defaultLivePaneFocus = true;
  static const bool defaultLivePaneFit = true;
  static const bool defaultKeepScreenOn = true;

  factory TerminalSettings.defaults() => const TerminalSettings(
        inputMode: TerminalInputMode.directKey,
        captureLines: defaultCaptureLines,
        refreshRate: TerminalRefreshRatePreset.balanced,
        fontSize: TerminalFontSizePreset.medium,
        engine: TerminalEngine.liveStream,
        livePaneFocus: defaultLivePaneFocus,
        livePaneFit: defaultLivePaneFit,
        keepScreenOn: defaultKeepScreenOn,
      );

  final TerminalInputMode inputMode;
  final int captureLines;
  final TerminalRefreshRatePreset refreshRate;
  final TerminalFontSizePreset fontSize;
  final TerminalEngine engine;
  final bool livePaneFocus;
  final bool livePaneFit;
  final bool keepScreenOn;

  static int sanitizeCaptureLines(int? value) =>
      value != null && captureLinesChoices.contains(value)
          ? value
          : defaultCaptureLines;

  TerminalSettings copyWith({
    TerminalInputMode? inputMode,
    int? captureLines,
    TerminalRefreshRatePreset? refreshRate,
    TerminalFontSizePreset? fontSize,
    TerminalEngine? engine,
    bool? livePaneFocus,
    bool? livePaneFit,
    bool? keepScreenOn,
  }) {
    return TerminalSettings(
      inputMode: inputMode ?? this.inputMode,
      captureLines: captureLines ?? this.captureLines,
      refreshRate: refreshRate ?? this.refreshRate,
      fontSize: fontSize ?? this.fontSize,
      engine: engine ?? this.engine,
      livePaneFocus: livePaneFocus ?? this.livePaneFocus,
      livePaneFit: livePaneFit ?? this.livePaneFit,
      keepScreenOn: keepScreenOn ?? this.keepScreenOn,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is TerminalSettings &&
        other.inputMode == inputMode &&
        other.captureLines == captureLines &&
        other.refreshRate == refreshRate &&
        other.fontSize == fontSize &&
        other.engine == engine &&
        other.livePaneFocus == livePaneFocus &&
        other.livePaneFit == livePaneFit &&
        other.keepScreenOn == keepScreenOn;
  }

  @override
  int get hashCode {
    return Object.hash(
      inputMode,
      captureLines,
      refreshRate,
      fontSize,
      engine,
      livePaneFocus,
      livePaneFit,
      keepScreenOn,
    );
  }
}
