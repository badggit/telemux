enum TerminalRefreshRatePreset {
  fast(
    'fast',
    active: Duration(milliseconds: 150),
    idle: Duration(milliseconds: 500),
  ),
  balanced(
    'balanced',
    active: Duration(milliseconds: 250),
    idle: Duration(milliseconds: 1000),
  ),
  powerSaver(
    'power_saver',
    active: Duration(milliseconds: 400),
    idle: Duration(milliseconds: 3000),
  );

  const TerminalRefreshRatePreset(
    this.storageValue, {
    required this.active,
    required this.idle,
  });

  final String storageValue;
  final Duration active;
  final Duration idle;

  static TerminalRefreshRatePreset fromStorageValue(String? value) {
    for (final TerminalRefreshRatePreset preset
        in TerminalRefreshRatePreset.values) {
      if (preset.storageValue == value) {
        return preset;
      }
    }

    return TerminalRefreshRatePreset.balanced;
  }
}

extension TerminalRefreshRatePresetLabel on TerminalRefreshRatePreset {
  String get label {
    return switch (this) {
      TerminalRefreshRatePreset.fast => 'Fast',
      TerminalRefreshRatePreset.balanced => 'Balanced',
      TerminalRefreshRatePreset.powerSaver => 'Power saver',
    };
  }
}
