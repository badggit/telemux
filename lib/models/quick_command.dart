final class QuickCommand {
  const QuickCommand({
    required this.slot,
    this.text = '',
    this.label = '',
    this.sendEnterAfter = true,
  });

  factory QuickCommand.empty(int slot) => QuickCommand(slot: slot);

  static const int _displayLabelMaxLength = 10;

  final int slot;
  final String text;
  final String label;
  final bool sendEnterAfter;

  bool get isEmpty => text.trim().isEmpty;

  // Falls back to the first ~10 chars of the first line of `text` (ellipsized)
  // when `label` is blank, so a filled-but-unlabeled slot still shows something
  // meaningful on the small keys-bar cell.
  String get displayLabel {
    final String trimmedLabel = label.trim();
    if (trimmedLabel.isNotEmpty) {
      return trimmedLabel;
    }

    final String firstLine = text.split('\n').first.trim();
    if (firstLine.length <= _displayLabelMaxLength) {
      return firstLine;
    }

    // Trim a trailing space so the ellipsis reads cleanly ("systemctl…").
    return '${firstLine.substring(0, _displayLabelMaxLength).trimRight()}…';
  }

  QuickCommand copyWith({String? text, String? label, bool? sendEnterAfter}) {
    return QuickCommand(
      slot: slot,
      text: text ?? this.text,
      label: label ?? this.label,
      sendEnterAfter: sendEnterAfter ?? this.sendEnterAfter,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is QuickCommand &&
        other.slot == slot &&
        other.text == text &&
        other.label == label &&
        other.sendEnterAfter == sendEnterAfter;
  }

  @override
  int get hashCode => Object.hash(slot, text, label, sendEnterAfter);

  // Explicit override that never includes `text`, so accidental debug printing
  // of a QuickCommand can never leak command content.
  @override
  String toString() =>
      'QuickCommand(slot: $slot, hasText: ${text.isNotEmpty}, '
      'sendEnterAfter: $sendEnterAfter)';
}
