import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/terminal_engine.dart';

void main() {
  group('TerminalEngine', () {
    test('maps each known storage value back to its engine', () {
      expect(
        TerminalEngine.fromStorageValue('classic_capture'),
        TerminalEngine.classicCapture,
      );
      expect(
        TerminalEngine.fromStorageValue('live_stream'),
        TerminalEngine.liveStream,
      );
    });

    test('falls back to liveStream for null or unknown values', () {
      expect(
        TerminalEngine.fromStorageValue(null),
        TerminalEngine.liveStream,
      );
      expect(
        TerminalEngine.fromStorageValue('garbage'),
        TerminalEngine.liveStream,
      );
      expect(
        TerminalEngine.fromStorageValue(''),
        TerminalEngine.liveStream,
      );
    });

    test('exposes stable, distinct storage values', () {
      expect(TerminalEngine.classicCapture.storageValue, 'classic_capture');
      expect(TerminalEngine.liveStream.storageValue, 'live_stream');
      expect(
        TerminalEngine.classicCapture.storageValue,
        isNot(TerminalEngine.liveStream.storageValue),
      );
    });

    test('exposes the pane view mode labels', () {
      expect(TerminalEngine.liveStream.label, 'Live pane');
      expect(TerminalEngine.classicCapture.label, 'Capture (adaptive)');
    });
  });
}
