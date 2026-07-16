import 'package:xterm/xterm.dart';

/// Terminal engine hardened against hostile output from an untrusted remote host.
///
/// Every byte the remote sends reaches the parser, and the parser dispatches its
/// parsed actions back through the overridable methods below, so the guard sits
/// AFTER parsing rather than filtering bytes on the way in. That placement is
/// deliberate: the stream layer buffers only an incomplete UTF-8 tail, so a
/// hostile host can split an escape sequence across two network reads and walk
/// through any per-chunk filter. What it cannot do is stop the parser from
/// dispatching the reassembled sequence through these methods.
///
/// Diagnostics are counters only. Remote bytes, and the text of exceptions
/// raised while parsing them, are never logged: the log is an exfiltration path.
final class GuardedStreamingTerminal extends Terminal {
  GuardedStreamingTerminal({super.maxLines, super.onResize});

  /// True while [write] runs, i.e. while parsed actions are attributable to the
  /// remote stream.
  ///
  /// The window necessarily covers `notifyListeners()` as well: `Terminal.write`
  /// runs `_parser.write(data); notifyListeners();` as one unit and `_parser` is
  /// private, so there is no seam to narrow it to the parse alone. Consequence:
  /// a listener that resizes *during* the notification is misattributed as
  /// remote and dropped. This is accepted rather than fixed — the bundled
  /// renderer only calls `markNeedsLayout()` during the notification and resizes
  /// later, during layout, and this flag is the only discriminator available
  /// since both the parser and the renderer call `Terminal.resize` from inside
  /// the package.
  bool _remoteOrigin = false;

  int _containedWriteFailureCount = 0;

  int _droppedRemoteResizeCount = 0;

  int _clampedRepeatCount = 0;

  /// Number of writes whose parse threw and was contained.
  int get containedWriteFailureCount => _containedWriteFailureCount;

  /// Number of resize requests refused because they originated from the remote.
  int get droppedRemoteResizeCount => _droppedRemoteResizeCount;

  /// Number of repeat requests that exceeded one screen area and were clamped.
  int get clampedRepeatCount => _clampedRepeatCount;

  @override
  void write(String data) {
    _remoteOrigin = true;
    try {
      super.write(data);
    } catch (_) {
      // `Terminal.write` calls `notifyListeners()` only AFTER the parser call,
      // so a throw escaping the parser would skip the repaint and freeze the
      // view on stale content for the rest of the session. Recovering the
      // notification here is the containment. The `catch` body runs before the
      // `finally`, so the flag is still held and listener behavior is identical
      // on the normal and the thrown path.
      _containedWriteFailureCount++;
      notifyListeners();
    } finally {
      _remoteOrigin = false;
    }
  }

  @override
  void resize(
    int newWidth,
    int newHeight, [
    int? pixelWidth,
    int? pixelHeight,
  ]) {
    if (_remoteOrigin) {
      // The remote may not choose the grid. `CSI 8;rows;cols t` would otherwise
      // allocate an attacker-sized buffer and be relayed outward to the PTY as
      // an `onResize`. Dropped, not clamped: there is no legitimate reason for
      // remote output to drive local geometry.
      _droppedRemoteResizeCount++;
      return;
    }
    super.resize(newWidth, newHeight, pixelWidth, pixelHeight);
  }

  @override
  void repeatPreviousCharacter(int count) {
    // `CSI Ps b` takes an attacker-chosen count and loops synchronously on the
    // UI isolate. One screen area is the most a repeat can usefully render.
    final int limit = viewWidth * viewHeight;
    if (count > limit) {
      _clampedRepeatCount++;
      super.repeatPreviousCharacter(limit);
      return;
    }
    super.repeatPreviousCharacter(count);
  }
}
