import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/terminal/guarded_streaming_terminal.dart';
import 'package:xterm/xterm.dart';

/// Containment guard for untrusted remote terminal output.
///
/// A hostile SSH host controls every byte that reaches the terminal engine. Left
/// unguarded, xterm 4.0.0 hands it three process-level kills and one hijack:
/// `CSI 8;rows;cols t` allocates an attacker-sized grid (OOM) and is relayed
/// outward to the PTY as an `onResize` (remote picks its own geometry);
/// `CSI Ps b` repeats the previous character an attacker-chosen number of times
/// on the UI isolate (ANR); and a truncated `CSI 38 m` throws out of the parser
/// before `Terminal.write` reaches its `notifyListeners()`, freezing the view on
/// stale content for the rest of the session.
///
/// The guard overrides the parser's dispatch targets, so it runs AFTER parsing.
/// That placement is the whole design: the stream layer buffers only an
/// incomplete UTF-8 tail, so a hostile host can split an escape sequence across
/// two network reads and walk straight through any per-chunk byte filter. The
/// split-across-two-writes test below is what pins that property.
void main() {
  // Every `onResize` the engine emits outward, as (width, height). The app
  // relays this to the remote PTY, so an entry here caused by remote bytes is
  // the hijack itself.
  late List<(int, int)> resizes;

  late int notifications;

  late GuardedStreamingTerminal terminal;

  setUp(() {
    resizes = <(int, int)>[];
    notifications = 0;
    terminal = GuardedStreamingTerminal(
      onResize: (int width, int height, int pixelWidth, int pixelHeight) {
        resizes.add((width, height));
      },
    );
    terminal.addListener(() => notifications++);
  });

  group('remote resize', () {
    test('drops a hostile CSI 8 t resize but still repaints', () {
      final int widthBefore = terminal.viewWidth;
      final int heightBefore = terminal.viewHeight;

      terminal.write('\x1b[8;100000;100000t');

      expect(resizes, isEmpty);
      expect(terminal.viewWidth, widthBefore);
      expect(terminal.viewHeight, heightBefore);
      expect(terminal.droppedRemoteResizeCount, 1);
      expect(notifications, 1);
    });

    test('drops a hostile resize split across two writes', () {
      final int widthBefore = terminal.viewWidth;
      final int heightBefore = terminal.viewHeight;

      // A per-chunk text filter sees neither half as a complete sequence and
      // lets both through; the parser reassembles them and dispatches the
      // resize. Only a guard sitting after the parser catches this.
      terminal.write('\x1b[8;100');
      terminal.write('000;100000t');

      expect(resizes, isEmpty);
      expect(terminal.viewWidth, widthBefore);
      expect(terminal.viewHeight, heightBefore);
      expect(terminal.droppedRemoteResizeCount, 1);
    });
  });

  group('repeat run', () {
    test('clamps an unbounded repeat to one screen area', () {
      final int screenArea = terminal.viewWidth * terminal.viewHeight;

      terminal.write('A\x1b[2000000000b');

      final int aCells = 'A'.allMatches(terminal.buffer.getText()).length;
      expect(aCells, lessThanOrEqualTo(screenArea + 1));
      expect(terminal.clampedRepeatCount, 1);
    });
  });

  group('parser throw', () {
    test('contains the throw, repaints, and keeps rendering afterwards', () {
      expect(() => terminal.write('\x1b[38m'), returnsNormally);

      // The recovery notification is what keeps the view alive: `Terminal.write`
      // notifies only after the parser call, so an escaping throw would skip it.
      expect(notifications, 1);
      expect(terminal.containedWriteFailureCount, 1);

      terminal.write('ok');
      expect(terminal.buffer.getText(), contains('ok'));
    });

    test('keeps the partial style applied before the throw', () {
      // Known accepted behavior: containment is "rendering continues", NOT an
      // atomic drop of the malformed sequence. `31` applies red, then `38`
      // throws, and the red persists. Pinned so it is a known quantity.
      terminal.write('\x1b[31;38m');
      terminal.write('X');

      expect(terminal.buffer.getText(), contains('X'));
      expect(terminal.buffer.lines[0].getCodePoint(0), 'X'.codeUnitAt(0));
      expect(
        terminal.buffer.lines[0].getForeground(0),
        NamedColor.red | CellColor.named,
      );
    });
  });

  group('re-entrancy', () {
    test('part A: drops a resize raised from inside the notification', () {
      int listenerCalls = 0;
      terminal.addListener(() {
        listenerCalls++;
        if (listenerCalls == 1) {
          terminal.resize(100, 30);
        }
      });

      terminal.write('hello');

      // This is the correct outcome, not a bug: `notifyListeners()` runs inside
      // `Terminal.write` and `_parser` is private, so the flag window
      // necessarily covers the notification and a listener-driven resize is
      // indistinguishable from a remote-injected one. Accepted because the
      // bundled renderer only marks layout dirty during the notification and
      // resizes later, during layout.
      expect(listenerCalls, 1);
      expect(resizes, isEmpty);
      expect(terminal.viewWidth, 80);
      expect(terminal.viewHeight, 24);
      expect(terminal.droppedRemoteResizeCount, 1);
    });

    test('part B: releases the flag once write returns', () {
      int listenerCalls = 0;
      terminal.addListener(() {
        listenerCalls++;
        if (listenerCalls == 1) {
          terminal.resize(100, 30);
        }
      });

      terminal.write('hello');

      // A leaked flag (missing `finally`, or cleared on the wrong path) would
      // silently drop every device relayout for the rest of the session.
      terminal.resize(100, 30);

      expect(resizes, <(int, int)>[(100, 30)]);
      expect(terminal.viewWidth, 100);
      expect(terminal.viewHeight, 30);
    });

    test('part C: releases the flag even when the write threw', () {
      terminal.write('\x1b[38m');

      terminal.resize(90, 25);

      expect(resizes, <(int, int)>[(90, 25)]);
      expect(terminal.viewWidth, 90);
      expect(terminal.viewHeight, 25);
    });
  });

  group('pass-through', () {
    test('renders ordinary text without engaging any guard', () {
      terminal.write('hello');

      expect(terminal.buffer.getText(), contains('hello'));
      expect(terminal.containedWriteFailureCount, 0);
      expect(terminal.droppedRemoteResizeCount, 0);
      expect(terminal.clampedRepeatCount, 0);
      expect(resizes, isEmpty);
    });
  });
}
