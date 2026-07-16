import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/terminal_refresh_rate.dart';

void main() {
  group('TerminalRefreshRatePreset', () {
    test('round-trips all storage values', () {
      for (final TerminalRefreshRatePreset preset
          in TerminalRefreshRatePreset.values) {
        expect(
          TerminalRefreshRatePreset.fromStorageValue(preset.storageValue),
          preset,
        );
      }
    });

    test('defaults to balanced for null or unknown values', () {
      expect(
        TerminalRefreshRatePreset.fromStorageValue(null),
        TerminalRefreshRatePreset.balanced,
      );
      expect(
        TerminalRefreshRatePreset.fromStorageValue('nonsense'),
        TerminalRefreshRatePreset.balanced,
      );
    });

    test('balanced matches the historical adaptive poll defaults', () {
      expect(
        TerminalRefreshRatePreset.balanced.active,
        const Duration(milliseconds: 250),
      );
      expect(
        TerminalRefreshRatePreset.balanced.idle,
        const Duration(milliseconds: 1000),
      );
    });

    test('exposes human readable labels', () {
      expect(TerminalRefreshRatePreset.fast.label, 'Fast');
      expect(TerminalRefreshRatePreset.balanced.label, 'Balanced');
      expect(TerminalRefreshRatePreset.powerSaver.label, 'Power saver');
    });
  });
}
