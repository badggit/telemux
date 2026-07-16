import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/providers/active_connection_provider.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/tmux/tmux_parser.dart';
import 'package:telemux/services/tmux/tmux_workspace_service.dart';

typedef TmuxWorkspaceServiceFactory = TmuxWorkspaceService Function(
  SshExecClient client,
);

final Provider<SshExecClient?> tmuxWorkspaceExecClientProvider =
    Provider<SshExecClient?>((Ref ref) {
  final ActiveConnectionState connection = ref.watch(activeConnectionProvider);
  if (!connection.hasUsableSession) {
    return null;
  }

  return connection.execClient;
});

final Provider<TmuxWorkspaceServiceFactory>
    tmuxWorkspaceServiceFactoryProvider =
    Provider<TmuxWorkspaceServiceFactory>((Ref ref) {
  return (SshExecClient client) {
    return TmuxWorkspaceService(client: client);
  };
});

final NotifierProvider<TmuxWorkspaceController, TmuxWorkspaceState>
    tmuxWorkspaceProvider =
    NotifierProvider<TmuxWorkspaceController, TmuxWorkspaceState>(
  TmuxWorkspaceController.new,
);

enum TmuxWorkspaceStatus {
  disconnected,
  idle,
  loading,
  empty,
  ready,
  failure,
}

enum TmuxWorkspaceUiFailureKind {
  refreshFailed,
  captureFailed,
}

final class TmuxWorkspaceUiFailure {
  const TmuxWorkspaceUiFailure({
    required this.kind,
    this.workspaceFailureKind,
    this.exitCode,
  });

  factory TmuxWorkspaceUiFailure.fromWorkspace({
    required TmuxWorkspaceUiFailureKind kind,
    required TmuxWorkspaceFailure failure,
  }) {
    return TmuxWorkspaceUiFailure(
      kind: kind,
      workspaceFailureKind: failure.kind,
      exitCode: failure.exitCode,
    );
  }

  final TmuxWorkspaceUiFailureKind kind;
  final TmuxWorkspaceFailureKind? workspaceFailureKind;
  final int? exitCode;

  @override
  String toString() {
    final int? code = exitCode;
    if (code == null) {
      return 'Tmux workspace UI failed: ${kind.name}';
    }

    return 'Tmux workspace UI failed: ${kind.name} (exitCode: $code)';
  }
}

final class TmuxWorkspaceState {
  TmuxWorkspaceState._({
    required this.status,
    required List<TmuxSession> sessions,
    this.selectedSessionId,
    this.selectedWindowId,
    this.selectedPaneId,
    this.paneContent,
    this.failure,
    this.isCapturing = false,
  }) : sessions = List<TmuxSession>.unmodifiable(sessions);

  factory TmuxWorkspaceState.disconnected() {
    return TmuxWorkspaceState._(
      status: TmuxWorkspaceStatus.disconnected,
      sessions: const <TmuxSession>[],
    );
  }

  factory TmuxWorkspaceState.idle() {
    return TmuxWorkspaceState._(
      status: TmuxWorkspaceStatus.idle,
      sessions: const <TmuxSession>[],
    );
  }

  factory TmuxWorkspaceState.empty() {
    return TmuxWorkspaceState._(
      status: TmuxWorkspaceStatus.empty,
      sessions: const <TmuxSession>[],
    );
  }

  factory TmuxWorkspaceState.failure(TmuxWorkspaceUiFailure failure) {
    return TmuxWorkspaceState._(
      status: TmuxWorkspaceStatus.failure,
      sessions: const <TmuxSession>[],
      failure: failure,
    );
  }

  factory TmuxWorkspaceState.ready({
    required List<TmuxSession> sessions,
    required TmuxWorkspaceSelection selection,
    TmuxPaneContent? paneContent,
  }) {
    return TmuxWorkspaceState._(
      status: TmuxWorkspaceStatus.ready,
      sessions: sessions,
      selectedSessionId: selection.sessionId,
      selectedWindowId: selection.windowId,
      selectedPaneId: selection.paneId,
      paneContent: paneContent,
    );
  }

  final TmuxWorkspaceStatus status;
  final List<TmuxSession> sessions;
  final String? selectedSessionId;
  final String? selectedWindowId;
  final String? selectedPaneId;
  final TmuxPaneContent? paneContent;
  final TmuxWorkspaceUiFailure? failure;
  final bool isCapturing;

  bool get hasActiveSession => status != TmuxWorkspaceStatus.disconnected;

  bool get canRefresh {
    return hasActiveSession && status != TmuxWorkspaceStatus.loading;
  }

  TmuxSession? get selectedSession {
    return _findSession(sessions, selectedSessionId);
  }

  TmuxWindow? get selectedWindow {
    final TmuxSession? session = selectedSession;
    if (session == null) {
      return null;
    }

    return _findWindow(session, selectedWindowId);
  }

  TmuxPane? get selectedPane {
    final TmuxWindow? window = selectedWindow;
    if (window == null) {
      return null;
    }

    return _findPane(window, selectedPaneId);
  }

  TmuxWorkspaceState copyWith({
    TmuxWorkspaceStatus? status,
    List<TmuxSession>? sessions,
    Object? selectedSessionId = _unset,
    Object? selectedWindowId = _unset,
    Object? selectedPaneId = _unset,
    Object? paneContent = _unset,
    Object? failure = _unset,
    bool? isCapturing,
  }) {
    return TmuxWorkspaceState._(
      status: status ?? this.status,
      sessions: sessions ?? this.sessions,
      selectedSessionId: selectedSessionId == _unset
          ? this.selectedSessionId
          : selectedSessionId as String?,
      selectedWindowId: selectedWindowId == _unset
          ? this.selectedWindowId
          : selectedWindowId as String?,
      selectedPaneId: selectedPaneId == _unset
          ? this.selectedPaneId
          : selectedPaneId as String?,
      paneContent: paneContent == _unset
          ? this.paneContent
          : paneContent as TmuxPaneContent?,
      failure:
          failure == _unset ? this.failure : failure as TmuxWorkspaceUiFailure?,
      isCapturing: isCapturing ?? this.isCapturing,
    );
  }
}

final class TmuxWorkspaceSelection {
  const TmuxWorkspaceSelection({
    required this.sessionId,
    required this.windowId,
    required this.paneId,
  });

  final String? sessionId;
  final String? windowId;
  final String? paneId;
}

final class TmuxWorkspaceController extends Notifier<TmuxWorkspaceState> {
  int _operationSerial = 0;

  @override
  TmuxWorkspaceState build() {
    _nextOperationSerial();
    final SshExecClient? client = ref.watch(tmuxWorkspaceExecClientProvider);
    if (client == null) {
      return TmuxWorkspaceState.disconnected();
    }

    return TmuxWorkspaceState.idle();
  }

  Future<void> refreshWorkspace() async {
    final int operationSerial = _nextOperationSerial();
    final TmuxWorkspaceService? service = _workspaceService();
    if (service == null) {
      state = TmuxWorkspaceState.disconnected();
      return;
    }

    final TmuxWorkspaceState previous = state;
    state = state.copyWith(
      status: TmuxWorkspaceStatus.loading,
      paneContent: null,
      failure: null,
      isCapturing: false,
    );

    final TmuxWorkspaceDiscoveryResult result =
        await service.discoverWorkspace();
    if (!_isCurrentOperation(operationSerial)) {
      return;
    }

    switch (result) {
      case TmuxWorkspaceDiscoverySuccess(:final sessions):
        if (sessions.isEmpty) {
          state = TmuxWorkspaceState.empty();
          return;
        }

        state = TmuxWorkspaceState.ready(
          sessions: sessions,
          selection: _selectionFor(sessions, previous),
        );
      case TmuxWorkspaceDiscoveryFailure(:final failure):
        state = TmuxWorkspaceState.failure(
          TmuxWorkspaceUiFailure.fromWorkspace(
            kind: TmuxWorkspaceUiFailureKind.refreshFailed,
            failure: failure,
          ),
        );
    }
  }

  void selectSession(String sessionId) {
    _nextOperationSerial();
    final TmuxSession? session = _findSession(state.sessions, sessionId);
    if (session == null) {
      return;
    }

    final TmuxWindow? window = _defaultWindow(session);
    final TmuxPane? pane = window == null ? null : _defaultPane(window);

    state = state.copyWith(
      status: TmuxWorkspaceStatus.ready,
      selectedSessionId: session.id,
      selectedWindowId: window?.id,
      selectedPaneId: pane?.id,
      paneContent: null,
      failure: null,
      isCapturing: false,
    );
  }

  void selectWindow(String windowId) {
    _nextOperationSerial();
    final TmuxSession? session = state.selectedSession;
    if (session == null) {
      return;
    }

    final TmuxWindow? window = _findWindow(session, windowId);
    if (window == null) {
      return;
    }

    final TmuxPane? pane = _defaultPane(window);
    state = state.copyWith(
      status: TmuxWorkspaceStatus.ready,
      selectedWindowId: window.id,
      selectedPaneId: pane?.id,
      paneContent: null,
      failure: null,
      isCapturing: false,
    );
  }

  void selectPane(String paneId) {
    _nextOperationSerial();
    final TmuxWindow? window = state.selectedWindow;
    if (window == null || _findPane(window, paneId) == null) {
      return;
    }

    state = state.copyWith(
      status: TmuxWorkspaceStatus.ready,
      selectedPaneId: paneId,
      paneContent: null,
      failure: null,
      isCapturing: false,
    );
  }

  Future<void> captureSelectedPane() async {
    final int operationSerial = _nextOperationSerial();
    final TmuxWorkspaceService? service = _workspaceService();
    if (service == null) {
      state = TmuxWorkspaceState.disconnected();
      return;
    }

    final TmuxPane? pane = state.selectedPane;
    if (pane == null) {
      return;
    }

    state = state.copyWith(
      isCapturing: true,
      paneContent: null,
      failure: null,
    );

    final TmuxPaneCaptureResult result = await service.capturePane(
      pane.id,
      escapeSequences: false,
      visibleLineCount: pane.height,
    );
    if (!_isCurrentOperation(operationSerial) ||
        state.selectedPaneId != pane.id) {
      return;
    }

    switch (result) {
      case TmuxPaneCaptureSuccess(:final content):
        state = state.copyWith(
          status: TmuxWorkspaceStatus.ready,
          paneContent: content,
          failure: null,
          isCapturing: false,
        );
      case TmuxPaneCaptureFailure(:final failure):
        state = state.copyWith(
          paneContent: null,
          failure: TmuxWorkspaceUiFailure.fromWorkspace(
            kind: TmuxWorkspaceUiFailureKind.captureFailed,
            failure: failure,
          ),
          isCapturing: false,
        );
    }
  }

  void clearOnDisconnect() {
    _nextOperationSerial();
    state = TmuxWorkspaceState.disconnected();
  }

  TmuxWorkspaceService? _workspaceService() {
    final SshExecClient? client = ref.read(tmuxWorkspaceExecClientProvider);
    if (client == null) {
      return null;
    }

    return ref.read(tmuxWorkspaceServiceFactoryProvider)(client);
  }

  int _nextOperationSerial() {
    _operationSerial += 1;
    return _operationSerial;
  }

  bool _isCurrentOperation(int operationSerial) {
    return operationSerial == _operationSerial;
  }
}

const Object _unset = Object();

TmuxWorkspaceSelection _selectionFor(
  List<TmuxSession> sessions,
  TmuxWorkspaceState previous,
) {
  final TmuxSession? previousSession = _findSession(
    sessions,
    previous.selectedSessionId,
  );
  final TmuxSession? session = previousSession ?? _defaultSession(sessions);
  if (session == null) {
    return const TmuxWorkspaceSelection(
      sessionId: null,
      windowId: null,
      paneId: null,
    );
  }

  final TmuxWindow? previousWindow = _findWindow(
    session,
    previous.selectedWindowId,
  );
  final TmuxWindow? window = previousWindow ?? _defaultWindow(session);
  if (window == null) {
    return TmuxWorkspaceSelection(
      sessionId: session.id,
      windowId: null,
      paneId: null,
    );
  }

  final TmuxPane? previousPane = _findPane(window, previous.selectedPaneId);
  final TmuxPane? pane = previousPane ?? _defaultPane(window);

  return TmuxWorkspaceSelection(
    sessionId: session.id,
    windowId: window.id,
    paneId: pane?.id,
  );
}

TmuxSession? _defaultSession(List<TmuxSession> sessions) {
  for (final TmuxSession session in sessions) {
    if (session.attached) {
      return session;
    }
  }

  return sessions.isEmpty ? null : sessions.first;
}

TmuxWindow? _defaultWindow(TmuxSession session) {
  for (final TmuxWindow window in session.windows) {
    if (window.active) {
      return window;
    }
  }

  return session.windows.isEmpty ? null : session.windows.first;
}

TmuxPane? _defaultPane(TmuxWindow window) {
  for (final TmuxPane pane in window.panes) {
    if (pane.active) {
      return pane;
    }
  }

  return window.panes.isEmpty ? null : window.panes.first;
}

TmuxSession? _findSession(List<TmuxSession> sessions, String? sessionId) {
  if (sessionId == null) {
    return null;
  }

  for (final TmuxSession session in sessions) {
    if (session.id == sessionId) {
      return session;
    }
  }

  return null;
}

TmuxWindow? _findWindow(TmuxSession session, String? windowId) {
  if (windowId == null) {
    return null;
  }

  for (final TmuxWindow window in session.windows) {
    if (window.id == windowId) {
      return window;
    }
  }

  return null;
}

TmuxPane? _findPane(TmuxWindow window, String? paneId) {
  if (paneId == null) {
    return null;
  }

  for (final TmuxPane pane in window.panes) {
    if (pane.id == paneId) {
      return pane;
    }
  }

  return null;
}
