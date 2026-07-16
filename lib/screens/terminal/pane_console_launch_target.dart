import 'package:telemux/models/active_live_terminal_intent.dart';
import 'package:telemux/models/terminal_resume_descriptor.dart';
import 'package:telemux/models/terminal_settings.dart';
import 'package:telemux/providers/tmux_pane_terminal_provider.dart';

// Identity of the tmux pane a console was opened for, independent of which
// engine renders it. Carried into both console screens so the live-stream
// screen can title itself and so either screen can reopen the other engine for
// the same pane. Kept in its own file (no screen imports) to keep the
// launcher/console import graph minimal.
final class PaneConsoleLaunchTarget {
  const PaneConsoleLaunchTarget({
    required this.paneId,
    required this.sessionId,
    required this.sessionName,
    required this.visibleLineCount,
    required this.display,
    this.profileReference,
    this.isWorkspaceVerified = true,
  });

  factory PaneConsoleLaunchTarget.fromResumeDescriptor(
    TerminalResumeDescriptor descriptor,
  ) {
    return PaneConsoleLaunchTarget(
      paneId: descriptor.paneId,
      sessionId: descriptor.sessionId,
      sessionName: 'Terminal',
      visibleLineCount: 0,
      display: const TmuxPaneTerminalDisplay(
        sessionLabel: 'Live terminal',
        windowLabel: 'Workspace refresh required',
        paneLabel: 'Live terminal',
      ),
      profileReference: descriptor.profileReference,
      isWorkspaceVerified: false,
    );
  }

  final String paneId;

  // Stable tmux session id used for attach identity checks and targeting.
  final String sessionId;

  // Display-only raw session name, kept separate from the stable tmux id.
  final String sessionName;

  final int visibleLineCount;
  final TmuxPaneTerminalDisplay display;

  /// Opaque connection profile identity used by the supervisor. It is never a
  /// display label and is omitted for legacy in-memory-only test targets.
  final String? profileReference;

  /// Resume routes do not invent workspace metadata, so Capture remains
  /// unavailable until a fresh workspace discovery confirms the pane.
  final bool isWorkspaceVerified;

  bool get canSwitchToCapture => isWorkspaceVerified;

  bool get hasValidLiveIntent {
    final String? reference = profileReference;
    return reference != null &&
        TerminalResumeDescriptor.isValidProfileReference(reference) &&
        TerminalResumeDescriptor.isCanonicalSessionId(sessionId) &&
        TerminalResumeDescriptor.isCanonicalPaneId(paneId);
  }

  String get liveTitle => isWorkspaceVerified
      ? display.sessionLabel
      : 'Live terminal';

  ActiveLiveTerminalIntent? createLiveIntent({
    required TerminalSettings settings,
    ActiveLiveTerminalGrid? grid,
  }) {
    final String? reference = profileReference;
    if (!hasValidLiveIntent || reference == null) {
      return null;
    }

    return ActiveLiveTerminalIntent(
      profileReference: reference,
      sessionId: sessionId,
      paneId: paneId,
      display: ActiveLiveTerminalDisplay(
        sessionLabel: display.sessionLabel,
        windowLabel: display.windowLabel,
        paneLabel: display.paneLabel,
      ),
      focus: settings.livePaneFocus,
      fitToViewport: settings.livePaneFit,
      grid: grid,
    );
  }
}
