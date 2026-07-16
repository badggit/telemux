import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/providers/capture_viewport_provider.dart';

void main() {
  group('CaptureViewportController', () {
    test('acquires once, resizes the active lease, and releases it', () async {
      final _FakeCaptureViewportLease lease = _FakeCaptureViewportLease();
      final _FakeCaptureViewportLeaseService service =
          _FakeCaptureViewportLeaseService(<CaptureViewportLease>[lease]);
      final ProviderContainer container = _container(service);
      addTearDown(container.dispose);
      final CaptureViewportController controller = container.read(
        captureViewportProvider.notifier,
      );
      const CaptureViewportTarget target = CaptureViewportTarget(
        sessionId: r'$0',
        paneId: '%1',
      );

      expect(await controller.acquire(target, 80, 24), isTrue);
      expect(await controller.acquire(target, 80, 24), isFalse);
      controller.updateViewport(92, 31);

      expect(service.acquireTargets, <CaptureViewportTarget>[target]);
      expect(lease.resizeCalls, <({int cols, int rows})>[(cols: 92, rows: 31)]);
      expect(container.read(captureViewportProvider).hasActiveLease, isTrue);

      await controller.release();

      expect(lease.releaseCalls, 1);
      expect(
        container.read(captureViewportProvider).status,
        CaptureViewportStatus.idle,
      );
    });

    test('drops invalid grids without opening a remote lease', () async {
      final _FakeCaptureViewportLeaseService service =
          _FakeCaptureViewportLeaseService(const <CaptureViewportLease>[]);
      final ProviderContainer container = _container(service);
      addTearDown(container.dispose);
      final CaptureViewportController controller = container.read(
        captureViewportProvider.notifier,
      );
      const CaptureViewportTarget target = CaptureViewportTarget(
        sessionId: r'$0',
        paneId: '%1',
      );

      expect(await controller.acquire(target, 0, 24), isFalse);
      expect(await controller.acquire(target, 501, 24), isFalse);
      controller.updateViewport(0, 0);

      expect(service.acquireTargets, isEmpty);
      expect(
        container.read(captureViewportProvider).status,
        CaptureViewportStatus.idle,
      );
    });

    test('releases a stale acquisition instead of publishing it', () async {
      final Completer<CaptureViewportLease> acquisition =
          Completer<CaptureViewportLease>();
      final _FakeCaptureViewportLeaseService service =
          _FakeCaptureViewportLeaseService(<CaptureViewportLease>[])
            ..nextAcquisition = acquisition;
      final ProviderContainer container = _container(service);
      addTearDown(container.dispose);
      final CaptureViewportController controller = container.read(
        captureViewportProvider.notifier,
      );
      const CaptureViewportTarget target = CaptureViewportTarget(
        sessionId: r'$0',
        paneId: '%1',
      );
      final _FakeCaptureViewportLease staleLease = _FakeCaptureViewportLease();

      final Future<bool> opening = controller.acquire(target, 80, 24);
      await pumpEventQueue();
      final Future<void> release = controller.release();
      acquisition.complete(staleLease);
      await release;

      expect(await opening, isFalse);
      expect(staleLease.releaseCalls, 1);
      expect(
        container.read(captureViewportProvider).status,
        CaptureViewportStatus.idle,
      );
    });

    test(
      'waits for stale acquisition cleanup before opening a replacement',
      () async {
        final Completer<CaptureViewportLease> firstAcquisition =
            Completer<CaptureViewportLease>();
        final _FakeCaptureViewportLease firstLease =
            _FakeCaptureViewportLease(releaseCompleter: Completer<void>());
        final _FakeCaptureViewportLease secondLease =
            _FakeCaptureViewportLease();
        final _FakeCaptureViewportLeaseService service =
            _FakeCaptureViewportLeaseService(<CaptureViewportLease>[
              secondLease,
            ])
              ..nextAcquisition = firstAcquisition;
        final ProviderContainer container = _container(service);
        addTearDown(container.dispose);
        final CaptureViewportController controller = container.read(
          captureViewportProvider.notifier,
        );
        const CaptureViewportTarget firstTarget = CaptureViewportTarget(
          sessionId: r'$0',
          paneId: '%1',
        );
        const CaptureViewportTarget secondTarget = CaptureViewportTarget(
          sessionId: r'$0',
          paneId: '%2',
        );

        final Future<bool> firstOpen = controller.acquire(firstTarget, 80, 24);
        await pumpEventQueue();
        final Future<void> release = controller.release();
        final Future<bool> secondOpen = controller.acquire(
          secondTarget,
          80,
          24,
        );

        expect(service.acquireTargets, <CaptureViewportTarget>[firstTarget]);

        firstAcquisition.complete(firstLease);
        await pumpEventQueue();

        expect(firstLease.releaseCalls, 1);
        expect(service.acquireTargets, <CaptureViewportTarget>[firstTarget]);

        firstLease.completeRelease();
        await release;

        expect(await firstOpen, isFalse);
        expect(await secondOpen, isTrue);
        expect(service.acquireTargets, <CaptureViewportTarget>[
          firstTarget,
          secondTarget,
        ]);
      },
    );

    test('drops a stale acquisition failure before opening a replacement',
        () async {
      final Completer<CaptureViewportLease> firstAcquisition =
          Completer<CaptureViewportLease>();
      final _FakeCaptureViewportLease secondLease =
          _FakeCaptureViewportLease();
      final _FakeCaptureViewportLeaseService service =
          _FakeCaptureViewportLeaseService(<CaptureViewportLease>[secondLease])
            ..nextAcquisition = firstAcquisition;
      final ProviderContainer container = _container(service);
      addTearDown(container.dispose);
      final CaptureViewportController controller = container.read(
        captureViewportProvider.notifier,
      );
      const CaptureViewportTarget firstTarget = CaptureViewportTarget(
        sessionId: r'$0',
        paneId: '%1',
      );
      const CaptureViewportTarget secondTarget = CaptureViewportTarget(
        sessionId: r'$0',
        paneId: '%2',
      );

      final Future<bool> firstOpen = controller.acquire(firstTarget, 80, 24);
      await pumpEventQueue();
      final Future<void> release = controller.release();
      final Future<bool> secondOpen = controller.acquire(secondTarget, 80, 24);

      firstAcquisition.completeError(const CaptureViewportException());
      await release;

      expect(await firstOpen, isFalse);
      expect(await secondOpen, isTrue);
      expect(service.acquireTargets, <CaptureViewportTarget>[
        firstTarget,
        secondTarget,
      ]);
      expect(container.read(captureViewportProvider).status,
          CaptureViewportStatus.active);
    });

    test('does not acquire a replacement after old cleanup fails', () async {
      final _FakeCaptureViewportLease first = _FakeCaptureViewportLease(
        releaseError: const CaptureViewportException(),
      );
      final _FakeCaptureViewportLease second = _FakeCaptureViewportLease();
      final _FakeCaptureViewportLeaseService service =
          _FakeCaptureViewportLeaseService(<CaptureViewportLease>[
            first,
            second,
          ]);
      final ProviderContainer container = _container(service);
      addTearDown(container.dispose);
      final CaptureViewportController controller = container.read(
        captureViewportProvider.notifier,
      );
      const CaptureViewportTarget firstTarget = CaptureViewportTarget(
        sessionId: r'$0',
        paneId: '%1',
      );
      const CaptureViewportTarget secondTarget = CaptureViewportTarget(
        sessionId: r'$0',
        paneId: '%2',
      );

      expect(await controller.acquire(firstTarget, 80, 24), isTrue);
      expect(await controller.acquire(secondTarget, 80, 24), isFalse);

      expect(service.acquireTargets, <CaptureViewportTarget>[firstTarget]);
      expect(
        container.read(captureViewportProvider).status,
        CaptureViewportStatus.failure,
      );
    });
  });
}

ProviderContainer _container(CaptureViewportLeaseService service) {
  return ProviderContainer(
    overrides: [captureViewportLeaseServiceProvider.overrideWithValue(service)],
  );
}

final class _FakeCaptureViewportLeaseService
    implements CaptureViewportLeaseService {
  _FakeCaptureViewportLeaseService(List<CaptureViewportLease> leases)
    : _leases = List<CaptureViewportLease>.of(leases);

  final List<CaptureViewportLease> _leases;
  final List<CaptureViewportTarget> acquireTargets = <CaptureViewportTarget>[];
  Completer<CaptureViewportLease>? nextAcquisition;

  @override
  Future<CaptureViewportLease> acquire(
    CaptureViewportTarget target,
    int cols,
    int rows,
  ) {
    acquireTargets.add(target);
    final Completer<CaptureViewportLease>? pending = nextAcquisition;
    if (pending != null) {
      nextAcquisition = null;
      return pending.future;
    }
    if (_leases.isEmpty) {
      return Future<CaptureViewportLease>.error(
        const CaptureViewportException(),
      );
    }
    return Future<CaptureViewportLease>.value(_leases.removeAt(0));
  }
}

final class _FakeCaptureViewportLease implements CaptureViewportLease {
  _FakeCaptureViewportLease({this.releaseError, this.releaseCompleter});

  final Object? releaseError;
  final Completer<void>? releaseCompleter;
  final List<({int cols, int rows})> resizeCalls = <({int cols, int rows})>[];
  int releaseCalls = 0;

  @override
  Future<void> release() async {
    releaseCalls += 1;
    final Object? error = releaseError;
    if (error != null) {
      throw error;
    }
    final Completer<void>? completer = releaseCompleter;
    if (completer != null) {
      await completer.future;
    }
  }

  @override
  void resize(int cols, int rows) {
    resizeCalls.add((cols: cols, rows: rows));
  }

  void completeRelease() {
    final Completer<void>? completer = releaseCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }
}
