import 'dart:async';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/ssh/dartssh2_interactive_client.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';

void main() {
  group('DartSsh2InteractiveClient', () {
    test('openShell surfaces stdout bytes and forwards writes', () async {
      final _FakeSshSession fake = _FakeSshSession();
      final DartSsh2InteractiveClient client =
          DartSsh2InteractiveClient.forTest(
        openShellRaw: (SshPtyConfig pty) async => fake,
        openCommandRaw: (String command, SshPtyConfig pty) async => fake,
      );

      final SshShellSession session = await client.openShell();
      final Future<List<Uint8List>> collected = session.output.toList();

      final Uint8List emitted = Uint8List.fromList(<int>[104, 105]);
      fake.stdoutController.add(emitted);
      await fake.stdoutController.close();

      expect(await collected, <Uint8List>[emitted]);

      final Uint8List payload = Uint8List.fromList(<int>[1, 2, 3]);
      session.write(payload);
      expect(fake.writes, <Uint8List>[payload]);
    });

    test('openCommand wraps the raw command session', () async {
      final _FakeSshSession fake = _FakeSshSession();
      String? observedCommand;
      final DartSsh2InteractiveClient client =
          DartSsh2InteractiveClient.forTest(
        openShellRaw: (SshPtyConfig pty) async => fake,
        openCommandRaw: (String command, SshPtyConfig pty) async {
          observedCommand = command;
          return fake;
        },
      );

      final SshShellSession session = await client.openCommand('tmux attach');

      expect(observedCommand, 'tmux attach');
      final Uint8List payload = Uint8List.fromList(<int>[7]);
      session.write(payload);
      expect(fake.writes, <Uint8List>[payload]);
    });

    test('resize forwards cols and rows to resizeTerminal', () async {
      final _FakeSshSession fake = _FakeSshSession();
      final DartSsh2InteractiveClient client =
          DartSsh2InteractiveClient.forTest(
        openShellRaw: (SshPtyConfig pty) async => fake,
        openCommandRaw: (String command, SshPtyConfig pty) async => fake,
      );

      final SshShellSession session = await client.openShell();
      session.resize(100, 40);

      expect(fake.resizeCalls, <List<int>>[
        <int>[100, 40, 0, 0],
      ]);
    });

    test('resize failure is re-thrown as sanitized resizeFailed', () async {
      final _FakeSshSession fake = _FakeSshSession()..failResize = true;
      final DartSsh2InteractiveClient client =
          DartSsh2InteractiveClient.forTest(
        openShellRaw: (SshPtyConfig pty) async => fake,
        openCommandRaw: (String command, SshPtyConfig pty) async => fake,
      );

      final SshShellSession session = await client.openShell();

      expect(
        () => session.resize(80, 24),
        throwsA(
          isA<SshInteractiveException>().having(
            (SshInteractiveException e) => e.kind,
            'kind',
            SshInteractiveFailureKind.resizeFailed,
          ),
        ),
      );
    });

    test('openShell wraps an opener failure as ptyOpenFailed without '
        'leaking host details', () async {
      const String secretHost = 'secret.example';
      final DartSsh2InteractiveClient client =
          DartSsh2InteractiveClient.forTest(
        openShellRaw: (SshPtyConfig pty) async =>
            throw StateError('connect to $secretHost failed'),
        openCommandRaw: (String command, SshPtyConfig pty) async =>
            throw StateError('unused'),
      );

      await expectLater(
        client.openShell(),
        throwsA(
          isA<SshInteractiveException>().having(
            (SshInteractiveException e) => e.kind,
            'kind',
            SshInteractiveFailureKind.ptyOpenFailed,
          ),
        ),
      );

      try {
        await client.openShell();
        fail('expected SshInteractiveException');
      } on SshInteractiveException catch (error) {
        expect(error.toString(), isNot(contains(secretHost)));
        expect(error.toString(), 'SshInteractiveException(ptyOpenFailed)');
      }
    });

    test('openShell maps a channel-request rejection to ptyRejected', () async {
      final DartSsh2InteractiveClient client =
          DartSsh2InteractiveClient.forTest(
        openShellRaw: (SshPtyConfig pty) async =>
            throw SSHChannelRequestError('Failed to start pty'),
        openCommandRaw: (String command, SshPtyConfig pty) async =>
            throw SSHChannelRequestError('unused'),
      );

      await expectLater(
        client.openShell(),
        throwsA(
          isA<SshInteractiveException>().having(
            (SshInteractiveException e) => e.kind,
            'kind',
            SshInteractiveFailureKind.ptyRejected,
          ),
        ),
      );
    });

    test('close sends TERM before gracefully closing a command PTY', () async {
      final _FakeSshSession fake = _FakeSshSession();
      final DartSsh2InteractiveClient client =
          DartSsh2InteractiveClient.forTest(
        openShellRaw: (SshPtyConfig pty) async => fake,
        openCommandRaw: (String command, SshPtyConfig pty) async => fake,
      );

      final SshShellSession session = await client.openCommand('tmux attach');
      await session.close();

      expect(fake.lifecycleCalls, <String>['term', 'close']);
      expect(fake.signals, <SSHSignal>[SSHSignal.TERM]);
      expect(fake.closeCalls, 1);
    });

    test('close still closes the PTY when TERM dispatch fails', () async {
      final _FakeSshSession fake = _FakeSshSession()..failTerm = true;
      final DartSsh2InteractiveClient client =
          DartSsh2InteractiveClient.forTest(
        openShellRaw: (SshPtyConfig pty) async => fake,
        openCommandRaw: (String command, SshPtyConfig pty) async => fake,
      );

      final SshShellSession session = await client.openShell();
      await session.close();

      expect(fake.lifecycleCalls, <String>['term', 'close']);
      expect(fake.closeCalls, 1);
    });

    test('repeated close sends TERM and closes the PTY only once', () async {
      final _FakeSshSession fake = _FakeSshSession();
      final DartSsh2InteractiveClient client =
          DartSsh2InteractiveClient.forTest(
        openShellRaw: (SshPtyConfig pty) async => fake,
        openCommandRaw: (String command, SshPtyConfig pty) async => fake,
      );

      final SshShellSession session = await client.openShell();
      await session.close();
      await session.close();

      expect(fake.closed, isTrue);
      expect(fake.lifecycleCalls, <String>['term', 'close']);
      expect(fake.signals, <SSHSignal>[SSHSignal.TERM]);
      expect(fake.closeCalls, 1);
      expect(
        () => session.write(Uint8List.fromList(<int>[9])),
        throwsA(
          isA<SshInteractiveException>().having(
            (SshInteractiveException e) => e.kind,
            'kind',
            SshInteractiveFailureKind.writeFailed,
          ),
        ),
      );
    });

    test('write failure is re-thrown as sanitized writeFailed without '
        'leaking the raw payload or transport detail', () async {
      final _FakeSshSession fake = _FakeSshSession()..failWrite = true;
      final DartSsh2InteractiveClient client =
          DartSsh2InteractiveClient.forTest(
        openShellRaw: (SshPtyConfig pty) async => fake,
        openCommandRaw: (String command, SshPtyConfig pty) async => fake,
      );

      final SshShellSession session = await client.openShell();

      try {
        session.write(Uint8List.fromList(<int>[42, 43, 44]));
        fail('expected SshInteractiveException');
      } on SshInteractiveException catch (error) {
        expect(error.kind, SshInteractiveFailureKind.writeFailed);
        // The sanitized surface must not echo the raw transport message or
        // the bytes that were being written.
        expect(error.toString(), 'SshInteractiveException(writeFailed)');
        expect(error.toString(), isNot(contains('raw transport')));
        expect(error.toString(), isNot(contains('bytes')));
        expect(error.toString(), isNot(contains('42')));
      }
    });

    test('done mirrors the underlying session completion', () async {
      final _FakeSshSession fake = _FakeSshSession();
      final DartSsh2InteractiveClient client =
          DartSsh2InteractiveClient.forTest(
        openShellRaw: (SshPtyConfig pty) async => fake,
        openCommandRaw: (String command, SshPtyConfig pty) async => fake,
      );

      final SshShellSession session = await client.openShell();
      var completed = false;
      unawaited(session.done.then((_) => completed = true));

      expect(completed, isFalse);
      fake.doneCompleter.complete();
      await session.done;

      expect(completed, isTrue);
    });
  });
}

// Hand-rolled stand-in for dartssh2's concrete SSHSession. It implements the
// full public surface so it can be substituted through the raw openers, while
// recording writes and resizes so the adapter can be observed.
final class _FakeSshSession implements SSHSession {
  final StreamController<Uint8List> stdoutController =
      StreamController<Uint8List>();
  final StreamController<Uint8List> stderrController =
      StreamController<Uint8List>();
  final StreamController<Uint8List> stdinController =
      StreamController<Uint8List>();
  final Completer<void> doneCompleter = Completer<void>();
  final List<Uint8List> writes = <Uint8List>[];
  final List<List<int>> resizeCalls = <List<int>>[];
  final List<SSHSignal> signals = <SSHSignal>[];
  final List<String> lifecycleCalls = <String>[];
  bool closed = false;
  bool failResize = false;
  bool failWrite = false;
  bool failTerm = false;
  int closeCalls = 0;

  @override
  StreamSink<Uint8List> get stdin => stdinController.sink;

  @override
  Stream<Uint8List> get stdout => stdoutController.stream;

  @override
  Stream<Uint8List> get stderr => stderrController.stream;

  @override
  int? get exitCode => null;

  @override
  SSHSessionExitSignal? get exitSignal => null;

  @override
  Future<void> get done => doneCompleter.future;

  @override
  void write(Uint8List data) {
    if (failWrite) {
      // Raw, unsanitized failure: the wrapper is expected to catch this and
      // surface a kind-only SshInteractiveException instead of leaking it.
      throw Exception('raw transport write failure for ${data.length} bytes');
    }
    writes.add(data);
    stdinController.add(data);
  }

  @override
  void resizeTerminal(
    int width,
    int height, [
    int pixelWidth = 0,
    int pixelHeight = 0,
  ]) {
    if (failResize) {
      throw ArgumentError.value(width, 'width', 'rejected by fake');
    }
    resizeCalls.add(<int>[width, height, pixelWidth, pixelHeight]);
  }

  @override
  void close() {
    lifecycleCalls.add('close');
    closeCalls += 1;
    closed = true;
  }

  @override
  void kill(SSHSignal signal) {
    signals.add(signal);
    if (signal == SSHSignal.TERM) {
      lifecycleCalls.add('term');
      if (failTerm) {
        throw StateError('raw transport TERM failure');
      }
    }
  }
}
