/// Pure helper that decides how frequently the terminal console should poll the
/// pane for a refresh. It polls quickly right after the user types (so echo
/// feels live) and backs off to a cheap idle cadence once activity stops.
///
/// No I/O and no timers: callers own the scheduling and simply ask
/// [nextInterval] each tick, calling [markActivity] whenever they send input.
class AdaptivePollInterval {
  AdaptivePollInterval({
    this.fast = const Duration(milliseconds: 250),
    this.idle = const Duration(milliseconds: 1000),
    this.fastTicksAfterActivity = 8,
  });

  /// Cadence used while the fast window is still armed.
  final Duration fast;

  /// Cadence used once the fast window has decayed.
  final Duration idle;

  /// Number of [nextInterval] calls that return [fast] after each activity.
  final int fastTicksAfterActivity;

  int _fastTicksRemaining = 0;

  /// Re-arms the fast window; the next [fastTicksAfterActivity] calls to
  /// [nextInterval] return [fast]. Calling it mid-decay resets the counter.
  void markActivity() {
    _fastTicksRemaining = fastTicksAfterActivity;
  }

  /// Returns [fast] while the fast window is armed, otherwise [idle]. Each call
  /// consumes one tick of the fast window.
  Duration nextInterval() {
    if (_fastTicksRemaining > 0) {
      _fastTicksRemaining--;
      return fast;
    }
    return idle;
  }
}
