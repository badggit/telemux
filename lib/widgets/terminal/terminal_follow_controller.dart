import 'package:flutter/foundation.dart';

/// Tracks whether the terminal view should auto-scroll to the newest output
/// (Following) or hold still because the user scrolled up to read history
/// (Paused). Owned by the screen hosting the terminal so any input source
/// (keys bar, quick commands, live field) can call [requestResume] without
/// reaching into the view's private ScrollController.
class TerminalFollowController extends ChangeNotifier {
  bool get following => _following;
  bool _following = true;

  /// Increments on every [requestResume] call, even when already following, so
  /// an explicit "snap to bottom now" request is never silently dropped.
  int get resumeTicket => _resumeTicket;
  int _resumeTicket = 0;

  /// Called by the view on a real user scroll gesture; never triggers a jump,
  /// only updates Following/Paused state (and shows/hides the jump button via
  /// [notifyListeners]).
  void noteUserPosition({required bool atBottom}) {
    if (_following == atBottom) {
      return;
    }
    _following = atBottom;
    notifyListeners();
  }

  /// Called by the jump-to-bottom button or by any dispatched input: asks the
  /// view to resume Following and snap to the bottom right now.
  void requestResume() {
    _following = true;
    _resumeTicket += 1;
    notifyListeners();
  }
}
