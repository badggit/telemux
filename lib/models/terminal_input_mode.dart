enum TerminalInputMode {
  directKey('direct_key'),
  protected('protected');

  const TerminalInputMode(this.storageValue);

  final String storageValue;

  static TerminalInputMode fromStorageValue(String? value) {
    for (final TerminalInputMode mode in TerminalInputMode.values) {
      if (mode.storageValue == value) {
        return mode;
      }
    }

    return TerminalInputMode.directKey;
  }
}
