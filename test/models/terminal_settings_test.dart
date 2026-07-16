import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/terminal_engine.dart';
import 'package:telemux/models/terminal_font_size.dart';
import 'package:telemux/models/terminal_input_mode.dart';
import 'package:telemux/models/terminal_refresh_rate.dart';
import 'package:telemux/models/terminal_settings.dart';

void main() {
  group('TerminalSettings', () {
    test('defaults expose the historical values', () {
      final TerminalSettings settings = TerminalSettings.defaults();

      expect(settings.inputMode, TerminalInputMode.directKey);
      expect(settings.captureLines, 1000);
      expect(settings.refreshRate, TerminalRefreshRatePreset.balanced);
      expect(settings.fontSize, TerminalFontSizePreset.medium);
      expect(settings.engine, TerminalEngine.liveStream);
      expect(settings.livePaneFocus, isTrue);
      expect(settings.livePaneFit, isTrue);
      expect(settings.keepScreenOn, isTrue);
    });

    test('copyWith changes only the engine when asked', () {
      final TerminalSettings settings = TerminalSettings.defaults();

      final TerminalSettings updated = settings.copyWith(
        engine: TerminalEngine.classicCapture,
      );

      expect(updated.engine, TerminalEngine.classicCapture);
      expect(updated.inputMode, settings.inputMode);
      expect(updated.captureLines, settings.captureLines);
      expect(updated.refreshRate, settings.refreshRate);
      expect(updated.fontSize, settings.fontSize);
      expect(updated.livePaneFocus, settings.livePaneFocus);
      expect(updated.livePaneFit, settings.livePaneFit);
      expect(updated.keepScreenOn, settings.keepScreenOn);
    });

    test('value equality accounts for the engine field', () {
      final TerminalSettings a = TerminalSettings.defaults();
      final TerminalSettings b = a.copyWith(
        engine: TerminalEngine.classicCapture,
      );

      expect(a, isNot(b));
      expect(a.hashCode, isNot(b.hashCode));
    });

    test('copyWith changes only live pane focus when asked', () {
      final TerminalSettings settings = TerminalSettings.defaults();

      final TerminalSettings updated = settings.copyWith(livePaneFocus: false);

      expect(updated.livePaneFocus, isFalse);
      expect(updated.inputMode, settings.inputMode);
      expect(updated.captureLines, settings.captureLines);
      expect(updated.refreshRate, settings.refreshRate);
      expect(updated.fontSize, settings.fontSize);
      expect(updated.engine, settings.engine);
    });

    test('value equality accounts for the live pane focus field', () {
      final TerminalSettings enabled = TerminalSettings.defaults();
      final TerminalSettings disabled = enabled.copyWith(livePaneFocus: false);

      expect(enabled, isNot(disabled));
      expect(enabled.hashCode, isNot(disabled.hashCode));
    });

    test('copyWith changes only live pane fit when asked', () {
      final TerminalSettings settings = TerminalSettings.defaults();

      final TerminalSettings updated = settings.copyWith(livePaneFit: false);

      expect(updated.livePaneFit, isFalse);
      expect(updated.inputMode, settings.inputMode);
      expect(updated.captureLines, settings.captureLines);
      expect(updated.refreshRate, settings.refreshRate);
      expect(updated.fontSize, settings.fontSize);
      expect(updated.engine, settings.engine);
      expect(updated.livePaneFocus, settings.livePaneFocus);
    });

    test('value equality accounts for the live pane fit field', () {
      final TerminalSettings enabled = TerminalSettings.defaults();
      final TerminalSettings disabled = enabled.copyWith(livePaneFit: false);

      expect(enabled, isNot(disabled));
      expect(enabled.hashCode, isNot(disabled.hashCode));
    });

    test('copyWith changes only keep screen on when asked', () {
      final TerminalSettings settings = TerminalSettings.defaults();

      final TerminalSettings updated = settings.copyWith(keepScreenOn: false);

      expect(updated.keepScreenOn, isFalse);
      expect(updated.inputMode, settings.inputMode);
      expect(updated.captureLines, settings.captureLines);
      expect(updated.refreshRate, settings.refreshRate);
      expect(updated.fontSize, settings.fontSize);
      expect(updated.engine, settings.engine);
      expect(updated.livePaneFocus, settings.livePaneFocus);
      expect(updated.livePaneFit, settings.livePaneFit);
    });

    test('value equality accounts for the keep screen on field', () {
      final TerminalSettings enabled = TerminalSettings.defaults();
      final TerminalSettings disabled = enabled.copyWith(keepScreenOn: false);

      expect(enabled, isNot(disabled));
      expect(enabled.hashCode, isNot(disabled.hashCode));
    });

    test('default capture lines reuses the console line limit', () {
      expect(TerminalSettings.defaultCaptureLines, 1000);
    });

    test('sanitizeCaptureLines keeps allow-listed values', () {
      expect(TerminalSettings.sanitizeCaptureLines(5000), 5000);
      expect(TerminalSettings.sanitizeCaptureLines(500), 500);
    });

    test('sanitizeCaptureLines falls back to the default', () {
      expect(TerminalSettings.sanitizeCaptureLines(1500), 1000);
      expect(TerminalSettings.sanitizeCaptureLines(null), 1000);
    });

    test('copyWith changes only the requested field', () {
      final TerminalSettings settings = TerminalSettings.defaults();

      final TerminalSettings updated = settings.copyWith(
        captureLines: 2000,
      );

      expect(updated.captureLines, 2000);
      expect(updated.inputMode, settings.inputMode);
      expect(updated.refreshRate, settings.refreshRate);
      expect(updated.fontSize, settings.fontSize);
      expect(updated.engine, settings.engine);
      expect(updated.livePaneFocus, settings.livePaneFocus);
      expect(updated.livePaneFit, settings.livePaneFit);
      expect(updated.keepScreenOn, settings.keepScreenOn);
    });

    test('value equality over every field', () {
      final TerminalSettings a = TerminalSettings.defaults();
      final TerminalSettings b = TerminalSettings.defaults();
      final TerminalSettings c = a.copyWith(
        fontSize: TerminalFontSizePreset.large,
      );

      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(c));
    });
  });
}
