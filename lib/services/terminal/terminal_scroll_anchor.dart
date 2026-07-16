/// Determines how many leading lines were dropped between two captures of the
/// same sliding-window pane buffer (new lines append at the bottom, old lines
/// age off the top once the window is full), so the caller can shift the
/// scroll offset by their rendered height instead of jumping.
final class TerminalScrollAnchor {
  const TerminalScrollAnchor();

  /// Returns the number of leading lines that aged off the top of the buffer
  /// between [oldLines] and [newLines], or null when no consistent shift is
  /// found within [maxShiftChecked] candidates (the caller then holds the
  /// current offset instead of guessing).
  int? droppedPrefixLineCount({
    required List<String> oldLines,
    required List<String> newLines,
    int maxShiftChecked = 50,
  }) {
    final int oldLength = oldLines.length;
    final int newLength = newLines.length;
    if (oldLength == 0) {
      return null;
    }

    final int maxShift = maxShiftChecked < oldLength ? maxShiftChecked : oldLength;
    for (int shift = 0; shift <= maxShift; shift++) {
      final int keepCount = oldLength - shift;
      // Require at least one surviving line so a total buffer replacement is
      // reported as "no consistent shift" (null) rather than a bogus match.
      if (keepCount < 1 || keepCount > newLength) {
        continue;
      }

      // Cheap endpoint pre-check before the full O(keepCount) comparison keeps
      // large captures (thousands of lines) inexpensive.
      if (oldLines[shift] != newLines[0] ||
          oldLines[shift + keepCount - 1] != newLines[keepCount - 1]) {
        continue;
      }

      if (_sublistsMatch(oldLines, shift, newLines, keepCount)) {
        return shift;
      }
    }

    return null;
  }

  bool _sublistsMatch(
    List<String> oldLines,
    int shift,
    List<String> newLines,
    int keepCount,
  ) {
    for (int index = 0; index < keepCount; index++) {
      if (oldLines[shift + index] != newLines[index]) {
        return false;
      }
    }
    return true;
  }
}
