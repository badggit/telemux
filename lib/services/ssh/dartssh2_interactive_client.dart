import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import 'ssh_interactive_client.dart';

/// Opens a raw dartssh2 shell [SSHSession] for the requested PTY geometry.
typedef RawShellOpener = Future<SSHSession> Function(SshPtyConfig pty);

/// Opens a raw dartssh2 command [SSHSession] under a PTY for the requested
/// command and geometry.
typedef RawCommandOpener = Future<SSHSession> Function(
  String command,
  SshPtyConfig pty,
);

/// dartssh2-backed [SshInteractiveClient]. Every raw dartssh2 error (which may
/// embed host, command, or transport details) is caught and replaced with a
/// kind-only [SshInteractiveException], so nothing leaks past this boundary.
final class DartSsh2InteractiveClient implements SshInteractiveClient {
  DartSsh2InteractiveClient(SSHClient client)
      : _openShellRaw = ((SshPtyConfig pty) => client.shell(pty: _rawPty(pty))),
        _openCommandRaw = ((String command, SshPtyConfig pty) =>
            client.execute(command, pty: _rawPty(pty)));

  DartSsh2InteractiveClient.forTest({
    required RawShellOpener openShellRaw,
    required RawCommandOpener openCommandRaw,
  })  : _openShellRaw = openShellRaw,
        _openCommandRaw = openCommandRaw;

  final RawShellOpener _openShellRaw;
  final RawCommandOpener _openCommandRaw;

  @override
  Future<SshShellSession> openShell({
    SshPtyConfig pty = const SshPtyConfig(),
  }) {
    return _open(() => _openShellRaw(pty));
  }

  @override
  Future<SshShellSession> openCommand(
    String command, {
    SshPtyConfig pty = const SshPtyConfig(),
  }) {
    return _open(() => _openCommandRaw(command, pty));
  }

  // Runs a raw opener and adapts both outcomes to our sanitized surface: a
  // channel-request rejection becomes ptyRejected, any other failure becomes
  // ptyOpenFailed, and the raw error is swallowed so nothing escapes.
  Future<SshShellSession> _open(Future<SSHSession> Function() openRaw) async {
    final SSHSession session;
    try {
      session = await openRaw();
    } on SSHChannelRequestError {
      throw const SshInteractiveException(
        SshInteractiveFailureKind.ptyRejected,
      );
    } on Object {
      throw const SshInteractiveException(
        SshInteractiveFailureKind.ptyOpenFailed,
      );
    }

    return _DartSsh2ShellSession(session);
  }
}

// Translates our PTY geometry into dartssh2's distinct SSHPtyConfig type.
SSHPtyConfig _rawPty(SshPtyConfig pty) {
  return SSHPtyConfig(type: pty.type, width: pty.cols, height: pty.rows);
}

/// Adapts a dartssh2 [SSHSession] to [SshShellSession]. Writes are refused once
/// the session is closed, and write/resize failures are re-thrown as sanitized
/// [SshInteractiveException]s so raw transport errors never reach the UI.
final class _DartSsh2ShellSession implements SshShellSession {
  _DartSsh2ShellSession(this._session);

  final SSHSession _session;
  bool _closed = false;

  @override
  Stream<Uint8List> get output => _session.stdout;

  @override
  void write(Uint8List data) {
    if (_closed) {
      throw const SshInteractiveException(
        SshInteractiveFailureKind.writeFailed,
      );
    }
    try {
      _session.write(data);
    } on Object {
      throw const SshInteractiveException(
        SshInteractiveFailureKind.writeFailed,
      );
    }
  }

  @override
  void resize(int cols, int rows) {
    try {
      _session.resizeTerminal(cols, rows);
    } on Object {
      throw const SshInteractiveException(
        SshInteractiveFailureKind.resizeFailed,
      );
    }
  }

  @override
  Future<void> get done => _session.done;

  // TERM gives a PTY command such as a tmux wrapper a chance to run its
  // cleanup before the channel is closed. Raw transport failures stay inside
  // this adapter because close has no failure surface.
  @override
  Future<void> close() {
    if (_closed) {
      return Future<void>.value();
    }

    _closed = true;
    try {
      _session.kill(SSHSignal.TERM);
    } on Object {
      // Closing the channel is still required when the remote server rejects
      // or has already closed the signal request.
    }
    try {
      _session.close();
    } on Object {
      // The interactive boundary deliberately does not expose raw failures.
    }
    return Future<void>.value();
  }
}
