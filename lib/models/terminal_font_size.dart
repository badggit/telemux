enum TerminalFontSizePreset {
  small('small', scale: 0.85),
  medium('medium', scale: 1.0),
  large('large', scale: 1.2);

  const TerminalFontSizePreset(this.storageValue, {required this.scale});

  final String storageValue;

  // Multiplier applied to bodySmall's fontSize in PaneTerminalView only.
  final double scale;

  static TerminalFontSizePreset fromStorageValue(String? value) {
    for (final TerminalFontSizePreset preset in TerminalFontSizePreset.values) {
      if (preset.storageValue == value) {
        return preset;
      }
    }

    return TerminalFontSizePreset.medium;
  }
}

extension TerminalFontSizePresetLabel on TerminalFontSizePreset {
  String get label {
    return switch (this) {
      TerminalFontSizePreset.small => 'Small',
      TerminalFontSizePreset.medium => 'Medium',
      TerminalFontSizePreset.large => 'Large',
    };
  }
}
