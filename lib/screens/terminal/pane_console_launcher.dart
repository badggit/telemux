import 'package:flutter/material.dart';
import 'package:telemux/models/terminal_engine.dart';
import 'package:telemux/screens/terminal/pane_console_launch_target.dart';
import 'package:telemux/screens/terminal/pane_console_screen.dart';
import 'package:telemux/screens/terminal/streaming_console_screen.dart';

// Single source of truth mapping a terminal engine + pane target to the console
// route that renders it. The workspace pane button and each console's
// return-from-settings switch both push through here so the engine-to-screen
// choice lives in exactly one place. The launcher<->console import cycle is
// intentional and legal in Dart (functions/classes, no eager top-level init).
Route<void> paneConsoleRoute(
  TerminalEngine engine,
  PaneConsoleLaunchTarget target,
) {
  return MaterialPageRoute<void>(
    builder: (BuildContext context) {
      return switch (engine) {
        TerminalEngine.classicCapture => PaneConsoleScreen(
          paneId: target.paneId,
          sessionId: target.sessionId,
          sessionName: target.sessionName,
          visibleLineCount: target.visibleLineCount,
          display: target.display,
          profileReference: target.profileReference,
        ),
        TerminalEngine.liveStream => StreamingConsoleScreen(
          title: target.liveTitle,
          openMode: StreamingConsoleOpenMode.tmuxAttach,
          paneTarget: target,
        ),
      };
    },
  );
}
