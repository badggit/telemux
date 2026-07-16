// Which view mode a pane console opens with: the live xterm SSH attach or the
// adaptive polled SGR capture snapshot. Persisted as a non-secret setting;
// liveStream is the default so fresh installs open panes live.
enum TerminalEngine {
  classicCapture('classic_capture'),
  liveStream('live_stream');

  const TerminalEngine(this.storageValue);

  final String storageValue;

  static TerminalEngine fromStorageValue(String? value) {
    for (final TerminalEngine engine in TerminalEngine.values) {
      if (engine.storageValue == value) {
        return engine;
      }
    }

    return TerminalEngine.liveStream;
  }
}

extension TerminalEngineLabel on TerminalEngine {
  String get label {
    return switch (this) {
      TerminalEngine.classicCapture => 'Capture (adaptive)',
      TerminalEngine.liveStream => 'Live pane',
    };
  }
}
