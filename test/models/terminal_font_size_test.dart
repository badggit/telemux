import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/terminal_font_size.dart';

void main() {
  group('TerminalFontSizePreset', () {
    test('round-trips all storage values', () {
      for (final TerminalFontSizePreset preset
          in TerminalFontSizePreset.values) {
        expect(
          TerminalFontSizePreset.fromStorageValue(preset.storageValue),
          preset,
        );
      }
    });

    test('defaults to medium for null or unknown values', () {
      expect(
        TerminalFontSizePreset.fromStorageValue(null),
        TerminalFontSizePreset.medium,
      );
      expect(
        TerminalFontSizePreset.fromStorageValue('nonsense'),
        TerminalFontSizePreset.medium,
      );
    });

    test('medium keeps the default scale of 1.0', () {
      expect(TerminalFontSizePreset.medium.scale, 1.0);
    });

    test('exposes human readable labels', () {
      expect(TerminalFontSizePreset.small.label, 'Small');
      expect(TerminalFontSizePreset.medium.label, 'Medium');
      expect(TerminalFontSizePreset.large.label, 'Large');
    });
  });
}
