import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import '../security/host_key_trust_store.dart';
import '../security/ssh_target_resolver.dart';
import 'dartssh2_exec_client.dart';
import 'dartssh2_interactive_client.dart';
import 'ssh_exec_client.dart';
import 'ssh_interactive_client.dart';

typedef SshPasswordProvider = FutureOr<String?> Function();
typedef SshHostKeyVerifier =
    FutureOr<bool> Function(String keyType, String fingerprint);

sealed class SshAuthOptions {
  const SshAuthOptions();
}

final class SshPasswordAuthOptions extends SshAuthOptions {
  const SshPasswordAuthOptions({required this.passwordProvider});

  final SshPasswordProvider passwordProvider;
}

final class SshKeyPairAuthOptions extends SshAuthOptions {
  SshKeyPairAuthOptions({required List<SSHKeyPair> identities})
    : identities = List<SSHKeyPair>.unmodifiable(identities);

  final List<SSHKeyPair> identities;
}

final class _SshHostKeyCheckAuthOptions extends SshAuthOptions {
  const _SshHostKeyCheckAuthOptions();
}

final class SshConnectionOptions {
  const SshConnectionOptions({
    required this.host,
    required this.port,
    required this.username,
    required this.auth,
    this.connectTimeout = const Duration(seconds: 10),
    this.authenticationTimeout = const Duration(seconds: 10),
  });

  final String host;
  final int port;
  final String username;
  final SshAuthOptions auth;
  final Duration connectTimeout;
  final Duration authenticationTimeout;
}

final class SshHostKeyCheckOptions {
  const SshHostKeyCheckOptions({
    required this.host,
    required this.port,
    required this.username,
    this.connectTimeout = const Duration(seconds: 10),
    this.authenticationTimeout = const Duration(seconds: 10),
  });

  final String host;
  final int port;
  final String username;
  final Duration connectTimeout;
  final Duration authenticationTimeout;
}

enum SshConnectionFailureKind {
  invalidOptions,
  targetRejected,
  connectFailed,
  // Nothing is listening on the SSH port (TCP refusal).
  connectionRefused,
  // The host or network could not be reached, or the OS-level connect timed
  // out before the SSH banner arrived.
  connectionUnreachable,
  // The connect attempt hit our own connect deadline.
  connectionTimedOut,
  // A server answered but did not speak SSH (e.g. an HTTP port).
  protocolMismatch,
  hostKeyNeedsApproval,
  hostKeyRejected,
  authenticationFailed,
  authenticationTimeout,
}

final class SshObservedHostKey {
  const SshObservedHostKey({required this.keyType, required this.fingerprint});

  final String keyType;
  final String fingerprint;
}

final class SshConnectionException implements Exception {
  const SshConnectionException({
    required this.kind,
    this.targetReason,
    this.hostKey,
  });

  final SshConnectionFailureKind kind;
  final SshTargetResolutionReason? targetReason;
  final SshObservedHostKey? hostKey;

  @override
  String toString() {
    return 'SSH connection failed: ${kind.name}';
  }
}

abstract interface class SshConnectionBackend {
  Future<SshBackendConnection> connect({
    required InternetAddress address,
    required int port,
    required String username,
    required SshAuthOptions auth,
    required SshHostKeyVerifier onVerifyHostKey,
    required Duration timeout,
  });
}

abstract interface class SshBackendConnection {
  Future<void> get authenticated;

  SshExecClient get execClient;

  SshInteractiveClient get interactiveClient;

  Future<void> close();
}

final class SshConnectionSession {
  const SshConnectionSession(this._connection);

  final SshBackendConnection _connection;

  SshExecClient get execClient {
    return _connection.execClient;
  }

  SshInteractiveClient get interactiveClient {
    return _connection.interactiveClient;
  }

  Future<void> close() {
    return _connection.close();
  }
}

final class SshConnectionLifecycle {
  const SshConnectionLifecycle({
    required SshTargetResolver targetResolver,
    required HostKeyTrustStore hostKeyTrustStore,
    required SshConnectionBackend backend,
  }) : _targetResolver = targetResolver,
       _hostKeyTrustStore = hostKeyTrustStore,
       _backend = backend;

  final SshTargetResolver _targetResolver;
  final HostKeyTrustStore _hostKeyTrustStore;
  final SshConnectionBackend _backend;

  Future<SshConnectionSession> connect(
    SshConnectionOptions options, {
    SshTargetResolutionResult? target,
  }) async {
    final SshConnectionSession? session = await _connect(
      host: options.host.trim(),
      port: options.port,
      username: options.username.trim(),
      auth: options.auth,
      connectTimeout: options.connectTimeout,
      authenticationTimeout: options.authenticationTimeout,
      allowAuthenticationFailureAfterAcceptedHostKey: false,
      suppliedTarget: target,
    );

    if (session == null) {
      throw const SshConnectionException(
        kind: SshConnectionFailureKind.authenticationFailed,
      );
    }

    return session;
  }

  Future<void> checkHostKey(
    SshHostKeyCheckOptions options, {
    SshTargetResolutionResult? target,
  }) async {
    final SshConnectionSession? session = await _connect(
      host: options.host.trim(),
      port: options.port,
      username: options.username.trim(),
      auth: const _SshHostKeyCheckAuthOptions(),
      connectTimeout: options.connectTimeout,
      authenticationTimeout: options.authenticationTimeout,
      allowAuthenticationFailureAfterAcceptedHostKey: true,
      suppliedTarget: target,
    );

    await session?.close();
  }

  Future<SshConnectionSession?> _connect({
    required String host,
    required int port,
    required String username,
    required SshAuthOptions auth,
    required Duration connectTimeout,
    required Duration authenticationTimeout,
    required bool allowAuthenticationFailureAfterAcceptedHostKey,
    required SshTargetResolutionResult? suppliedTarget,
  }) async {
    _validateOptions(
      host: host,
      port: port,
      username: username,
      auth: auth,
      connectTimeout: connectTimeout,
      authenticationTimeout: authenticationTimeout,
    );

    final SshTargetResolutionResult targetResult;
    try {
      targetResult = suppliedTarget ?? await _targetResolver.resolve(host);
    } on Object {
      throw const SshConnectionException(
        kind: SshConnectionFailureKind.targetRejected,
      );
    }
    final String? normalizedHost = SshTargetResolver.normalizeHostCandidate(
      host,
    );
    if (!targetResult.resolved ||
        targetResult.host != normalizedHost ||
        targetResult.addresses.isEmpty) {
      throw SshConnectionException(
        kind: SshConnectionFailureKind.targetRejected,
        targetReason: targetResult.reason,
      );
    }

    final String targetHost = targetResult.host!;
    SshObservedHostKey? observedHostKey;
    HostKeyTrustDecision? hostKeyDecision;

    SshBackendConnection? connection;
    for (int index = 0; index < targetResult.addresses.length; index += 1) {
      final InternetAddress address = targetResult.addresses[index];
      try {
        connection = await _backend.connect(
          address: address,
          port: port,
          username: username,
          auth: auth,
          onVerifyHostKey: (String keyType, String fingerprint) {
            observedHostKey = SshObservedHostKey(
              keyType: keyType,
              fingerprint: fingerprint,
            );
            hostKeyDecision = _hostKeyTrustStore.check(
              host: targetHost,
              port: port,
              keyType: keyType,
              fingerprint: fingerprint,
            );

            return hostKeyDecision == HostKeyTrustDecision.accepted;
          },
          timeout: connectTimeout,
        );
        break;
      } on Object catch (error) {
        final SshConnectionException? hostKeyException = _mapHostKeyException(
          observedHostKey: observedHostKey,
          hostKeyDecision: hostKeyDecision,
        );
        if (hostKeyException != null) {
          throw hostKeyException;
        }

        if (observedHostKey != null || hostKeyDecision != null) {
          throw const SshConnectionException(
            kind: SshConnectionFailureKind.connectFailed,
          );
        }

        final bool hasFallbackAddress =
            index + 1 < targetResult.addresses.length;
        if (_isSocketConnectionFailure(error) && hasFallbackAddress) {
          continue;
        }

        throw SshConnectionException(kind: _classifyConnectFailure(error));
      }
    }

    final SshBackendConnection activeConnection = connection!;

    try {
      await activeConnection.authenticated.timeout(authenticationTimeout);
    } on TimeoutException {
      await _closeQuietly(activeConnection);
      final SshConnectionException? hostKeyException = _mapHostKeyException(
        observedHostKey: observedHostKey,
        hostKeyDecision: hostKeyDecision,
      );

      if (hostKeyException != null) {
        throw hostKeyException;
      }

      if (allowAuthenticationFailureAfterAcceptedHostKey &&
          hostKeyDecision == HostKeyTrustDecision.accepted) {
        return null;
      }

      throw const SshConnectionException(
        kind: SshConnectionFailureKind.authenticationTimeout,
      );
    } on Object catch (error) {
      await _closeQuietly(activeConnection);
      final SshConnectionException? hostKeyException = _mapHostKeyException(
        observedHostKey: observedHostKey,
        hostKeyDecision: hostKeyDecision,
      );

      if (hostKeyException != null) {
        throw hostKeyException;
      }

      if (allowAuthenticationFailureAfterAcceptedHostKey &&
          hostKeyDecision == HostKeyTrustDecision.accepted) {
        return null;
      }

      throw SshConnectionException(kind: _classifyAuthFailure(error));
    }

    return SshConnectionSession(activeConnection);
  }

  void _validateOptions({
    required String host,
    required int port,
    required String username,
    required SshAuthOptions auth,
    required Duration connectTimeout,
    required Duration authenticationTimeout,
  }) {
    if (host.isEmpty ||
        username.isEmpty ||
        port < 1 ||
        port > 65535 ||
        connectTimeout <= Duration.zero ||
        authenticationTimeout <= Duration.zero) {
      throw const SshConnectionException(
        kind: SshConnectionFailureKind.invalidOptions,
      );
    }

    if (auth case SshKeyPairAuthOptions(
      :final identities,
    ) when identities.isEmpty) {
      throw const SshConnectionException(
        kind: SshConnectionFailureKind.invalidOptions,
      );
    }
  }

  SshConnectionException? _mapHostKeyException({
    required SshObservedHostKey? observedHostKey,
    required HostKeyTrustDecision? hostKeyDecision,
  }) {
    return switch (hostKeyDecision) {
      HostKeyTrustDecision.needsApproval => SshConnectionException(
        kind: SshConnectionFailureKind.hostKeyNeedsApproval,
        hostKey: observedHostKey,
      ),
      HostKeyTrustDecision.rejected => SshConnectionException(
        kind: SshConnectionFailureKind.hostKeyRejected,
        hostKey: observedHostKey,
      ),
      HostKeyTrustDecision.accepted || null => null,
    };
  }
}

bool _isSocketConnectionFailure(Object error) {
  return error is SocketException || error is TimeoutException;
}

// POSIX errno values as reported by the Linux/Android network stack TeleMux
// runs on. They are only used to give the user a clearer reason; an OS whose
// codes differ (or any unrecognized code) simply falls back to connectFailed.
const int _errnoConnectionRefused = 111; // ECONNREFUSED
const int _errnoConnectionTimedOut = 110; // ETIMEDOUT
const int _errnoNetworkUnreachable = 101; // ENETUNREACH
const int _errnoHostUnreachable = 113; // EHOSTUNREACH

// Turns a discarded socket-stage error into a specific reason without ever
// surfacing its raw text. A SocketException with no OSError is dartssh2's own
// connect timeout, so it is treated as an unreachable host.
SshConnectionFailureKind _classifyConnectFailure(Object error) {
  if (error is TimeoutException) {
    return SshConnectionFailureKind.connectionTimedOut;
  }

  if (error is SocketException) {
    final OSError? osError = error.osError;
    if (osError == null) {
      return SshConnectionFailureKind.connectionUnreachable;
    }

    return switch (osError.errorCode) {
      _errnoConnectionRefused => SshConnectionFailureKind.connectionRefused,
      _errnoConnectionTimedOut ||
      _errnoNetworkUnreachable ||
      _errnoHostUnreachable => SshConnectionFailureKind.connectionUnreachable,
      _ => SshConnectionFailureKind.connectFailed,
    };
  }

  return SshConnectionFailureKind.connectFailed;
}

// A non-SSH server (e.g. an HTTP port) completes the TCP connect but fails the
// SSH banner exchange, which surfaces here as an SSHHandshakeError; everything
// else at this stage is a genuine authentication failure.
SshConnectionFailureKind _classifyAuthFailure(Object error) {
  if (error is SSHHandshakeError) {
    return SshConnectionFailureKind.protocolMismatch;
  }

  return SshConnectionFailureKind.authenticationFailed;
}

Future<void> _closeQuietly(SshBackendConnection connection) async {
  try {
    await connection.close();
  } on Object {
    return;
  }
}

final class DartSsh2ConnectionBackend implements SshConnectionBackend {
  const DartSsh2ConnectionBackend({this.keepAliveInterval});

  final Duration? keepAliveInterval;

  @override
  Future<SshBackendConnection> connect({
    required InternetAddress address,
    required int port,
    required String username,
    required SshAuthOptions auth,
    required SshHostKeyVerifier onVerifyHostKey,
    required Duration timeout,
  }) async {
    final SSHSocket socket = await SSHSocket.connect(
      address.address,
      port,
      timeout: timeout,
    );

    return _DartSsh2BackendConnection(
      socket: socket,
      username: username,
      auth: auth,
      onVerifyHostKey: onVerifyHostKey,
      keepAliveInterval: keepAliveInterval,
    );
  }
}

final class _DartSsh2BackendConnection implements SshBackendConnection {
  _DartSsh2BackendConnection({
    required SSHSocket socket,
    required String username,
    required SshAuthOptions auth,
    required SshHostKeyVerifier onVerifyHostKey,
    required Duration? keepAliveInterval,
  }) : _client = _createClient(
         socket: socket,
         username: username,
         auth: auth,
         onVerifyHostKey: onVerifyHostKey,
         keepAliveInterval: keepAliveInterval,
       );

  final SSHClient _client;

  @override
  Future<void> get authenticated {
    return _client.authenticated;
  }

  @override
  SshExecClient get execClient {
    return DartSsh2ExecClient(_client);
  }

  @override
  SshInteractiveClient get interactiveClient {
    return DartSsh2InteractiveClient(_client);
  }

  @override
  Future<void> close() async {
    _client.close();
    try {
      await _client.done;
    } on Object {
      return;
    }
  }
}

SSHClient _createClient({
  required SSHSocket socket,
  required String username,
  required SshAuthOptions auth,
  required SshHostKeyVerifier onVerifyHostKey,
  required Duration? keepAliveInterval,
}) {
  final SSHPasswordRequestHandler? passwordRequestHandler;
  final List<SSHKeyPair>? identities;

  switch (auth) {
    case SshPasswordAuthOptions(:final passwordProvider):
      passwordRequestHandler = passwordProvider;
      identities = null;
    case SshKeyPairAuthOptions(identities: final keyPairs):
      passwordRequestHandler = null;
      identities = keyPairs;
    case _SshHostKeyCheckAuthOptions():
      passwordRequestHandler = null;
      identities = null;
  }

  return SSHClient(
    socket,
    username: username,
    identities: identities,
    onPasswordRequest: passwordRequestHandler,
    onVerifyHostKey: (String keyType, Uint8List fingerprintBytes) {
      final String fingerprint = utf8.decode(fingerprintBytes);

      return onVerifyHostKey(keyType, fingerprint);
    },
    keepAliveInterval: keepAliveInterval,
    disableHostkeyVerification: false,
    ident: 'TeleMux_0.1',
  );
}
