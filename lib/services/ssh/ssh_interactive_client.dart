import 'dart:typed_data';

/// Pseudo-terminal geometry and type requested when opening an interactive
/// SSH channel. A PTY folds stderr into stdout, which keeps ANSI output
/// coherent for terminal rendering.
final class SshPtyConfig {
  const SshPtyConfig({
    this.cols = 80,
    this.rows = 24,
    this.type = 'xterm-256color',
  });

  final int cols;
  final int rows;
  final String type;
}

/// A live interactive SSH session bound to a single PTY channel. Output is a
/// single stdout stream (stderr is folded in by the PTY), and terminal resizes
/// are delivered as SIGWINCH via the underlying transport.
abstract interface class SshShellSession {
  Stream<Uint8List> get output;

  void write(Uint8List data);

  void resize(int cols, int rows);

  Future<void> get done;

  Future<void> close();
}

/// Opens interactive PTY-backed SSH sessions. `openCommand` always allocates a
/// PTY so stderr stays folded into stdout, matching interactive shell output.
abstract interface class SshInteractiveClient {
  Future<SshShellSession> openShell({SshPtyConfig pty = const SshPtyConfig()});

  Future<SshShellSession> openCommand(
    String command, {
    SshPtyConfig pty = const SshPtyConfig(),
  });
}

enum SshInteractiveFailureKind {
  ptyOpenFailed,
  ptyRejected,
  exited,
  readFailed,
  writeFailed,
  resizeFailed,
  disconnectedByUser,
  lifecycleClosed,
  unsupportedMode,
}

/// Sanitized failure raised by interactive SSH operations. Carries only the
/// failure kind; `toString` must never expose host, user, pane id, command,
/// or terminal payload so error surfaces stay leak-free.
final class SshInteractiveException implements Exception {
  const SshInteractiveException(this.kind);

  final SshInteractiveFailureKind kind;

  @override
  String toString() {
    return 'SshInteractiveException(${kind.name})';
  }
}
