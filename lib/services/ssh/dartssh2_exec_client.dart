import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import 'ssh_exec_client.dart';

final class DartSsh2ExecClient implements SshExecClient {
  const DartSsh2ExecClient(this.client);

  final SSHClient client;

  @override
  Future<SshExecChannel> execute(String command) async {
    final SSHSession session = await client.execute(command);

    return _DartSsh2ExecChannel(session);
  }

  @override
  Future<SshExecOutput> executeForOutput(
    String command, {
    required Duration timeout,
    int maxStdoutBytes = SshExecOutput.defaultMaxStdoutBytes,
    int maxStderrBytes = SshExecOutput.defaultMaxStderrBytes,
  }) async {
    final Future<SSHSession> sessionFuture = client.execute(command);
    final SSHSession session;

    try {
      session = await sessionFuture.timeout(timeout);
    } on TimeoutException {
      _closeLateSession(sessionFuture);
      rethrow;
    }

    unawaited(session.stdin.close());

    final _BoundedOutputCollector stdout = _BoundedOutputCollector(
      maxBytes: maxStdoutBytes,
    );
    final _BoundedOutputCollector stderr = _BoundedOutputCollector(
      maxBytes: maxStderrBytes,
    );
    final Completer<void> stdoutDone = Completer<void>();
    final Completer<void> stderrDone = Completer<void>();
    late final StreamSubscription<Uint8List> stdoutSubscription;
    late final StreamSubscription<Uint8List> stderrSubscription;

    stdoutSubscription = session.stdout.listen(
      (Uint8List data) {
        _collectOutput(
          collector: stdout,
          data: data,
          done: stdoutDone,
          session: session,
        );
      },
      onDone: () {
        _completeDone(stdoutDone);
      },
      onError: (Object error, StackTrace stackTrace) {
        _completeError(stdoutDone, error, stackTrace);
      },
    );
    stderrSubscription = session.stderr.listen(
      (Uint8List data) {
        _collectOutput(
          collector: stderr,
          data: data,
          done: stderrDone,
          session: session,
        );
      },
      onDone: () {
        _completeDone(stderrDone);
      },
      onError: (Object error, StackTrace stackTrace) {
        _completeError(stderrDone, error, stackTrace);
      },
    );

    try {
      await Future.wait(<Future<void>>[
        stdoutDone.future,
        stderrDone.future,
        session.done,
      ]).timeout(timeout);

      return SshExecOutput(
        exitCode: _completedExitCode(
          exitCode: session.exitCode,
          stderrByteCount: stderr.byteCount,
        ),
        stdout: stdout.text,
        stderr: stderr.text,
        stdoutByteCount: stdout.byteCount,
        stderrByteCount: stderr.byteCount,
      );
    } on TimeoutException {
      session.close();
      rethrow;
    } on SshExecOutputLimitException {
      session.close();
      rethrow;
    } finally {
      await stdoutSubscription.cancel();
      await stderrSubscription.cancel();
    }
  }
}

final class _DartSsh2ExecChannel implements SshExecChannel {
  _DartSsh2ExecChannel(this._session);

  final SSHSession _session;
  Future<SshExecResult>? _waitFuture;

  @override
  Future<void> writeStdin(List<int> bytes) async {
    _session.stdin.add(Uint8List.fromList(bytes));
  }

  @override
  Future<void> closeStdin() {
    return _session.stdin.close();
  }

  @override
  Future<SshExecResult> wait({required Duration timeout}) {
    _waitFuture ??= _waitForCompletion();

    return _waitFuture!.timeout(timeout);
  }

  @override
  Future<void> cancel() async {
    _session.close();
  }

  Future<SshExecResult> _waitForCompletion() async {
    var stdoutByteCount = 0;
    var stderrByteCount = 0;
    final Completer<void> stdoutDone = Completer<void>();
    final Completer<void> stderrDone = Completer<void>();

    final StreamSubscription<Uint8List> stdoutSubscription =
        _session.stdout.listen(
      (Uint8List data) {
        stdoutByteCount += data.length;
      },
      onDone: stdoutDone.complete,
      onError: stdoutDone.completeError,
    );
    final StreamSubscription<Uint8List> stderrSubscription =
        _session.stderr.listen(
      (Uint8List data) {
        stderrByteCount += data.length;
      },
      onDone: stderrDone.complete,
      onError: stderrDone.completeError,
    );

    try {
      await stdoutDone.future;
      await stderrDone.future;
      await _session.done;

      return SshExecResult(
        exitCode: _completedExitCode(
          exitCode: _session.exitCode,
          stderrByteCount: stderrByteCount,
        ),
        stdoutByteCount: stdoutByteCount,
        stderrByteCount: stderrByteCount,
      );
    } finally {
      await stdoutSubscription.cancel();
      await stderrSubscription.cancel();
    }
  }
}

final class _BoundedOutputCollector {
  _BoundedOutputCollector({
    required this.maxBytes,
  });

  final int maxBytes;
  final BytesBuilder _bytes = BytesBuilder(copy: false);
  int byteCount = 0;

  void add(Uint8List data) {
    byteCount += data.length;
    if (byteCount > maxBytes) {
      throw const SshExecOutputLimitException();
    }

    _bytes.add(data);
  }

  String get text {
    return utf8.decode(_bytes.toBytes(), allowMalformed: true);
  }
}

// Some SSH servers/adapters finish an exec channel without an exit-status.
int? _completedExitCode({
  required int? exitCode,
  required int stderrByteCount,
}) {
  if (exitCode != null || stderrByteCount > 0) {
    return exitCode;
  }

  return 0;
}

void _collectOutput({
  required _BoundedOutputCollector collector,
  required Uint8List data,
  required Completer<void> done,
  required SSHSession session,
}) {
  try {
    collector.add(data);
  } on Object catch (error, stackTrace) {
    _completeError(done, error, stackTrace);
    session.close();
  }
}

void _completeDone(Completer<void> done) {
  if (!done.isCompleted) {
    done.complete();
  }
}

void _completeError(
  Completer<void> done,
  Object error,
  StackTrace stackTrace,
) {
  if (!done.isCompleted) {
    done.completeError(error, stackTrace);
  }
}

void _closeLateSession(Future<SSHSession> sessionFuture) {
  unawaited(
    sessionFuture.then<void>((SSHSession session) {
      session.close();
    }).catchError((Object error, StackTrace stackTrace) {}),
  );
}
