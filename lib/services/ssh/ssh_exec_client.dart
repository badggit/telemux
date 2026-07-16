import 'dart:convert';

abstract interface class SshExecClient {
  Future<SshExecChannel> execute(String command);

  Future<SshExecOutput> executeForOutput(
    String command, {
    required Duration timeout,
    int maxStdoutBytes = SshExecOutput.defaultMaxStdoutBytes,
    int maxStderrBytes = SshExecOutput.defaultMaxStderrBytes,
  });
}

abstract interface class SshExecChannel {
  Future<void> writeStdin(List<int> bytes);

  Future<void> closeStdin();

  Future<SshExecResult> wait({required Duration timeout});

  Future<void> cancel();
}

final class SshExecResult {
  const SshExecResult({
    required this.exitCode,
    required this.stdoutByteCount,
    required this.stderrByteCount,
  })  : assert(stdoutByteCount >= 0),
        assert(stderrByteCount >= 0);

  final int? exitCode;
  final int stdoutByteCount;
  final int stderrByteCount;

  bool get succeeded => exitCode == 0;
}

final class SshExecOutput {
  SshExecOutput({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
    int? stdoutByteCount,
    int? stderrByteCount,
  })  : stdoutByteCount = stdoutByteCount ?? utf8.encode(stdout).length,
        stderrByteCount = stderrByteCount ?? utf8.encode(stderr).length,
        assert((stdoutByteCount ?? 0) >= 0),
        assert((stderrByteCount ?? 0) >= 0);

  static const int defaultMaxStdoutBytes = 1024 * 1024;
  static const int defaultMaxStderrBytes = 64 * 1024;

  final int? exitCode;
  final String stdout;
  final String stderr;
  final int stdoutByteCount;
  final int stderrByteCount;

  bool get succeeded => exitCode == 0;
}

final class SshExecOutputLimitException implements Exception {
  const SshExecOutputLimitException();

  @override
  String toString() {
    return 'SSH exec output exceeded configured limit';
  }
}
