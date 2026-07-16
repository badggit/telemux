import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/active_live_terminal_intent.dart';
import 'package:telemux/models/terminal_resume_descriptor.dart';
import 'package:telemux/providers/active_terminal_supervisor_provider.dart';
import 'package:telemux/services/platform/terminal_foreground_service.dart';
import 'package:telemux/services/security/terminal_resume_repository.dart';

void main() {
  group('ActiveTerminalSupervisorController', () {
    test('opens in permission, service, descriptor, and PTY order', () async {
      final List<String> events = <String>[];
      final _FakeForegroundService service = _FakeForegroundService(
        log: events,
      );
      final _FakeResumeRepository resumes = _FakeResumeRepository(log: events);
      final _FakeStreamingPort streaming = _FakeStreamingPort(log: events);
      final _FakeConnectionPort connections = _FakeConnectionPort(log: events);
      final ProviderContainer container = _container(
        service: service,
        resumes: resumes,
        streaming: streaming,
        connections: connections,
      );
      addTearDown(container.dispose);

      await container
          .read(activeTerminalSupervisorProvider.notifier)
          .openLive(_intent());

      expect(events, <String>[
        'permission',
        'service.start',
        'resume.save',
        'pty.open',
      ]);
      expect(
        container.read(activeTerminalSupervisorProvider).status,
        ActiveTerminalSupervisorStatus.activeForeground,
      );
      expect(resumes.lastSaved?.sessionId, r'$1');
      expect(streaming.openedIntents.single, _intent());
    });

    test(
      'retains a granted live terminal across background and resume',
      () async {
        final _FakeForegroundService service = _FakeForegroundService();
        final _FakeStreamingPort streaming = _FakeStreamingPort();
        final ProviderContainer container = _container(
          service: service,
          streaming: streaming,
        );
        addTearDown(container.dispose);
        final ActiveTerminalSupervisorController controller = container.read(
          activeTerminalSupervisorProvider.notifier,
        );

        await controller.openLive(_intent());
        await controller.handleLifecycle(AppLifecycleState.paused);

        expect(streaming.lifecycleRequests.single.keepAlive, isTrue);
        expect(
          container.read(activeTerminalSupervisorProvider).status,
          ActiveTerminalSupervisorStatus.activeBackground,
        );
        final int opensBeforeResume = streaming.openedIntents.length;

        controller.setRootAccessAllowed(false);
        await pumpEventQueue();

        expect(service.stopCalls, 0);
        expect(streaming.closeCalls, 0);

        controller.setRootAccessAllowed(true);

        await controller.handleLifecycle(AppLifecycleState.resumed);

        expect(streaming.openedIntents, hasLength(opensBeforeResume));
        expect(
          container.read(activeTerminalSupervisorProvider).status,
          ActiveTerminalSupervisorStatus.activeForeground,
        );
      },
    );

    test(
      'uses foreground-only close and reopen when notification is denied',
      () async {
        final _FakeForegroundService service = _FakeForegroundService(
          permission: TerminalForegroundServicePermissionStatus.denied,
        );
        final _FakeStreamingPort streaming = _FakeStreamingPort();
        final ProviderContainer container = _container(
          service: service,
          streaming: streaming,
        );
        addTearDown(container.dispose);
        final ActiveTerminalSupervisorController controller = container.read(
          activeTerminalSupervisorProvider.notifier,
        );

        await controller.openLive(_intent());
        await controller.handleLifecycle(AppLifecycleState.paused);
        await controller.handleLifecycle(AppLifecycleState.resumed);

        expect(streaming.lifecycleRequests.single.keepAlive, isFalse);
        expect(streaming.openedIntents, hasLength(2));
        expect(service.startCalls, 0);
        expect(
          container.read(activeTerminalSupervisorProvider).isForegroundOnly,
          isTrue,
        );
      },
    );

    test(
      'downgrades safely to foreground-only when service start fails',
      () async {
        final _FakeForegroundService service = _FakeForegroundService(
          startResult: TerminalForegroundServiceCommandResult.unavailable,
        );
        final ProviderContainer container = _container(service: service);
        addTearDown(container.dispose);

        await container
            .read(activeTerminalSupervisorProvider.notifier)
            .openLive(_intent());

        expect(service.startCalls, 1);
        expect(
          container.read(activeTerminalSupervisorProvider).isForegroundOnly,
          isTrue,
        );
      },
    );

    test(
      'contains a synchronous resume-save failure without leaking Live',
      () async {
        const String marker = 'sensitive-sync-save-marker';
        final _FakeForegroundService service = _FakeForegroundService();
        final _FakeResumeRepository resumes = _FakeResumeRepository(
          synchronousSaveError: const _SensitiveSaveFailure(marker),
        );
        final _FakeStreamingPort streaming = _FakeStreamingPort();
        final ProviderContainer container = _container(
          service: service,
          resumes: resumes,
          streaming: streaming,
        );
        addTearDown(container.dispose);
        final ActiveTerminalSupervisorController controller = container.read(
          activeTerminalSupervisorProvider.notifier,
        );

        await controller.openLive(_intent());

        expect(streaming.openedIntents, hasLength(1));
        expect(
          container.read(activeTerminalSupervisorProvider).status,
          ActiveTerminalSupervisorStatus.activeForeground,
        );
        expect(
          container.read(activeTerminalSupervisorProvider).toString(),
          isNot(contains(marker)),
        );

        await controller.exit(
          ActiveTerminalSupervisorExitReason.backToWorkspace,
        );

        expect(service.stopCalls, 1);
        expect(streaming.closeCalls, 1);
        expect(resumes.clearCalls, 1);
      },
    );

    test('recovers with the current PTY before rebuilding SSH', () async {
      final _FakeStreamingPort streaming = _FakeStreamingPort(
        results: <ActiveLiveTerminalStreamOpenResult>[
          ActiveLiveTerminalStreamOpenResult.opened,
          ActiveLiveTerminalStreamOpenResult.opened,
        ],
      );
      final _FakeConnectionPort connections = _FakeConnectionPort();
      final ProviderContainer container = _container(
        streaming: streaming,
        connections: connections,
      );
      addTearDown(container.dispose);
      final ActiveTerminalSupervisorController controller = container.read(
        activeTerminalSupervisorProvider.notifier,
      );

      await controller.openLive(_intent());
      streaming.emit(
        const ActiveLiveTerminalStreamEvent.interrupted(
          ActiveLiveTerminalStreamInterruption.recoverable,
        ),
      );
      await pumpEventQueue();

      expect(streaming.openedIntents, hasLength(2));
      expect(connections.recoveryRequests, isEmpty);
      expect(
        container.read(activeTerminalSupervisorProvider).status,
        ActiveTerminalSupervisorStatus.activeForeground,
      );
    });

    test(
      'rebuilds the exact profile after a stale PTY then reattaches',
      () async {
        final _FakeStreamingPort streaming = _FakeStreamingPort(
          results: <ActiveLiveTerminalStreamOpenResult>[
            ActiveLiveTerminalStreamOpenResult.opened,
            ActiveLiveTerminalStreamOpenResult.unavailable,
            ActiveLiveTerminalStreamOpenResult.opened,
          ],
        );
        final _FakeConnectionPort connections = _FakeConnectionPort();
        final ProviderContainer container = _container(
          streaming: streaming,
          connections: connections,
        );
        addTearDown(container.dispose);
        final ActiveTerminalSupervisorController controller = container.read(
          activeTerminalSupervisorProvider.notifier,
        );

        await controller.openLive(_intent());
        streaming.emit(
          const ActiveLiveTerminalStreamEvent.interrupted(
            ActiveLiveTerminalStreamInterruption.recoverable,
          ),
        );
        await pumpEventQueue();

        expect(connections.recoveryRequests, <String>['connection-opaque-42']);
        expect(streaming.openedIntents, hasLength(3));
        expect(
          container.read(activeTerminalSupervisorProvider).status,
          ActiveTerminalSupervisorStatus.activeForeground,
        );
      },
    );

    test(
      'never falls back automatically after host-key or target loss',
      () async {
        final _FakeStreamingPort streaming = _FakeStreamingPort(
          results: <ActiveLiveTerminalStreamOpenResult>[
            ActiveLiveTerminalStreamOpenResult.opened,
            ActiveLiveTerminalStreamOpenResult.unavailable,
          ],
        );
        final _FakeConnectionPort connections = _FakeConnectionPort(
          recovery: ActiveLiveTerminalConnectionRecoveryResult.hostKeyApproval,
        );
        final ProviderContainer container = _container(
          streaming: streaming,
          connections: connections,
        );
        addTearDown(container.dispose);

        await container
            .read(activeTerminalSupervisorProvider.notifier)
            .openLive(_intent());
        streaming.emit(
          const ActiveLiveTerminalStreamEvent.interrupted(
            ActiveLiveTerminalStreamInterruption.recoverable,
          ),
        );
        await pumpEventQueue();

        final ActiveTerminalSupervisorState state = container.read(
          activeTerminalSupervisorProvider,
        );
        expect(state.status, ActiveTerminalSupervisorStatus.awaitingRetry);
        expect(
          state.failureKind,
          ActiveTerminalSupervisorFailureKind.hostKeyApproval,
        );
        expect(streaming.openedIntents, hasLength(2));
        expect(state.toString(), isNot(contains('connection-opaque-42')));
      },
    );

    test(
      'bounds automatic recovery and gives retry a new generation',
      () async {
        final _FakeStreamingPort streaming = _FakeStreamingPort(
          results: <ActiveLiveTerminalStreamOpenResult>[
            ActiveLiveTerminalStreamOpenResult.opened,
            ActiveLiveTerminalStreamOpenResult.failed,
            ActiveLiveTerminalStreamOpenResult.failed,
            ActiveLiveTerminalStreamOpenResult.opened,
          ],
        );
        final _FakeConnectionPort connections = _FakeConnectionPort(
          recovery: ActiveLiveTerminalConnectionRecoveryResult.recovered,
        );
        final ProviderContainer container = _container(
          streaming: streaming,
          connections: connections,
          retryPolicy: const ActiveTerminalSupervisorRetryPolicy(
            maximumAutomaticAttempts: 1,
            maximumElapsed: Duration(minutes: 1),
          ),
        );
        addTearDown(container.dispose);
        final ActiveTerminalSupervisorController controller = container.read(
          activeTerminalSupervisorProvider.notifier,
        );

        await controller.openLive(_intent());
        streaming.emit(
          const ActiveLiveTerminalStreamEvent.interrupted(
            ActiveLiveTerminalStreamInterruption.recoverable,
          ),
        );
        await pumpEventQueue();
        streaming.emit(
          const ActiveLiveTerminalStreamEvent.interrupted(
            ActiveLiveTerminalStreamInterruption.recoverable,
          ),
        );
        await pumpEventQueue();

        expect(
          container.read(activeTerminalSupervisorProvider).failureKind,
          ActiveTerminalSupervisorFailureKind.retryExhausted,
        );
        final int generationBeforeRetry = container
            .read(activeTerminalSupervisorProvider)
            .generation;

        await controller.retry();

        expect(
          container.read(activeTerminalSupervisorProvider).generation,
          greaterThan(generationBeforeRetry),
        );
        expect(
          container.read(activeTerminalSupervisorProvider).status,
          ActiveTerminalSupervisorStatus.activeForeground,
        );
      },
    );

    test(
      'clears descriptor before teardown and ignores late opens after Back',
      () async {
        final Completer<ActiveLiveTerminalStreamOpenResult> delayedOpen =
            Completer<ActiveLiveTerminalStreamOpenResult>();
        final List<String> events = <String>[];
        final _FakeStreamingPort streaming = _FakeStreamingPort(
          log: events,
          delayedResults: <Future<ActiveLiveTerminalStreamOpenResult>>[
            delayedOpen.future,
          ],
        );
        final _FakeResumeRepository resumes = _FakeResumeRepository(
          log: events,
        );
        final _FakeForegroundService service = _FakeForegroundService(
          log: events,
        );
        final ProviderContainer container = _container(
          service: service,
          resumes: resumes,
          streaming: streaming,
        );
        addTearDown(container.dispose);
        final ActiveTerminalSupervisorController controller = container.read(
          activeTerminalSupervisorProvider.notifier,
        );

        final Future<void> opening = controller.openLive(_intent());
        await pumpEventQueue();
        await controller.exit(
          ActiveTerminalSupervisorExitReason.backToWorkspace,
        );
        delayedOpen.complete(ActiveLiveTerminalStreamOpenResult.opened);
        await opening;

        expect(
          events.indexOf('resume.clear'),
          lessThan(events.indexOf('pty.close')),
        );
        expect(streaming.closeCalls, 1);
        expect(service.stopCalls, 1);
        expect(
          container.read(activeTerminalSupervisorProvider).status,
          ActiveTerminalSupervisorStatus.idle,
        );
      },
    );

    test(
      'stops a foreground service that starts after Back without reopening Live',
      () async {
        final Completer<TerminalForegroundServiceCommandResult> delayedStart =
            Completer<TerminalForegroundServiceCommandResult>();
        final _FakeForegroundService service = _FakeForegroundService(
          delayedStart: delayedStart.future,
        );
        final _FakeStreamingPort streaming = _FakeStreamingPort();
        final ProviderContainer container = _container(
          service: service,
          streaming: streaming,
        );
        addTearDown(container.dispose);
        final ActiveTerminalSupervisorController controller = container.read(
          activeTerminalSupervisorProvider.notifier,
        );

        final Future<void> opening = controller.openLive(_intent());
        await pumpEventQueue();
        final Future<void> exiting = controller.exit(
          ActiveTerminalSupervisorExitReason.backToWorkspace,
        );
        var exitCompleted = false;
        unawaited(
          exiting.then<void>((_) {
            exitCompleted = true;
          }),
        );
        await pumpEventQueue();
        expect(exitCompleted, isFalse);

        delayedStart.complete(TerminalForegroundServiceCommandResult.succeeded);
        await Future.wait<void>(<Future<void>>[opening, exiting]);

        expect(service.stopCalls, 1);
        expect(service.isRunning, isFalse);
        expect(streaming.openedIntents, isEmpty);
        expect(controller.currentIntent, isNull);
        expect(
          container.read(activeTerminalSupervisorProvider).status,
          ActiveTerminalSupervisorStatus.idle,
        );
      },
    );

    test(
      'clears only after a delayed descriptor save cannot resurrect resume',
      () async {
        final Completer<void> delayedSave = Completer<void>();
        final List<String> events = <String>[];
        final _FakeResumeRepository resumes = _FakeResumeRepository(
          delayedSave: delayedSave.future,
          log: events,
        );
        final _FakeStreamingPort streaming = _FakeStreamingPort(log: events);
        final ProviderContainer container = _container(
          resumes: resumes,
          streaming: streaming,
        );
        addTearDown(container.dispose);
        final ActiveTerminalSupervisorController controller = container.read(
          activeTerminalSupervisorProvider.notifier,
        );

        final Future<void> opening = controller.openLive(_intent());
        await pumpEventQueue();
        final Future<void> exiting = controller.exit(
          ActiveTerminalSupervisorExitReason.backToWorkspace,
        );
        var exitCompleted = false;
        unawaited(
          exiting.then<void>((_) {
            exitCompleted = true;
          }),
        );
        await pumpEventQueue();
        expect(exitCompleted, isFalse);

        delayedSave.complete();
        await Future.wait<void>(<Future<void>>[opening, exiting]);

        expect(resumes.lastSaved, isNull);
        expect(
          events.indexOf('resume.save'),
          lessThan(events.indexOf('resume.clear')),
        );
        expect(streaming.openedIntents, isEmpty);
        expect(
          container.read(activeTerminalSupervisorProvider).status,
          ActiveTerminalSupervisorStatus.idle,
        );
      },
    );

    test(
      'does not repeat completed explicit cleanup during provider disposal',
      () async {
        final _FakeStreamingPort streaming = _FakeStreamingPort();
        final _FakeForegroundService service = _FakeForegroundService();
        final _FakeResumeRepository resumes = _FakeResumeRepository();
        final ProviderContainer container = _container(
          service: service,
          resumes: resumes,
          streaming: streaming,
        );
        final ActiveTerminalSupervisorController controller = container.read(
          activeTerminalSupervisorProvider.notifier,
        );

        await controller.openLive(_intent());
        await controller.exit(
          ActiveTerminalSupervisorExitReason.backToWorkspace,
        );
        container.dispose();
        await pumpEventQueue();

        expect(service.stopCalls, 1);
        expect(streaming.closeCalls, 1);
        expect(resumes.clearCalls, 1);
      },
    );

    test('coalesces duplicate task removal cleanup', () async {
      final _FakeStreamingPort streaming = _FakeStreamingPort();
      final _FakeForegroundService service = _FakeForegroundService();
      final _FakeResumeRepository resumes = _FakeResumeRepository();
      final ProviderContainer container = _container(
        service: service,
        resumes: resumes,
        streaming: streaming,
      );
      addTearDown(container.dispose);
      final ActiveTerminalSupervisorController controller = container.read(
        activeTerminalSupervisorProvider.notifier,
      );

      await controller.openLive(_intent());
      await Future.wait<void>(<Future<void>>[
        controller.handleTaskRemoved(),
        controller.handleTaskRemoved(),
      ]);

      expect(streaming.closeCalls, 1);
      expect(service.stopCalls, 1);
      expect(resumes.clearCalls, 1);
    });

    test(
      'invalidates an open queued behind cleanup when root access is revoked',
      () async {
        final Completer<void> delayedClose = Completer<void>();
        final _FakeStreamingPort streaming = _FakeStreamingPort(
          delayedClose: delayedClose.future,
        );
        final _FakeConnectionPort connections = _FakeConnectionPort();
        final ProviderContainer container = _container(
          streaming: streaming,
          connections: connections,
        );
        addTearDown(container.dispose);
        final ActiveTerminalSupervisorController controller = container.read(
          activeTerminalSupervisorProvider.notifier,
        );

        await controller.openLive(_intent());
        final Future<void> closing = controller.exit(
          ActiveTerminalSupervisorExitReason.backToWorkspace,
        );
        await pumpEventQueue();

        final Future<void> queuedOpen = controller.openLive(_intent());
        controller.setRootAccessAllowed(false);
        delayedClose.complete();
        await Future.wait<void>(<Future<void>>[closing, queuedOpen]);

        expect(streaming.openedIntents, hasLength(1));
        expect(connections.recoveryRequests, isEmpty);
        expect(
          container.read(activeTerminalSupervisorProvider).status,
          ActiveTerminalSupervisorStatus.idle,
        );

        controller.setRootAccessAllowed(true);
        await controller.openLive(_intent());

        expect(streaming.openedIntents, hasLength(2));
        expect(connections.recoveryRequests, isEmpty);
      },
    );

    test(
      'releases a delayed service start invalidated by a root lock',
      () async {
        final Completer<TerminalForegroundServiceCommandResult> delayedStart =
            Completer<TerminalForegroundServiceCommandResult>();
        final _FakeForegroundService service = _FakeForegroundService(
          delayedStart: delayedStart.future,
        );
        final _FakeStreamingPort streaming = _FakeStreamingPort();
        final _FakeConnectionPort connections = _FakeConnectionPort();
        final ProviderContainer container = _container(
          service: service,
          streaming: streaming,
          connections: connections,
        );
        addTearDown(container.dispose);
        final ActiveTerminalSupervisorController controller = container.read(
          activeTerminalSupervisorProvider.notifier,
        );

        final Future<void> opening = controller.openLive(_intent());
        await pumpEventQueue();

        expect(service.startCalls, 1);
        expect(streaming.openedIntents, isEmpty);

        await controller.handleLifecycle(AppLifecycleState.paused);
        controller.setRootAccessAllowed(false);
        delayedStart.complete(TerminalForegroundServiceCommandResult.succeeded);
        await opening;
        await pumpEventQueue();

        expect(service.stopCalls, 1);
        expect(streaming.openedIntents, isEmpty);
        expect(connections.recoveryRequests, isEmpty);

        controller.setRootAccessAllowed(false);
        await pumpEventQueue();

        expect(service.stopCalls, 1);

        controller.setRootAccessAllowed(true);
        await controller.openLive(_intent());

        expect(service.startCalls, 2);
        expect(service.stopCalls, 1);
        expect(streaming.openedIntents, hasLength(1));
        expect(connections.recoveryRequests, isEmpty);
      },
    );
  });
}

ActiveLiveTerminalIntent _intent() {
  return ActiveLiveTerminalIntent(
    profileReference: 'connection-opaque-42',
    sessionId: r'$1',
    paneId: '%2',
    focus: true,
    fitToViewport: true,
    grid: ActiveLiveTerminalGrid(columns: 100, rows: 30),
  );
}

ProviderContainer _container({
  _FakeForegroundService? service,
  _FakeResumeRepository? resumes,
  _FakeStreamingPort? streaming,
  _FakeConnectionPort? connections,
  ActiveTerminalSupervisorRetryPolicy? retryPolicy,
}) {
  return ProviderContainer(
    overrides: [
      activeTerminalForegroundServiceProvider.overrideWith((Ref ref) {
        return service ?? _FakeForegroundService();
      }),
      activeTerminalResumeRepositoryProvider.overrideWith((Ref ref) {
        return resumes ?? _FakeResumeRepository();
      }),
      activeTerminalStreamingPortProvider.overrideWith((Ref ref) {
        return streaming ?? _FakeStreamingPort();
      }),
      activeTerminalConnectionPortProvider.overrideWith((Ref ref) {
        return connections ?? _FakeConnectionPort();
      }),
      activeTerminalSupervisorRetryPolicyProvider.overrideWith((Ref ref) {
        return retryPolicy ?? const ActiveTerminalSupervisorRetryPolicy();
      }),
    ],
  );
}

final class _FakeForegroundService implements TerminalForegroundService {
  _FakeForegroundService({
    this.permission = TerminalForegroundServicePermissionStatus.granted,
    this.startResult = TerminalForegroundServiceCommandResult.succeeded,
    this.delayedStart,
    this.log,
  });

  final TerminalForegroundServicePermissionStatus permission;
  final TerminalForegroundServiceCommandResult startResult;
  final Future<TerminalForegroundServiceCommandResult>? delayedStart;
  final List<String>? log;
  final StreamController<TerminalForegroundServiceEvent> _eventController =
      StreamController<TerminalForegroundServiceEvent>.broadcast();
  int startCalls = 0;
  int stopCalls = 0;
  bool isRunning = false;

  @override
  Stream<TerminalForegroundServiceEvent> get events => _eventController.stream;

  @override
  Future<TerminalForegroundServicePermissionStatus> permissionStatus() async {
    log?.add('permission');
    return permission;
  }

  @override
  Future<TerminalForegroundServicePermissionStatus>
  requestNotificationPermission() async => permission;

  @override
  Future<TerminalForegroundServiceCommandResult> start() async {
    startCalls += 1;
    log?.add('service.start');
    final TerminalForegroundServiceCommandResult result =
        await (delayedStart ??
            Future<TerminalForegroundServiceCommandResult>.value(startResult));
    isRunning = result == TerminalForegroundServiceCommandResult.succeeded;
    return result;
  }

  @override
  Future<TerminalForegroundServiceCommandResult> stop() async {
    stopCalls += 1;
    log?.add('service.stop');
    isRunning = false;
    return TerminalForegroundServiceCommandResult.succeeded;
  }
}

final class _FakeResumeRepository implements TerminalResumeRepository {
  _FakeResumeRepository({
    this.delayedSave,
    this.synchronousSaveError,
    this.log,
  });

  final Future<void>? delayedSave;
  final Object? synchronousSaveError;
  final List<String>? log;
  TerminalResumeDescriptor? lastSaved;
  int clearCalls = 0;

  @override
  Future<void> clear() async {
    clearCalls += 1;
    lastSaved = null;
    log?.add('resume.clear');
  }

  @override
  Future<TerminalResumeDescriptor?> load() async => lastSaved;

  @override
  Future<void> save(TerminalResumeDescriptor descriptor) {
    final Object? error = synchronousSaveError;
    if (error != null) {
      throw error;
    }
    return _saveAfterDelay(descriptor);
  }

  Future<void> _saveAfterDelay(TerminalResumeDescriptor descriptor) async {
    await (delayedSave ?? Future<void>.value());
    lastSaved = descriptor;
    log?.add('resume.save');
  }
}

final class _SensitiveSaveFailure implements Exception {
  const _SensitiveSaveFailure(this.marker);

  final String marker;

  @override
  String toString() => marker;
}

final class _FakeStreamingPort implements ActiveLiveTerminalStreamingPort {
  _FakeStreamingPort({
    List<ActiveLiveTerminalStreamOpenResult>? results,
    List<Future<ActiveLiveTerminalStreamOpenResult>>? delayedResults,
    this.delayedClose,
    this.log,
  }) : _results = results ?? <ActiveLiveTerminalStreamOpenResult>[],
       _delayedResults =
           delayedResults ?? <Future<ActiveLiveTerminalStreamOpenResult>>[];

  final List<ActiveLiveTerminalStreamOpenResult> _results;
  final List<Future<ActiveLiveTerminalStreamOpenResult>> _delayedResults;
  final Future<void>? delayedClose;
  final List<String>? log;
  final StreamController<ActiveLiveTerminalStreamEvent> _eventController =
      StreamController<ActiveLiveTerminalStreamEvent>.broadcast();
  final List<ActiveLiveTerminalIntent> openedIntents =
      <ActiveLiveTerminalIntent>[];
  final List<({AppLifecycleState state, bool keepAlive})> lifecycleRequests =
      <({AppLifecycleState state, bool keepAlive})>[];
  int closeCalls = 0;

  @override
  Stream<ActiveLiveTerminalStreamEvent> get events => _eventController.stream;

  @override
  Future<void> close() async {
    closeCalls += 1;
    log?.add('pty.close');
    await (delayedClose ?? Future<void>.value());
  }

  void emit(ActiveLiveTerminalStreamEvent event) {
    _eventController.add(event);
  }

  @override
  void handleLifecycle(AppLifecycleState state, {required bool keepAlive}) {
    lifecycleRequests.add((state: state, keepAlive: keepAlive));
  }

  @override
  Future<ActiveLiveTerminalStreamOpenResult> open(
    ActiveLiveTerminalIntent intent,
  ) {
    openedIntents.add(intent);
    log?.add('pty.open');
    if (_delayedResults.isNotEmpty) {
      return _delayedResults.removeAt(0);
    }
    if (_results.isNotEmpty) {
      return Future<ActiveLiveTerminalStreamOpenResult>.value(
        _results.removeAt(0),
      );
    }
    return Future<ActiveLiveTerminalStreamOpenResult>.value(
      ActiveLiveTerminalStreamOpenResult.opened,
    );
  }
}

final class _FakeConnectionPort implements ActiveLiveTerminalConnectionPort {
  _FakeConnectionPort({
    this.recovery = ActiveLiveTerminalConnectionRecoveryResult.recovered,
    this.log,
  });

  final ActiveLiveTerminalConnectionRecoveryResult recovery;
  final List<String>? log;
  final List<String> recoveryRequests = <String>[];

  @override
  Future<ActiveLiveTerminalConnectionRecoveryResult> recover(
    String profileReference,
  ) async {
    recoveryRequests.add(profileReference);
    log?.add('ssh.recover');
    return recovery;
  }
}
