import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';
import 'package:telemux/services/tmux/tmux_commands.dart';
import 'package:telemux/services/tmux/tmux_viewport_lease.dart';

void main() {
  group('TmuxViewportLeaseService', () {
    test(
      'waits for the remote ready marker before returning a lease',
      () async {
        final _FakeShellSession session = _FakeShellSession();
        final _FakeInteractiveClient client = _FakeInteractiveClient(session);
        final TmuxViewportLeaseService service = TmuxViewportLeaseService(
          client: client,
        );

        final Future<TmuxViewportLease> acquisition = service.acquire(
          sessionId: r'$0',
          paneId: '%3',
          cols: 120,
          rows: 42,
        );
        await pumpEventQueue();

        expect(client.commands, hasLength(1));
        expect(client.ptys, hasLength(1));
        expect(client.ptys.single.cols, 120);
        expect(client.ptys.single.rows, 42);
        expect(client.commands.single, contains('@telemux_focus_owner'));
        expect(session.closed, isFalse);

        session.emit('${TmuxCommands.captureViewportLeaseReadyMarker}\n');
        final TmuxViewportLease lease = await acquisition;

        await lease.release();
        expect(session.closed, isTrue);
      },
    );

    test(
      'coalesces a resize burst to the latest bounded grid and closes once',
      () async {
        final _FakeShellSession session = _FakeShellSession();
        final TmuxViewportLeaseService service = TmuxViewportLeaseService(
          client: _FakeInteractiveClient(session),
          resizeDebounce: Duration.zero,
        );
        final Future<TmuxViewportLease> acquisition = service.acquire(
          sessionId: r'$0',
          paneId: '%3',
          cols: 80,
          rows: 24,
        );
        await pumpEventQueue();
        session.emit('${TmuxCommands.captureViewportLeaseReadyMarker}\n');
        final TmuxViewportLease lease = await acquisition;

        lease.resize(81, 25);
        lease.resize(100, 30);
        lease.resize(120, 42);
        lease.resize(0, 42);
        await pumpEventQueue();

        expect(session.writes, <String>['120 42\n']);
        final Future<void> firstRelease = lease.release();
        final Future<void> secondRelease = lease.release();
        expect(firstRelease, same(secondRelease));
        await firstRelease;
        expect(session.closeCalls, 1);
      },
    );

    test(
      'waits for delayed remote cleanup before opening a replacement',
      () async {
        final _FakeRemoteViewport remoteViewport = _FakeRemoteViewport();
        final _FakeShellSession firstSession = _FakeShellSession(
          completeDoneOnClose: false,
          onRemoteDone: remoteViewport.release,
        );
        final _FakeShellSession secondSession = _FakeShellSession(
          onRemoteDone: remoteViewport.release,
        );
        final _FakeInteractiveClient client = _FakeInteractiveClient(
          firstSession,
          additionalSessions: <SshShellSession>[secondSession],
          onOpen: remoteViewport.acquire,
        );
        final TmuxViewportLeaseService service = TmuxViewportLeaseService(
          client: client,
        );

        final Future<TmuxViewportLease> firstAcquisition = service.acquire(
          sessionId: r'$0',
          paneId: '%3',
          cols: 80,
          rows: 24,
        );
        await pumpEventQueue();
        firstSession.emit('${TmuxCommands.captureViewportLeaseReadyMarker}\n');
        final TmuxViewportLease firstLease = await firstAcquisition;

        final Future<TmuxViewportLease> secondAcquisition = service.acquire(
          sessionId: r'$0',
          paneId: '%3',
          cols: 120,
          rows: 42,
        );
        await pumpEventQueue();

        expect(firstSession.closeCalls, 1);
        expect(secondSession.closeCalls, 0);
        expect(client.commands, hasLength(1));
        expect(remoteViewport.snapshots, hasLength(1));
        remoteViewport.expectOriginalSnapshot(remoteViewport.snapshots[0]);

        firstSession.completeRemoteDone();
        await pumpEventQueue();

        expect(client.commands, hasLength(2));
        expect(remoteViewport.snapshots, hasLength(2));
        remoteViewport.expectOriginalSnapshot(remoteViewport.snapshots[1]);

        secondSession.emit('${TmuxCommands.captureViewportLeaseReadyMarker}\n');
        final TmuxViewportLease secondLease = await secondAcquisition;

        await firstLease.release();
        expect(firstSession.closeCalls, 1);
        await secondLease.release();
        expect(secondSession.closeCalls, 1);
        remoteViewport.expectOriginalState();
      },
    );

    test('cleanup timeout rejects a replacement without opening it', () async {
      final _FakeRemoteViewport remoteViewport = _FakeRemoteViewport();
      final _FakeShellSession firstSession = _FakeShellSession(
        completeDoneOnClose: false,
        onRemoteDone: remoteViewport.release,
      );
      final _FakeShellSession secondSession = _FakeShellSession(
        onRemoteDone: remoteViewport.release,
      );
      final _FakeInteractiveClient client = _FakeInteractiveClient(
        firstSession,
        additionalSessions: <SshShellSession>[secondSession],
        onOpen: remoteViewport.acquire,
      );
      final TmuxViewportLeaseService service = TmuxViewportLeaseService(
        client: client,
        cleanupTimeout: const Duration(milliseconds: 1),
      );

      final Future<TmuxViewportLease> firstAcquisition = service.acquire(
        sessionId: r'$0',
        paneId: '%3',
        cols: 80,
        rows: 24,
      );
      await pumpEventQueue();
      firstSession.emit('${TmuxCommands.captureViewportLeaseReadyMarker}\n');
      await firstAcquisition;

      final TmuxViewportLeaseException failure = await _expectLeaseFailure(
        service.acquire(sessionId: r'$0', paneId: '%3', cols: 120, rows: 42),
      );

      expect(failure.kind, TmuxViewportLeaseFailureKind.cleanupTimeout);
      expect(failure.toString(), isNot(contains('original-layout')));
      expect(firstSession.closeCalls, 1);
      expect(client.commands, hasLength(1));
      expect(remoteViewport.snapshots, hasLength(1));

      firstSession.completeRemoteDone();
      await pumpEventQueue();
      remoteViewport.expectOriginalState();
    });

    test('rejects invalid targets and grids before opening SSH', () async {
      final _FakeInteractiveClient client = _FakeInteractiveClient(
        _FakeShellSession(),
      );
      final TmuxViewportLeaseService service = TmuxViewportLeaseService(
        client: client,
      );

      await expectLater(
        service.acquire(sessionId: 'main', paneId: '%3', cols: 80, rows: 24),
        throwsA(
          isA<TmuxViewportLeaseException>().having(
            (TmuxViewportLeaseException error) => error.kind,
            'kind',
            TmuxViewportLeaseFailureKind.invalidTarget,
          ),
        ),
      );
      await expectLater(
        service.acquire(sessionId: r'$0', paneId: '%3', cols: 0, rows: 24),
        throwsA(
          isA<TmuxViewportLeaseException>().having(
            (TmuxViewportLeaseException error) => error.kind,
            'kind',
            TmuxViewportLeaseFailureKind.invalidViewport,
          ),
        ),
      );
      await expectLater(
        service.acquire(
          sessionId: r'$0',
          paneId: '%3',
          cols: TmuxCommands.maxViewportColumns + 1,
          rows: 24,
        ),
        throwsA(
          isA<TmuxViewportLeaseException>().having(
            (TmuxViewportLeaseException error) => error.kind,
            'kind',
            TmuxViewportLeaseFailureKind.invalidViewport,
          ),
        ),
      );

      expect(client.commands, isEmpty);
    });

    test(
      'sanitizes ready protocol and PTY failures while closing an orphan',
      () async {
        final _FakeShellSession session = _FakeShellSession();
        final TmuxViewportLeaseService service = TmuxViewportLeaseService(
          client: _FakeInteractiveClient(session),
        );
        final Future<TmuxViewportLease> acquisition = service.acquire(
          sessionId: r'$0',
          paneId: '%3',
          cols: 80,
          rows: 24,
        );
        await pumpEventQueue();
        session.emit('sensitive terminal bytes\n');

        await expectLater(
          acquisition,
          throwsA(
            isA<TmuxViewportLeaseException>().having(
              (TmuxViewportLeaseException error) => error.kind,
              'kind',
              TmuxViewportLeaseFailureKind.protocolRejected,
            ),
          ),
        );
        expect(session.closed, isTrue);

        final _FakeShellSession timeoutSession = _FakeShellSession();
        final TmuxViewportLeaseService timeoutService =
            TmuxViewportLeaseService(
              client: _FakeInteractiveClient(timeoutSession),
              readyTimeout: const Duration(milliseconds: 1),
            );
        await expectLater(
          timeoutService.acquire(
            sessionId: r'$0',
            paneId: '%3',
            cols: 80,
            rows: 24,
          ),
          throwsA(
            isA<TmuxViewportLeaseException>().having(
              (TmuxViewportLeaseException error) => error.kind,
              'kind',
              TmuxViewportLeaseFailureKind.readyTimeout,
            ),
          ),
        );
        expect(timeoutSession.closed, isTrue);

        final TmuxViewportLeaseService failedService = TmuxViewportLeaseService(
          client: _FakeInteractiveClient(
            _FakeShellSession(),
            openError: StateError('sensitive host failure'),
          ),
        );
        final TmuxViewportLeaseException openFailure =
            await _expectLeaseFailure(
              failedService.acquire(
                sessionId: r'$0',
                paneId: '%3',
                cols: 80,
                rows: 24,
              ),
            );
        expect(openFailure.kind, TmuxViewportLeaseFailureKind.ptyOpenFailed);
        expect(
          openFailure.toString(),
          isNot(contains('sensitive host failure')),
        );
      },
    );

    test(
      'rejects unbounded or trailing ready output without exposing it',
      () async {
        const String sensitiveMarker = 'sensitive-terminal-marker';
        final _FakeShellSession newlineLessSession = _FakeShellSession();
        final TmuxViewportLeaseService newlineLessService =
            TmuxViewportLeaseService(
              client: _FakeInteractiveClient(newlineLessSession),
            );
        final Future<TmuxViewportLease> newlineLessAcquisition =
            newlineLessService.acquire(
              sessionId: r'$0',
              paneId: '%3',
              cols: 80,
              rows: 24,
            );
        await pumpEventQueue();
        newlineLessSession.emit(
          '${TmuxCommands.captureViewportLeaseReadyMarker}$sensitiveMarker',
        );

        final TmuxViewportLeaseException newlineLessFailure =
            await _expectLeaseFailure(newlineLessAcquisition);
        expect(
          newlineLessFailure.kind,
          TmuxViewportLeaseFailureKind.protocolRejected,
        );
        expect(newlineLessFailure.toString(), isNot(contains(sensitiveMarker)));
        expect(newlineLessSession.closed, isTrue);

        final _FakeShellSession trailingSession = _FakeShellSession();
        final TmuxViewportLeaseService trailingService =
            TmuxViewportLeaseService(
              client: _FakeInteractiveClient(trailingSession),
            );
        final Future<TmuxViewportLease> trailingAcquisition = trailingService
            .acquire(sessionId: r'$0', paneId: '%3', cols: 80, rows: 24);
        await pumpEventQueue();
        trailingSession.emit(
          '${TmuxCommands.captureViewportLeaseReadyMarker}\n$sensitiveMarker',
        );

        final TmuxViewportLeaseException trailingFailure =
            await _expectLeaseFailure(trailingAcquisition);
        expect(
          trailingFailure.kind,
          TmuxViewportLeaseFailureKind.protocolRejected,
        );
        expect(trailingFailure.toString(), isNot(contains(sensitiveMarker)));
        expect(trailingSession.closed, isTrue);

        final _FakeShellSession splitTrailingSession = _FakeShellSession();
        final TmuxViewportLeaseService splitTrailingService =
            TmuxViewportLeaseService(
              client: _FakeInteractiveClient(splitTrailingSession),
            );
        final Future<TmuxViewportLease> splitTrailingAcquisition =
            splitTrailingService.acquire(
              sessionId: r'$0',
              paneId: '%3',
              cols: 80,
              rows: 24,
            );
        await pumpEventQueue();
        splitTrailingSession.emit(
          '${TmuxCommands.captureViewportLeaseReadyMarker}\n',
        );
        splitTrailingSession.emit(sensitiveMarker);

        final TmuxViewportLeaseException splitTrailingFailure =
            await _expectLeaseFailure(splitTrailingAcquisition);
        expect(
          splitTrailingFailure.kind,
          TmuxViewportLeaseFailureKind.protocolRejected,
        );
        expect(
          splitTrailingFailure.toString(),
          isNot(contains(sensitiveMarker)),
        );
        expect(splitTrailingSession.closed, isTrue);
      },
    );

    test('releases a ready lease when any later output arrives', () async {
      const String sensitiveMarker = 'late-sensitive-terminal-marker';
      final _FakeShellSession session = _FakeShellSession();
      final TmuxViewportLeaseService service = TmuxViewportLeaseService(
        client: _FakeInteractiveClient(session),
      );
      final Future<TmuxViewportLease> acquisition = service.acquire(
        sessionId: r'$0',
        paneId: '%3',
        cols: 80,
        rows: 24,
      );
      await pumpEventQueue();
      session.emit('${TmuxCommands.captureViewportLeaseReadyMarker}\n');
      final TmuxViewportLease lease = await acquisition;

      session.emit(sensitiveMarker);
      await pumpEventQueue();

      expect(session.closeCalls, 1);
      await lease.release();
      expect(session.closeCalls, 1);
    });
  });
}

Future<TmuxViewportLeaseException> _expectLeaseFailure(
  Future<TmuxViewportLease> acquisition,
) async {
  try {
    await acquisition;
  } on TmuxViewportLeaseException catch (error) {
    return error;
  }

  fail('Expected a sanitized viewport lease failure.');
}

final class _FakeInteractiveClient implements SshInteractiveClient {
  _FakeInteractiveClient(
    SshShellSession session, {
    this.openError,
    List<SshShellSession>? additionalSessions,
    this.onOpen,
  }) : _sessions = <SshShellSession>[session, ...?additionalSessions];

  final List<SshShellSession> _sessions;
  final Object? openError;
  final void Function(SshPtyConfig pty)? onOpen;
  final List<String> commands = <String>[];
  final List<SshPtyConfig> ptys = <SshPtyConfig>[];
  int _nextSession = 0;

  @override
  Future<SshShellSession> openCommand(
    String command, {
    SshPtyConfig pty = const SshPtyConfig(),
  }) {
    commands.add(command);
    ptys.add(pty);
    final Object? error = openError;
    if (error != null) {
      return Future<SshShellSession>.error(error);
    }
    if (_nextSession >= _sessions.length) {
      return Future<SshShellSession>.error(
        StateError('No fake shell session was configured.'),
      );
    }
    final SshShellSession session = _sessions[_nextSession];
    _nextSession += 1;
    onOpen?.call(pty);
    return Future<SshShellSession>.value(session);
  }

  @override
  Future<SshShellSession> openShell({SshPtyConfig pty = const SshPtyConfig()}) {
    throw UnimplementedError();
  }
}

final class _FakeShellSession implements SshShellSession {
  _FakeShellSession({this.completeDoneOnClose = true, this.onRemoteDone})
    : _output = StreamController<Uint8List>(sync: true);

  final StreamController<Uint8List> _output;
  final Completer<void> _done = Completer<void>();
  final List<String> writes = <String>[];
  final bool completeDoneOnClose;
  final void Function()? onRemoteDone;
  int closeCalls = 0;

  bool get closed => closeCalls > 0;

  void emit(String value) {
    _output.add(Uint8List.fromList(utf8.encode(value)));
  }

  void completeRemoteDone() {
    if (_done.isCompleted) {
      return;
    }

    onRemoteDone?.call();
    _done.complete();
  }

  @override
  Future<void> close() async {
    closeCalls += 1;
    if (completeDoneOnClose) {
      completeRemoteDone();
    }
  }

  @override
  Future<void> get done => _done.future;

  @override
  Stream<Uint8List> get output => _output.stream;

  @override
  void resize(int cols, int rows) {}

  @override
  void write(Uint8List data) {
    writes.add(utf8.decode(data));
  }
}

final class _FakeRemoteViewport {
  static const String _originalLayout = 'original-layout';
  static const String _originalPolicy = 'inherited';
  static const int _originalCols = 100;
  static const int _originalRows = 40;

  String layout = _originalLayout;
  String windowSizePolicy = _originalPolicy;
  int cols = _originalCols;
  int rows = _originalRows;
  bool zoomed = false;
  bool _active = false;
  _FakeViewportSnapshot? _activeSnapshot;
  final List<_FakeViewportSnapshot> snapshots = <_FakeViewportSnapshot>[];

  void acquire(SshPtyConfig pty) {
    if (_active) {
      throw StateError('Remote viewport owner was overwritten.');
    }

    final _FakeViewportSnapshot snapshot = _FakeViewportSnapshot(
      layout: layout,
      windowSizePolicy: windowSizePolicy,
      cols: cols,
      rows: rows,
      zoomed: zoomed,
    );
    snapshots.add(snapshot);
    _activeSnapshot = snapshot;
    _active = true;
    layout = 'lease-layout';
    windowSizePolicy = 'latest';
    cols = pty.cols;
    rows = pty.rows;
    zoomed = true;
  }

  void release() {
    final _FakeViewportSnapshot? snapshot = _activeSnapshot;
    if (!_active || snapshot == null) {
      return;
    }

    layout = snapshot.layout;
    windowSizePolicy = snapshot.windowSizePolicy;
    cols = snapshot.cols;
    rows = snapshot.rows;
    zoomed = snapshot.zoomed;
    _activeSnapshot = null;
    _active = false;
  }

  void expectOriginalSnapshot(_FakeViewportSnapshot snapshot) {
    expect(snapshot.layout, _originalLayout);
    expect(snapshot.windowSizePolicy, _originalPolicy);
    expect(snapshot.cols, _originalCols);
    expect(snapshot.rows, _originalRows);
    expect(snapshot.zoomed, isFalse);
  }

  void expectOriginalState() {
    expect(layout, _originalLayout);
    expect(windowSizePolicy, _originalPolicy);
    expect(cols, _originalCols);
    expect(rows, _originalRows);
    expect(zoomed, isFalse);
  }
}

final class _FakeViewportSnapshot {
  const _FakeViewportSnapshot({
    required this.layout,
    required this.windowSizePolicy,
    required this.cols,
    required this.rows,
    required this.zoomed,
  });

  final String layout;
  final String windowSizePolicy;
  final int cols;
  final int rows;
  final bool zoomed;
}
