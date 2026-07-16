import 'package:telemux/models/terminal_resume_descriptor.dart';

/// Typed validation failure for an intent before it can reach an SSH or tmux
/// boundary. It carries no input values because those values are sensitive.
final class ActiveLiveTerminalIntentException implements Exception {
  const ActiveLiveTerminalIntentException();

  @override
  String toString() => 'Active live terminal intent is invalid.';
}

/// In-memory-only chrome labels for an active Live route. This data is never
/// persisted into the resume document or reflected by supervisor state.
final class ActiveLiveTerminalDisplay {
  const ActiveLiveTerminalDisplay({
    required this.sessionLabel,
    required this.windowLabel,
    required this.paneLabel,
  });

  final String sessionLabel;
  final String windowLabel;
  final String paneLabel;

  @override
  bool operator ==(Object other) {
    return other is ActiveLiveTerminalDisplay &&
        other.sessionLabel == sessionLabel &&
        other.windowLabel == windowLabel &&
        other.paneLabel == paneLabel;
  }

  @override
  int get hashCode => Object.hash(sessionLabel, windowLabel, paneLabel);
}

/// The viewport size measured by the route immediately before opening a Live
/// attach. It is deliberately in-memory only and bounded like tmux geometry.
final class ActiveLiveTerminalGrid {
  ActiveLiveTerminalGrid({required this.columns, required this.rows}) {
    if (columns < 1 || columns > 500 || rows < 1 || rows > 500) {
      throw const ActiveLiveTerminalIntentException();
    }
  }

  final int columns;
  final int rows;

  @override
  bool operator ==(Object other) {
    return other is ActiveLiveTerminalGrid &&
        other.columns == columns &&
        other.rows == rows;
  }

  @override
  int get hashCode => Object.hash(columns, rows);
}

/// Stable identity and ephemeral route preferences owned by the Live
/// supervisor. Only the stable trio is eligible for secure resume persistence.
final class ActiveLiveTerminalIntent {
  ActiveLiveTerminalIntent({
    required this.profileReference,
    required this.sessionId,
    required this.paneId,
    this.display,
    this.focus = true,
    this.fitToViewport = true,
    this.grid,
  }) {
    if (!TerminalResumeDescriptor.isValidProfileReference(profileReference) ||
        !TerminalResumeDescriptor.isCanonicalSessionId(sessionId) ||
        !TerminalResumeDescriptor.isCanonicalPaneId(paneId)) {
      throw const ActiveLiveTerminalIntentException();
    }
  }

  final String profileReference;
  final String sessionId;
  final String paneId;
  final ActiveLiveTerminalDisplay? display;
  final bool focus;
  final bool fitToViewport;
  final ActiveLiveTerminalGrid? grid;

  TerminalResumeDescriptor toResumeDescriptor() {
    return TerminalResumeDescriptor(
      profileReference: profileReference,
      sessionId: sessionId,
      paneId: paneId,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is ActiveLiveTerminalIntent &&
        other.profileReference == profileReference &&
        other.sessionId == sessionId &&
        other.paneId == paneId &&
        other.display == display &&
        other.focus == focus &&
        other.fitToViewport == fitToViewport &&
        other.grid == grid;
  }

  @override
  int get hashCode {
    return Object.hash(
      profileReference,
      sessionId,
      paneId,
      display,
      focus,
      fitToViewport,
      grid,
    );
  }

  @override
  String toString() => 'ActiveLiveTerminalIntent(livePane)';
}
