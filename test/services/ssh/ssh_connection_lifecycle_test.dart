import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/security/host_key_trust_store.dart';
import 'package:telemux/services/security/ssh_target_resolver.dart';
import 'package:telemux/services/ssh/ssh_connection_lifecycle.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';

void main() {
  group('SshConnectionLifecycle', () {
    test(
      'connects to public IPv4 targets after host-key verification',
      () async {
        final _FakeBackend backend = _FakeBackend();
        final HostKeyTrustStore trustStore = HostKeyTrustStore()
          ..accept(
            host: '8.8.8.8',
            port: 22,
            keyType: _FakeBackend.keyType,
            fingerprint: _FakeBackend.fingerprint,
          );
        final SshConnectionLifecycle lifecycle = _lifecycle(
          backend: backend,
          trustStore: trustStore,
        );

        final SshConnectionSession session = await lifecycle.connect(
          _options(host: '8.8.8.8'),
        );

        expect(backend.connectedAddress?.address, '8.8.8.8');
        expect(backend.connectCount, 1);
        await session.close();
      },
    );

    test('resolves public hostnames before opening the SSH backend', () async {
      final _FakeBackend backend = _FakeBackend();
      final _FakeAddressResolver addressResolver = _FakeAddressResolver(
        addresses: <InternetAddress>[InternetAddress('203.0.113.10')],
      );
      final HostKeyTrustStore trustStore = HostKeyTrustStore()
        ..accept(
          host: 'example.com',
          port: 22,
          keyType: _FakeBackend.keyType,
          fingerprint: _FakeBackend.fingerprint,
        );
      final SshConnectionLifecycle lifecycle = _lifecycle(
        backend: backend,
        addressResolver: addressResolver,
        trustStore: trustStore,
      );

      final SshConnectionSession session = await lifecycle.connect(
        _options(host: 'Example.COM'),
      );

      expect(addressResolver.requestedHosts, <String>['example.com']);
      expect(backend.connectCount, 1);
      expect(backend.connectedAddress?.address, '203.0.113.10');
      await session.close();
    });

    test(
      'pins a trailing-dot hostname by its normalized host and port',
      () async {
        final _FakeBackend backend = _FakeBackend();
        final _FakeAddressResolver addressResolver = _FakeAddressResolver(
          addresses: <InternetAddress>[InternetAddress('203.0.113.20')],
        );
        final HostKeyTrustStore trustStore = HostKeyTrustStore()
          ..accept(
            host: 'shell.example.net',
            port: 2202,
            keyType: _FakeBackend.keyType,
            fingerprint: _FakeBackend.fingerprint,
          );
        final SshConnectionLifecycle lifecycle = _lifecycle(
          backend: backend,
          addressResolver: addressResolver,
          trustStore: trustStore,
        );

        final SshConnectionSession session = await lifecycle.connect(
          _options(host: 'SHELL.example.net.', port: 2202),
        );

        expect(addressResolver.requestedHosts, <String>['shell.example.net']);
        expect(backend.connectCount, 1);
        expect(backend.connectedAddress?.address, '203.0.113.20');
        expect(backend.connectedPort, 2202);
        expect(backend.connectedUsername, 'teleuser');
        expect(session.execClient, same(backend.connection.execClient));
        expect(backend.connection.closed, isFalse);
      },
    );

    test('falls back only after a socket connection error', () async {
      final _FakeBackend backend = _FakeBackend(
        connectFailures: <Object>[const SocketException('first socket failed')],
      );
      final _FakeAddressResolver addressResolver = _FakeAddressResolver(
        addresses: <InternetAddress>[
          InternetAddress('2001:db8::1'),
          InternetAddress('203.0.113.30'),
        ],
      );
      final HostKeyTrustStore trustStore = HostKeyTrustStore()
        ..accept(
          host: 'fallback.example',
          port: 22,
          keyType: _FakeBackend.keyType,
          fingerprint: _FakeBackend.fingerprint,
        );
      final SshConnectionLifecycle lifecycle = _lifecycle(
        backend: backend,
        addressResolver: addressResolver,
        trustStore: trustStore,
      );

      final SshConnectionSession session = await lifecycle.connect(
        _options(host: 'fallback.example'),
      );

      expect(
        backend.attemptedAddresses.map((InternetAddress address) {
          return address.address;
        }),
        <String>['2001:db8::1', '203.0.113.30'],
      );
      await session.close();
    });

    test(
      'rejects a target result issued for another host before backend use',
      () async {
        final _FakeAddressResolver addressResolver = _FakeAddressResolver(
          addresses: <InternetAddress>[InternetAddress('203.0.113.31')],
        );
        final SshTargetResolver targetResolver = SshTargetResolver(
          addressResolver: addressResolver,
        );
        final SshTargetResolutionResult otherTarget = await targetResolver
            .resolve('other.example');
        final _FakeBackend backend = _FakeBackend();
        final SshConnectionLifecycle lifecycle = SshConnectionLifecycle(
          targetResolver: targetResolver,
          hostKeyTrustStore: HostKeyTrustStore(),
          backend: backend,
        );

        final SshConnectionException error = await _captureConnectionFailure(
          lifecycle.connect(
            _options(host: 'expected.example'),
            target: otherTarget,
          ),
        );

        expect(error.kind, SshConnectionFailureKind.targetRejected);
        expect(backend.connectCount, 0);
      },
    );

    test(
      'does not fall back after an eager host-key approval request',
      () async {
        final _FakeBackend backend = _FakeBackend(
          eagerVerificationFailure: const SocketException('socket failed'),
        );
        final SshConnectionLifecycle lifecycle = _lifecycle(
          backend: backend,
          addressResolver: _FakeAddressResolver(
            addresses: <InternetAddress>[
              InternetAddress('203.0.113.32'),
              InternetAddress('203.0.113.33'),
            ],
          ),
        );

        final SshConnectionException error = await _captureConnectionFailure(
          lifecycle.connect(_options(host: 'approval.example')),
        );

        expect(error.kind, SshConnectionFailureKind.hostKeyNeedsApproval);
        expect(backend.connectCount, 1);
      },
    );

    test('does not fall back after an eager host-key rejection', () async {
      final _FakeBackend backend = _FakeBackend(
        eagerVerificationFailure: const SocketException('socket failed'),
      );
      final HostKeyTrustStore trustStore = HostKeyTrustStore()
        ..accept(
          host: 'rejected.example',
          port: 22,
          keyType: _FakeBackend.keyType,
          fingerprint: 'SHA256:previous',
        );
      final SshConnectionLifecycle lifecycle = _lifecycle(
        backend: backend,
        addressResolver: _FakeAddressResolver(
          addresses: <InternetAddress>[
            InternetAddress('203.0.113.34'),
            InternetAddress('203.0.113.35'),
          ],
        ),
        trustStore: trustStore,
      );

      final SshConnectionException error = await _captureConnectionFailure(
        lifecycle.connect(_options(host: 'rejected.example')),
      );

      expect(error.kind, SshConnectionFailureKind.hostKeyRejected);
      expect(backend.connectCount, 1);
    });

    test('does not fall back after an eager accepted host key', () async {
      final _FakeBackend backend = _FakeBackend(
        eagerVerificationFailure: const SocketException('socket failed'),
      );
      final HostKeyTrustStore trustStore = HostKeyTrustStore()
        ..accept(
          host: 'accepted.example',
          port: 22,
          keyType: _FakeBackend.keyType,
          fingerprint: _FakeBackend.fingerprint,
        );
      final SshConnectionLifecycle lifecycle = _lifecycle(
        backend: backend,
        addressResolver: _FakeAddressResolver(
          addresses: <InternetAddress>[
            InternetAddress('203.0.113.36'),
            InternetAddress('203.0.113.37'),
          ],
        ),
        trustStore: trustStore,
      );

      final SshConnectionException error = await _captureConnectionFailure(
        lifecycle.connect(_options(host: 'accepted.example')),
      );

      expect(error.kind, SshConnectionFailureKind.connectFailed);
      expect(backend.connectCount, 1);
    });

    test('does not fall back after a non-socket backend failure', () async {
      final _FakeBackend backend = _FakeBackend(
        connectFailure: StateError('socket leaked swordfish'),
      );
      final SshConnectionLifecycle lifecycle = _lifecycle(
        backend: backend,
        addressResolver: _FakeAddressResolver(
          addresses: <InternetAddress>[
            InternetAddress('203.0.113.38'),
            InternetAddress('203.0.113.39'),
          ],
        ),
      );

      final SshConnectionException error = await _captureConnectionFailure(
        lifecycle.connect(_options(host: 'failure.example')),
      );

      expect(error.kind, SshConnectionFailureKind.connectFailed);
      expect(backend.connectCount, 1);
      _expectSafeException(error);
    });

    test('does not fall back after an authentication timeout', () async {
      final _FakeBackend backend = _FakeBackend(neverAuthenticate: true);
      final HostKeyTrustStore trustStore = HostKeyTrustStore()
        ..accept(
          host: 'timeout.example',
          port: 22,
          keyType: _FakeBackend.keyType,
          fingerprint: _FakeBackend.fingerprint,
        );
      final SshConnectionLifecycle lifecycle = _lifecycle(
        backend: backend,
        addressResolver: _FakeAddressResolver(
          addresses: <InternetAddress>[
            InternetAddress('203.0.113.38'),
            InternetAddress('203.0.113.39'),
          ],
        ),
        trustStore: trustStore,
      );

      final SshConnectionException error = await _captureConnectionFailure(
        lifecycle.connect(
          _options(
            host: 'timeout.example',
            authenticationTimeout: const Duration(milliseconds: 1),
          ),
        ),
      );

      expect(error.kind, SshConnectionFailureKind.authenticationTimeout);
      expect(backend.connectCount, 1);
    });

    test('does not fall back after a host-key rejection', () async {
      final _FakeBackend backend = _FakeBackend();
      final _FakeAddressResolver addressResolver = _FakeAddressResolver(
        addresses: <InternetAddress>[
          InternetAddress('203.0.113.40'),
          InternetAddress('203.0.113.41'),
        ],
      );
      final SshConnectionLifecycle lifecycle = _lifecycle(
        backend: backend,
        addressResolver: addressResolver,
      );

      final SshConnectionException error = await _captureConnectionFailure(
        lifecycle.connect(_options(host: 'approval.example')),
      );

      expect(error.kind, SshConnectionFailureKind.hostKeyNeedsApproval);
      expect(backend.connectCount, 1);
    });

    test('does not fall back after an authentication failure', () async {
      final _FakeBackend backend = _FakeBackend(
        authenticationFailure: StateError('password leaked swordfish'),
      );
      final _FakeAddressResolver addressResolver = _FakeAddressResolver(
        addresses: <InternetAddress>[
          InternetAddress('203.0.113.50'),
          InternetAddress('203.0.113.51'),
        ],
      );
      final HostKeyTrustStore trustStore = HostKeyTrustStore()
        ..accept(
          host: 'auth.example',
          port: 22,
          keyType: _FakeBackend.keyType,
          fingerprint: _FakeBackend.fingerprint,
        );
      final SshConnectionLifecycle lifecycle = _lifecycle(
        backend: backend,
        addressResolver: addressResolver,
        trustStore: trustStore,
      );

      final SshConnectionException error = await _captureConnectionFailure(
        lifecycle.connect(_options(host: 'auth.example')),
      );

      expect(error.kind, SshConnectionFailureKind.authenticationFailed);
      expect(backend.connectCount, 1);
    });

    test(
      'returns host key approval requirement before authenticated use',
      () async {
        final _FakeBackend backend = _FakeBackend();
        final SshConnectionLifecycle lifecycle = _lifecycle(backend: backend);

        final SshConnectionException error = await _captureConnectionFailure(
          lifecycle.connect(_options(host: '192.168.1.20')),
        );

        expect(error.kind, SshConnectionFailureKind.hostKeyNeedsApproval);
        expect(error.hostKey?.keyType, _FakeBackend.keyType);
        expect(error.hostKey?.fingerprint, _FakeBackend.fingerprint);
        expect(backend.connectCount, 1);
        expect(backend.connection.closed, isTrue);
        _expectSafeException(error);
      },
    );

    test('rejects mismatched host keys before authenticated use', () async {
      final _FakeBackend backend = _FakeBackend();
      final HostKeyTrustStore trustStore = HostKeyTrustStore()
        ..accept(
          host: '192.168.1.20',
          port: 22,
          keyType: _FakeBackend.keyType,
          fingerprint: 'SHA256:previous',
        );
      final SshConnectionLifecycle lifecycle = _lifecycle(
        backend: backend,
        trustStore: trustStore,
      );

      final SshConnectionException error = await _captureConnectionFailure(
        lifecycle.connect(_options(host: '192.168.1.20')),
      );

      expect(error.kind, SshConnectionFailureKind.hostKeyRejected);
      expect(error.hostKey?.keyType, _FakeBackend.keyType);
      expect(error.hostKey?.fingerprint, _FakeBackend.fingerprint);
      expect(backend.connection.closed, isTrue);
      _expectSafeException(error);
    });

    test(
      'returns exec client only after accepted host key and authentication',
      () async {
        final _FakeBackend backend = _FakeBackend();
        final HostKeyTrustStore trustStore = HostKeyTrustStore()
          ..accept(
            host: '192.168.1.20',
            port: 22,
            keyType: _FakeBackend.keyType,
            fingerprint: _FakeBackend.fingerprint,
          );
        final SshConnectionLifecycle lifecycle = _lifecycle(
          backend: backend,
          trustStore: trustStore,
        );

        final SshConnectionSession session = await lifecycle.connect(
          _options(host: '192.168.1.20'),
        );

        expect(session.execClient, same(backend.connection.execClient));
        expect(backend.connection.authenticatedAwaited, isTrue);
        expect(backend.connection.closed, isFalse);

        await session.close();
        expect(backend.connection.closed, isTrue);
      },
    );

    test(
      'closes backend connection and sanitizes authentication failures',
      () async {
        final _FakeBackend backend = _FakeBackend(
          authenticationFailure: StateError('password leaked swordfish'),
        );
        final HostKeyTrustStore trustStore = HostKeyTrustStore()
          ..accept(
            host: '192.168.1.20',
            port: 22,
            keyType: _FakeBackend.keyType,
            fingerprint: _FakeBackend.fingerprint,
          );
        final SshConnectionLifecycle lifecycle = _lifecycle(
          backend: backend,
          trustStore: trustStore,
        );

        final SshConnectionException error = await _captureConnectionFailure(
          lifecycle.connect(_options(host: '192.168.1.20')),
        );

        expect(error.kind, SshConnectionFailureKind.authenticationFailed);
        expect(backend.connection.closed, isTrue);
        _expectSafeException(error);
      },
    );

    test('closes backend connection on authentication timeout', () async {
      final _FakeBackend backend = _FakeBackend(neverAuthenticate: true);
      final HostKeyTrustStore trustStore = HostKeyTrustStore()
        ..accept(
          host: '192.168.1.20',
          port: 22,
          keyType: _FakeBackend.keyType,
          fingerprint: _FakeBackend.fingerprint,
        );
      final SshConnectionLifecycle lifecycle = _lifecycle(
        backend: backend,
        trustStore: trustStore,
      );

      final SshConnectionException error = await _captureConnectionFailure(
        lifecycle.connect(
          _options(
            host: '192.168.1.20',
            authenticationTimeout: const Duration(milliseconds: 1),
          ),
        ),
      );

      expect(error.kind, SshConnectionFailureKind.authenticationTimeout);
      expect(backend.connection.closed, isTrue);
      _expectSafeException(error);
    });

    test('sanitizes backend connect failures', () async {
      final _FakeBackend backend = _FakeBackend(
        connectFailure: StateError('socket leaked swordfish'),
      );
      final SshConnectionLifecycle lifecycle = _lifecycle(backend: backend);

      final SshConnectionException error = await _captureConnectionFailure(
        lifecycle.connect(_options(host: '192.168.1.20')),
      );

      expect(error.kind, SshConnectionFailureKind.connectFailed);
      expect(backend.connectCount, 1);
      _expectSafeException(error);
    });

    test('classifies a refused socket connect as connectionRefused', () async {
      final _FakeBackend backend = _FakeBackend(
        connectFailure: const SocketException(
          'connect failed',
          osError: OSError('Connection refused', 111),
        ),
      );
      final SshConnectionLifecycle lifecycle = _lifecycle(backend: backend);

      final SshConnectionException error = await _captureConnectionFailure(
        lifecycle.connect(_options(host: '192.168.1.20')),
      );

      expect(error.kind, SshConnectionFailureKind.connectionRefused);
      expect(backend.connectCount, 1);
      _expectSafeException(error);
    });

    test(
      'classifies an unreachable-host socket connect as connectionUnreachable',
      () async {
        final _FakeBackend backend = _FakeBackend(
          connectFailure: const SocketException(
            'connect failed',
            osError: OSError('No route to host', 113),
          ),
        );
        final SshConnectionLifecycle lifecycle = _lifecycle(backend: backend);

        final SshConnectionException error = await _captureConnectionFailure(
          lifecycle.connect(_options(host: '192.168.1.20')),
        );

        expect(error.kind, SshConnectionFailureKind.connectionUnreachable);
        expect(backend.connectCount, 1);
        _expectSafeException(error);
      },
    );

    test(
      'classifies a socket connect without an OS error as connectionUnreachable',
      () async {
        final _FakeBackend backend = _FakeBackend(
          connectFailure: const SocketException('connect timed out'),
        );
        final SshConnectionLifecycle lifecycle = _lifecycle(backend: backend);

        final SshConnectionException error = await _captureConnectionFailure(
          lifecycle.connect(_options(host: '192.168.1.20')),
        );

        expect(error.kind, SshConnectionFailureKind.connectionUnreachable);
        expect(backend.connectCount, 1);
        _expectSafeException(error);
      },
    );

    test('classifies a connect-stage timeout as connectionTimedOut', () async {
      final _FakeBackend backend = _FakeBackend(
        connectFailure: TimeoutException('connect deadline'),
      );
      final SshConnectionLifecycle lifecycle = _lifecycle(backend: backend);

      final SshConnectionException error = await _captureConnectionFailure(
        lifecycle.connect(_options(host: '192.168.1.20')),
      );

      expect(error.kind, SshConnectionFailureKind.connectionTimedOut);
      expect(backend.connectCount, 1);
      _expectSafeException(error);
    });

    test('classifies a non-SSH server handshake as protocolMismatch', () async {
      final _FakeBackend backend = _FakeBackend(
        authenticationFailure: SSHHandshakeError('not an ssh banner'),
      );
      final HostKeyTrustStore trustStore = HostKeyTrustStore()
        ..accept(
          host: '192.168.1.20',
          port: 22,
          keyType: _FakeBackend.keyType,
          fingerprint: _FakeBackend.fingerprint,
        );
      final SshConnectionLifecycle lifecycle = _lifecycle(
        backend: backend,
        trustStore: trustStore,
      );

      final SshConnectionException error = await _captureConnectionFailure(
        lifecycle.connect(_options(host: '192.168.1.20')),
      );

      expect(error.kind, SshConnectionFailureKind.protocolMismatch);
      expect(backend.connection.closed, isTrue);
      _expectSafeException(error);
    });

    test('rejects URI targets before opening a socket', () async {
      final _FakeBackend backend = _FakeBackend();
      final SshConnectionLifecycle lifecycle = _lifecycle(backend: backend);

      final SshConnectionException error = await _captureConnectionFailure(
        lifecycle.connect(_options(host: 'ssh://shell.example')),
      );

      expect(error.kind, SshConnectionFailureKind.targetRejected);
      expect(error.targetReason, SshTargetResolutionReason.uri);
      expect(backend.connectCount, 0);
      _expectSafeException(error);
    });

    test('rejects invalid port before resolving targets', () async {
      final _FakeBackend backend = _FakeBackend();
      final _FakeAddressResolver addressResolver = _FakeAddressResolver(
        addresses: const <InternetAddress>[],
      );
      final SshConnectionLifecycle lifecycle = _lifecycle(
        backend: backend,
        addressResolver: addressResolver,
      );

      final SshConnectionException error = await _captureConnectionFailure(
        lifecycle.connect(_options(host: '192.168.1.20', port: 0)),
      );

      expect(error.kind, SshConnectionFailureKind.invalidOptions);
      expect(addressResolver.requestedHosts, isEmpty);
      expect(backend.connectCount, 0);
      _expectSafeException(error);
    });

    test('rejects invalid timeouts before resolving targets', () async {
      final _FakeBackend backend = _FakeBackend();
      final _FakeAddressResolver addressResolver = _FakeAddressResolver(
        addresses: const <InternetAddress>[],
      );
      final SshConnectionLifecycle lifecycle = _lifecycle(
        backend: backend,
        addressResolver: addressResolver,
      );

      final SshConnectionException error = await _captureConnectionFailure(
        lifecycle.connect(
          _options(host: '192.168.1.20', connectTimeout: Duration.zero),
        ),
      );

      expect(error.kind, SshConnectionFailureKind.invalidOptions);
      expect(addressResolver.requestedHosts, isEmpty);
      expect(backend.connectCount, 0);
      _expectSafeException(error);
    });
  });
}

SshConnectionLifecycle _lifecycle({
  required _FakeBackend backend,
  _FakeAddressResolver? addressResolver,
  HostKeyTrustStore? trustStore,
}) {
  return SshConnectionLifecycle(
    targetResolver: SshTargetResolver(
      addressResolver:
          addressResolver ??
          _FakeAddressResolver(addresses: const <InternetAddress>[]),
    ),
    hostKeyTrustStore: trustStore ?? HostKeyTrustStore(),
    backend: backend,
  );
}

SshConnectionOptions _options({
  required String host,
  int port = 22,
  Duration connectTimeout = const Duration(seconds: 10),
  Duration authenticationTimeout = const Duration(seconds: 10),
}) {
  return SshConnectionOptions(
    host: host,
    port: port,
    username: 'teleuser',
    auth: SshPasswordAuthOptions(passwordProvider: () => 'swordfish'),
    connectTimeout: connectTimeout,
    authenticationTimeout: authenticationTimeout,
  );
}

Future<SshConnectionException> _captureConnectionFailure(
  Future<SshConnectionSession> future,
) async {
  try {
    await future;
  } on SshConnectionException catch (error) {
    return error;
  }

  fail('Expected SshConnectionException');
}

void _expectSafeException(SshConnectionException error) {
  final String message = error.toString();

  expect(message, isNot(contains('swordfish')));
  expect(message, isNot(contains('192.168.1.20')));
  expect(message, isNot(contains('host.local')));
  expect(message, isNot(contains('teleuser')));
  expect(message, isNot(contains(_FakeBackend.fingerprint)));
  expect(message, isNot(contains(_FakeBackend.keyType)));
  expect(message, isNot(contains('leaked')));
}

final class _FakeAddressResolver implements SshTargetAddressResolver {
  _FakeAddressResolver({required List<InternetAddress> addresses})
    : _addresses = addresses;

  final List<InternetAddress> _addresses;
  final List<String> requestedHosts = <String>[];

  @override
  Future<List<InternetAddress>> resolve(String host) async {
    requestedHosts.add(host);

    return _addresses;
  }
}

final class _FakeBackend implements SshConnectionBackend {
  _FakeBackend({
    this.connectFailure,
    List<Object> connectFailures = const <Object>[],
    this.eagerVerificationFailure,
    this.authenticationFailure,
    this.neverAuthenticate = false,
  }) : _connectFailures = List<Object>.of(connectFailures);

  static const String keyType = 'ssh-ed25519';
  static const String fingerprint = 'SHA256:fakefingerprint';

  final Object? connectFailure;
  final List<Object> _connectFailures;
  final Object? eagerVerificationFailure;
  final Object? authenticationFailure;
  final bool neverAuthenticate;
  late _FakeBackendConnection connection;
  InternetAddress? connectedAddress;
  int? connectedPort;
  String? connectedUsername;
  SshAuthOptions? connectedAuth;
  int connectCount = 0;
  final List<InternetAddress> attemptedAddresses = <InternetAddress>[];

  @override
  Future<SshBackendConnection> connect({
    required InternetAddress address,
    required int port,
    required String username,
    required SshAuthOptions auth,
    required SshHostKeyVerifier onVerifyHostKey,
    required Duration timeout,
  }) async {
    connectCount += 1;
    attemptedAddresses.add(address);
    connectedAddress = address;
    connectedPort = port;
    connectedUsername = username;
    connectedAuth = auth;

    final Object? failure = _connectFailures.isNotEmpty
        ? _connectFailures.removeAt(0)
        : connectFailure;
    if (failure != null) {
      throw failure;
    }

    final Object? eagerFailure = eagerVerificationFailure;
    if (eagerFailure != null) {
      await onVerifyHostKey(keyType, fingerprint);
      throw eagerFailure;
    }

    connection = _FakeBackendConnection(
      onVerifyHostKey: onVerifyHostKey,
      authenticationFailure: authenticationFailure,
      neverAuthenticate: neverAuthenticate,
    );

    return connection;
  }
}

final class _FakeBackendConnection implements SshBackendConnection {
  _FakeBackendConnection({
    required this.onVerifyHostKey,
    required this.authenticationFailure,
    required this.neverAuthenticate,
  });

  final SshHostKeyVerifier onVerifyHostKey;
  final Object? authenticationFailure;
  final bool neverAuthenticate;
  @override
  final _FakeExecClient execClient = _FakeExecClient();
  @override
  final _FakeInteractiveClient interactiveClient = _FakeInteractiveClient();
  bool authenticatedAwaited = false;
  bool closed = false;

  @override
  Future<void> get authenticated async {
    authenticatedAwaited = true;

    if (neverAuthenticate) {
      await Completer<void>().future;
    }

    final bool hostKeyAccepted = await onVerifyHostKey(
      _FakeBackend.keyType,
      _FakeBackend.fingerprint,
    );
    if (!hostKeyAccepted) {
      throw StateError('host key rejected');
    }

    final Object? failure = authenticationFailure;
    if (failure != null) {
      throw failure;
    }
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

final class _FakeExecClient implements SshExecClient {
  @override
  Future<SshExecChannel> execute(String command) {
    throw UnimplementedError();
  }

  @override
  Future<SshExecOutput> executeForOutput(
    String command, {
    required Duration timeout,
    int maxStdoutBytes = SshExecOutput.defaultMaxStdoutBytes,
    int maxStderrBytes = SshExecOutput.defaultMaxStderrBytes,
  }) {
    throw UnimplementedError();
  }
}

final class _FakeInteractiveClient implements SshInteractiveClient {
  @override
  Future<SshShellSession> openShell({SshPtyConfig pty = const SshPtyConfig()}) {
    throw UnimplementedError();
  }

  @override
  Future<SshShellSession> openCommand(
    String command, {
    SshPtyConfig pty = const SshPtyConfig(),
  }) {
    throw UnimplementedError();
  }
}
