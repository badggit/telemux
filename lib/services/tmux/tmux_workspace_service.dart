import 'dart:async';

import '../ssh/ssh_exec_client.dart';
import 'tmux_commands.dart';
import 'tmux_parser.dart';

enum TmuxWorkspaceFailureKind {
  executeFailed,
  nonZeroExit,
  parseFailed,
  invalidPaneTarget,
}

final class TmuxWorkspaceFailure {
  const TmuxWorkspaceFailure({
    required this.kind,
    this.exitCode,
    this.stdoutByteCount = 0,
    this.stderrByteCount = 0,
  })  : assert(stdoutByteCount >= 0),
        assert(stderrByteCount >= 0);

  final TmuxWorkspaceFailureKind kind;
  final int? exitCode;
  final int stdoutByteCount;
  final int stderrByteCount;

  @override
  String toString() {
    final int? code = exitCode;
    if (code == null) {
      return 'Tmux workspace failed: ${kind.name}';
    }

    return 'Tmux workspace failed: ${kind.name} (exitCode: $code)';
  }
}

sealed class TmuxWorkspaceDiscoveryResult {
  const TmuxWorkspaceDiscoveryResult();

  bool get succeeded;
}

final class TmuxWorkspaceDiscoverySuccess extends TmuxWorkspaceDiscoveryResult {
  TmuxWorkspaceDiscoverySuccess({
    required List<TmuxSession> sessions,
    required this.stdoutByteCount,
    required this.stderrByteCount,
  })  : sessions = List<TmuxSession>.unmodifiable(sessions),
        assert(stdoutByteCount >= 0),
        assert(stderrByteCount >= 0);

  final List<TmuxSession> sessions;
  final int stdoutByteCount;
  final int stderrByteCount;

  @override
  bool get succeeded => true;
}

final class TmuxWorkspaceDiscoveryFailure extends TmuxWorkspaceDiscoveryResult {
  const TmuxWorkspaceDiscoveryFailure(this.failure);

  final TmuxWorkspaceFailure failure;

  @override
  bool get succeeded => false;
}

sealed class TmuxPaneCaptureResult {
  const TmuxPaneCaptureResult();

  bool get succeeded;
}

final class TmuxPaneCaptureSuccess extends TmuxPaneCaptureResult {
  const TmuxPaneCaptureSuccess({
    required this.content,
    required this.stdoutByteCount,
    required this.stderrByteCount,
  })  : assert(stdoutByteCount >= 0),
        assert(stderrByteCount >= 0);

  final TmuxPaneContent content;
  final int stdoutByteCount;
  final int stderrByteCount;

  @override
  bool get succeeded => true;
}

final class TmuxPaneCaptureFailure extends TmuxPaneCaptureResult {
  const TmuxPaneCaptureFailure(this.failure);

  final TmuxWorkspaceFailure failure;

  @override
  bool get succeeded => false;
}

final class TmuxWorkspaceService {
  const TmuxWorkspaceService({
    required SshExecClient client,
    this.timeout = const Duration(seconds: 10),
  }) : _client = client;

  static const int panePreviewMaxStdoutBytes = 256 * 1024;
  static const int paneConsoleMaxStdoutBytes = 1024 * 1024;

  final SshExecClient _client;
  final Duration timeout;

  // Scales the console capture's stdout byte cap linearly with the chosen
  // capture-lines preset, floored at today's 1 MiB default so smaller presets
  // never regress. `-e` (ANSI-escaped capture) inflates bytes/line, so this
  // intentionally over-provisions rather than tightly fitting plain text.
  static int maxStdoutBytesForCaptureLines(int captureLines) {
    const int baselineLines = TmuxCommands.paneConsoleLineLimit;
    if (captureLines <= baselineLines) {
      return paneConsoleMaxStdoutBytes;
    }

    return (paneConsoleMaxStdoutBytes * captureLines / baselineLines).ceil();
  }

  Future<TmuxWorkspaceDiscoveryResult> discoverWorkspace() async {
    final SshExecOutput output = await _execute(
      TmuxCommands.listAllPanes(),
    );

    if (!output.succeeded) {
      return TmuxWorkspaceDiscoveryFailure(
        _failureFromOutput(
          kind: TmuxWorkspaceFailureKind.nonZeroExit,
          output: output,
        ),
      );
    }

    try {
      return TmuxWorkspaceDiscoverySuccess(
        sessions: TmuxParser.parseFullTree(output.stdout),
        stdoutByteCount: output.stdoutByteCount,
        stderrByteCount: output.stderrByteCount,
      );
    } on Object {
      return TmuxWorkspaceDiscoveryFailure(
        _failureFromOutput(
          kind: TmuxWorkspaceFailureKind.parseFailed,
          output: output,
        ),
      );
    }
  }

  Future<TmuxPaneCaptureResult> capturePane(
    String paneId, {
    bool escapeSequences = true,
    int visibleLineCount = 0,
    int lineLimit = TmuxCommands.panePreviewLineLimit,
    int maxStdoutBytes = panePreviewMaxStdoutBytes,
  }) async {
    if (paneId.trim().isEmpty) {
      return const TmuxPaneCaptureFailure(
        TmuxWorkspaceFailure(kind: TmuxWorkspaceFailureKind.invalidPaneTarget),
      );
    }

    final TmuxPaneCaptureResult result = await _capturePaneOnce(
      paneId,
      escapeSequences: escapeSequences,
      visibleLineCount: visibleLineCount,
      lineLimit: lineLimit,
      maxStdoutBytes: maxStdoutBytes,
    );
    if (result.succeeded || !escapeSequences) {
      return result;
    }

    return _capturePaneOnce(
      paneId,
      escapeSequences: false,
      visibleLineCount: visibleLineCount,
      lineLimit: lineLimit,
      maxStdoutBytes: maxStdoutBytes,
    );
  }

  Future<TmuxPaneCaptureResult> _capturePaneOnce(
    String paneId, {
    required bool escapeSequences,
    required int visibleLineCount,
    required int lineLimit,
    required int maxStdoutBytes,
  }) async {
    final SshExecOutput output = await _execute(
      TmuxCommands.capturePane(
        paneId,
        escapeSequences: escapeSequences,
        visibleLineCount: visibleLineCount,
        lineLimit: lineLimit,
      ),
      maxStdoutBytes: maxStdoutBytes,
    );

    if (!output.succeeded) {
      return TmuxPaneCaptureFailure(
        _failureFromOutput(
          kind: TmuxWorkspaceFailureKind.nonZeroExit,
          output: output,
        ),
      );
    }

    try {
      return TmuxPaneCaptureSuccess(
        content: TmuxParser.parsePaneContent(
          output.stdout,
          maxLines: lineLimit,
        ),
        stdoutByteCount: output.stdoutByteCount,
        stderrByteCount: output.stderrByteCount,
      );
    } on Object {
      return TmuxPaneCaptureFailure(
        _failureFromOutput(
          kind: TmuxWorkspaceFailureKind.parseFailed,
          output: output,
        ),
      );
    }
  }

  Future<SshExecOutput> _execute(
    String command, {
    int maxStdoutBytes = SshExecOutput.defaultMaxStdoutBytes,
  }) async {
    try {
      return await _client
          .executeForOutput(
            command,
            timeout: timeout,
            maxStdoutBytes: maxStdoutBytes,
          )
          .timeout(timeout);
    } on TimeoutException {
      return SshExecOutput(
        exitCode: null,
        stdout: '',
        stderr: '',
      );
    } on Object {
      return SshExecOutput(
        exitCode: null,
        stdout: '',
        stderr: '',
      );
    }
  }

  TmuxWorkspaceFailure _failureFromOutput({
    required TmuxWorkspaceFailureKind kind,
    required SshExecOutput output,
  }) {
    return TmuxWorkspaceFailure(
      kind: output.exitCode == null
          ? TmuxWorkspaceFailureKind.executeFailed
          : kind,
      exitCode: output.exitCode,
      stdoutByteCount: output.stdoutByteCount,
      stderrByteCount: output.stderrByteCount,
    );
  }
}
