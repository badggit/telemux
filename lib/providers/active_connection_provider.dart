import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/providers/sensitive_value_store_provider.dart';
import 'package:telemux/services/security/flutter_secure_storage_adapter.dart';
import 'package:telemux/services/security/host_key_trust_codec.dart';
import 'package:telemux/services/security/host_key_trust_repository.dart';
import 'package:telemux/services/security/host_key_trust_store.dart';
import 'package:telemux/services/security/ssh_target_resolver.dart';
import 'package:telemux/services/ssh/credential_reference_generator.dart';
import 'package:telemux/services/ssh/ssh_connection_lifecycle.dart';
import 'package:telemux/services/ssh/ssh_credentials.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';

final Provider<HostKeyTrustRepository> hostKeyTrustRepositoryProvider =
    Provider<HostKeyTrustRepository>((Ref ref) {
      return const PersistedHostKeyTrustRepository(
        storage: FlutterSecureHostKeyTrustStorage(),
        codec: JsonHostKeyTrustCodec(),
      );
    });

final Provider<ConnectionCredentialResolver>
connectionCredentialResolverProvider = Provider<ConnectionCredentialResolver>((
  Ref ref,
) {
  return SshConnectionProfileCredentialResolver(
    credentialProvider: SshCredentialProvider(
      valueStore: ref.watch(sensitiveValueStoreProvider),
    ),
  );
});

final Provider<SshTargetResolver> activeConnectionTargetResolverProvider =
    Provider<SshTargetResolver>((Ref ref) {
      return const SshTargetResolver(
        addressResolver: SystemSshTargetAddressResolver(),
      );
    });

final Provider<ConnectionSessionStarter> activeConnectionStarterProvider =
    Provider<ConnectionSessionStarter>((Ref ref) {
      final SshTargetResolver targetResolver = ref.watch(
        activeConnectionTargetResolverProvider,
      );

      return SshLifecycleConnectionSessionStarter(
        credentialResolver: ref.watch(connectionCredentialResolverProvider),
        hostKeyTrustRepository: ref.watch(hostKeyTrustRepositoryProvider),
        targetResolver: targetResolver,
        lifecycleFactory: (HostKeyTrustStore trustStore) {
          return SshConnectionLifecycle(
            targetResolver: targetResolver,
            hostKeyTrustStore: trustStore,
            backend: const DartSsh2ConnectionBackend(
              keepAliveInterval: Duration(seconds: 15),
            ),
          );
        },
      );
    });

final NotifierProvider<ActiveConnectionController, ActiveConnectionState>
activeConnectionProvider =
    NotifierProvider<ActiveConnectionController, ActiveConnectionState>(
      ActiveConnectionController.new,
    );

abstract interface class ConnectionCredentialResolver {
  Future<SshAuthOptions> resolve(ConnectionProfile profile);
}

abstract interface class ConnectionSessionStarter {
  Future<SshConnectionSession> connect(ConnectionProfile profile);

  Future<void> acceptHostKey({
    required ConnectionProfile profile,
    required HostKeyApprovalRequest hostKey,
  });
}

typedef SshConnectionLifecycleFactory =
    SshConnectionLifecycle Function(HostKeyTrustStore trustStore);

enum ActiveConnectionStatus {
  disconnected,
  connecting,
  hostKeyNeedsApproval,
  connected,
  failed,
}

enum ActiveConnectionRecoveryOutcome {
  connected,
  hostKeyApprovalRequired,
  targetRejected,
  authenticationFailed,
  failed,
  superseded,
}

enum ActiveConnectionFailureKind {
  credentialSetupPending,
  credentialResolutionFailed,
  credentialUnlockRequired,
  credentialUnlockInvalidated,
  credentialKeyMaterialInvalid,
  hostKeyTrustUnavailable,
  hostKeyAcceptanceFailed,
  invalidOptions,
  targetRejected,
  connectFailed,
  connectionRefused,
  connectionUnreachable,
  connectionTimedOut,
  protocolMismatch,
  hostKeyRejected,
  authenticationFailed,
  authenticationTimeout,
  unknown,
}

final class ActiveConnectionException implements Exception {
  const ActiveConnectionException({required this.kind});

  final ActiveConnectionFailureKind kind;

  @override
  String toString() {
    return 'Active connection failed: ${kind.name}';
  }
}

final class HostKeyApprovalRequest {
  const HostKeyApprovalRequest({
    required this.profileId,
    required this.profileLabel,
    required this.keyType,
    required this.fingerprint,
  });

  final String profileId;
  final String profileLabel;
  final String keyType;
  final String fingerprint;

  @override
  bool operator ==(Object other) {
    return other is HostKeyApprovalRequest &&
        other.profileId == profileId &&
        other.profileLabel == profileLabel &&
        other.keyType == keyType &&
        other.fingerprint == fingerprint;
  }

  @override
  int get hashCode {
    return Object.hash(profileId, profileLabel, keyType, fingerprint);
  }
}

final class ActiveConnectionState {
  const ActiveConnectionState._({
    required this.status,
    this.selectedProfileId,
    this.selectedProfileLabel,
    this.hostKeyApproval,
    this.failureKind,
    this.execClient,
    this.interactiveClient,
  });

  const ActiveConnectionState.disconnected({
    String? selectedProfileId,
    String? selectedProfileLabel,
  }) : this._(
         status: ActiveConnectionStatus.disconnected,
         selectedProfileId: selectedProfileId,
         selectedProfileLabel: selectedProfileLabel,
       );

  const ActiveConnectionState.connecting({
    required String profileId,
    required String profileLabel,
  }) : this._(
         status: ActiveConnectionStatus.connecting,
         selectedProfileId: profileId,
         selectedProfileLabel: profileLabel,
       );

  factory ActiveConnectionState.hostKeyNeedsApproval({
    required HostKeyApprovalRequest hostKeyApproval,
  }) {
    return ActiveConnectionState._(
      status: ActiveConnectionStatus.hostKeyNeedsApproval,
      selectedProfileId: hostKeyApproval.profileId,
      selectedProfileLabel: hostKeyApproval.profileLabel,
      hostKeyApproval: hostKeyApproval,
    );
  }

  const ActiveConnectionState.connected({
    required String profileId,
    required String profileLabel,
    required SshExecClient execClient,
    required SshInteractiveClient interactiveClient,
  }) : this._(
         status: ActiveConnectionStatus.connected,
         selectedProfileId: profileId,
         selectedProfileLabel: profileLabel,
         execClient: execClient,
         interactiveClient: interactiveClient,
       );

  const ActiveConnectionState.failed({
    required String profileId,
    required String profileLabel,
    required ActiveConnectionFailureKind failureKind,
  }) : this._(
         status: ActiveConnectionStatus.failed,
         selectedProfileId: profileId,
         selectedProfileLabel: profileLabel,
         failureKind: failureKind,
       );

  final ActiveConnectionStatus status;
  final String? selectedProfileId;
  final String? selectedProfileLabel;
  final HostKeyApprovalRequest? hostKeyApproval;
  final ActiveConnectionFailureKind? failureKind;
  final SshExecClient? execClient;
  final SshInteractiveClient? interactiveClient;

  bool get hasUsableSession {
    return status == ActiveConnectionStatus.connected && execClient != null;
  }

  @override
  bool operator ==(Object other) {
    return other is ActiveConnectionState &&
        other.status == status &&
        other.selectedProfileId == selectedProfileId &&
        other.selectedProfileLabel == selectedProfileLabel &&
        other.hostKeyApproval == hostKeyApproval &&
        other.failureKind == failureKind &&
        other.execClient == execClient &&
        other.interactiveClient == interactiveClient;
  }

  @override
  int get hashCode {
    return Object.hash(
      status,
      selectedProfileId,
      selectedProfileLabel,
      hostKeyApproval,
      failureKind,
      execClient,
      interactiveClient,
    );
  }
}

final class ActiveConnectionController extends Notifier<ActiveConnectionState> {
  SshConnectionSession? _session;
  ConnectionProfile? _pendingHostKeyProfile;
  int _requestSerial = 0;
  bool _disposed = false;

  @override
  ActiveConnectionState build() {
    ref.onDispose(() {
      _disposed = true;
      _nextRequestSerial();
      unawaited(_closeCurrentSession());
    });

    return const ActiveConnectionState.disconnected();
  }

  Future<void> selectProfile(ConnectionProfile profile) async {
    if (_disposed) {
      return;
    }

    final int requestSerial = _nextRequestSerial();

    await _closeCurrentSession();
    _pendingHostKeyProfile = null;

    if (_isCurrentRequest(requestSerial)) {
      state = ActiveConnectionState.disconnected(
        selectedProfileId: profile.id,
        selectedProfileLabel: profile.displayName,
      );
    }
  }

  Future<void> connectProfile(ConnectionProfile profile) async {
    await _connectProfile(profile);
  }

  Future<ActiveConnectionRecoveryOutcome> recoverProfile(
    ConnectionProfile profile,
  ) {
    return _connectProfile(profile);
  }

  Future<ActiveConnectionRecoveryOutcome> _connectProfile(
    ConnectionProfile profile,
  ) async {
    if (_disposed) {
      return ActiveConnectionRecoveryOutcome.superseded;
    }

    final int requestSerial = _nextRequestSerial();

    await _closeCurrentSession();
    _pendingHostKeyProfile = null;

    if (!_isCurrentRequest(requestSerial)) {
      return ActiveConnectionRecoveryOutcome.superseded;
    }

    state = ActiveConnectionState.connecting(
      profileId: profile.id,
      profileLabel: profile.displayName,
    );

    try {
      final SshConnectionSession session = await ref
          .read(activeConnectionStarterProvider)
          .connect(profile);

      if (!_isCurrentRequest(requestSerial)) {
        await _closeSessionQuietly(session);
        return ActiveConnectionRecoveryOutcome.superseded;
      }

      _session = session;
      state = ActiveConnectionState.connected(
        profileId: profile.id,
        profileLabel: profile.displayName,
        execClient: session.execClient,
        interactiveClient: session.interactiveClient,
      );
      return ActiveConnectionRecoveryOutcome.connected;
    } on SshConnectionException catch (error) {
      if (!_isCurrentRequest(requestSerial)) {
        return ActiveConnectionRecoveryOutcome.superseded;
      }

      return _handleConnectionException(profile: profile, error: error);
    } on ActiveConnectionException catch (error) {
      if (!_isCurrentRequest(requestSerial)) {
        return ActiveConnectionRecoveryOutcome.superseded;
      }

      state = ActiveConnectionState.failed(
        profileId: profile.id,
        profileLabel: profile.displayName,
        failureKind: error.kind,
      );
      return _recoveryOutcomeForFailure(error.kind);
    } on Object {
      if (!_isCurrentRequest(requestSerial)) {
        return ActiveConnectionRecoveryOutcome.superseded;
      }

      state = ActiveConnectionState.failed(
        profileId: profile.id,
        profileLabel: profile.displayName,
        failureKind: ActiveConnectionFailureKind.unknown,
      );
      return ActiveConnectionRecoveryOutcome.failed;
    }
  }

  Future<void> approvePendingHostKey(HostKeyApprovalRequest request) async {
    if (_disposed) {
      return;
    }

    final ActiveConnectionState currentState = state;
    final ConnectionProfile? pendingProfile = _pendingHostKeyProfile;

    if (pendingProfile == null ||
        !_matchesPendingHostKeyRequest(
          request: request,
          currentRequest: currentState.hostKeyApproval,
          profile: pendingProfile,
        )) {
      return;
    }

    final ConnectionProfile profile = pendingProfile;
    final int requestSerial = _nextRequestSerial();
    _pendingHostKeyProfile = null;
    state = ActiveConnectionState.connecting(
      profileId: profile.id,
      profileLabel: profile.displayName,
    );

    try {
      await ref
          .read(activeConnectionStarterProvider)
          .acceptHostKey(profile: profile, hostKey: request);
    } on ActiveConnectionException catch (error) {
      if (_isCurrentRequest(requestSerial)) {
        state = ActiveConnectionState.failed(
          profileId: profile.id,
          profileLabel: profile.displayName,
          failureKind: error.kind,
        );
      }
      return;
    } on Object {
      if (_isCurrentRequest(requestSerial)) {
        state = ActiveConnectionState.failed(
          profileId: profile.id,
          profileLabel: profile.displayName,
          failureKind: ActiveConnectionFailureKind.hostKeyAcceptanceFailed,
        );
      }
      return;
    }

    if (_isCurrentRequest(requestSerial)) {
      await connectProfile(profile);
    }
  }

  void rejectPendingHostKey() {
    if (_disposed) {
      return;
    }

    final ActiveConnectionState currentState = state;
    final ConnectionProfile? profile = _pendingHostKeyProfile;

    if (currentState.hostKeyApproval == null || profile == null) {
      return;
    }

    _nextRequestSerial();
    _pendingHostKeyProfile = null;
    state = ActiveConnectionState.failed(
      profileId: profile.id,
      profileLabel: profile.displayName,
      failureKind: ActiveConnectionFailureKind.hostKeyRejected,
    );
  }

  Future<void> disconnect() async {
    if (_disposed) {
      return;
    }

    final int requestSerial = _nextRequestSerial();
    final String? selectedProfileId = state.selectedProfileId;
    final String? selectedProfileLabel = state.selectedProfileLabel;

    _pendingHostKeyProfile = null;
    await _closeCurrentSession();

    if (_isCurrentRequest(requestSerial)) {
      state = ActiveConnectionState.disconnected(
        selectedProfileId: selectedProfileId,
        selectedProfileLabel: selectedProfileLabel,
      );
    }
  }

  ActiveConnectionRecoveryOutcome _handleConnectionException({
    required ConnectionProfile profile,
    required SshConnectionException error,
  }) {
    if (error.kind == SshConnectionFailureKind.hostKeyNeedsApproval &&
        error.hostKey != null) {
      _pendingHostKeyProfile = profile;
      state = ActiveConnectionState.hostKeyNeedsApproval(
        hostKeyApproval: HostKeyApprovalRequest(
          profileId: profile.id,
          profileLabel: profile.displayName,
          keyType: error.hostKey!.keyType,
          fingerprint: error.hostKey!.fingerprint,
        ),
      );
      return ActiveConnectionRecoveryOutcome.hostKeyApprovalRequired;
    }

    final ActiveConnectionFailureKind failureKind = _mapConnectionFailure(
      error.kind,
    );
    state = ActiveConnectionState.failed(
      profileId: profile.id,
      profileLabel: profile.displayName,
      failureKind: failureKind,
    );
    return _recoveryOutcomeForFailure(failureKind);
  }

  int _nextRequestSerial() {
    _requestSerial += 1;
    return _requestSerial;
  }

  bool _isCurrentRequest(int requestSerial) {
    return !_disposed && requestSerial == _requestSerial;
  }

  Future<void> _closeCurrentSession() async {
    final SshConnectionSession? session = _session;
    _session = null;
    if (session == null) {
      return;
    }

    await _closeSessionQuietly(session);
  }

  Future<void> _closeSessionQuietly(SshConnectionSession session) async {
    try {
      await session.close();
    } on Object {
      return;
    }
  }
}

bool _matchesPendingHostKeyRequest({
  required HostKeyApprovalRequest request,
  required HostKeyApprovalRequest? currentRequest,
  required ConnectionProfile? profile,
}) {
  if (currentRequest == null || profile == null) {
    return false;
  }

  return request.profileId == profile.id && request == currentRequest;
}

final class SshConnectionProfileCredentialResolver
    implements ConnectionCredentialResolver {
  const SshConnectionProfileCredentialResolver({
    required SshCredentialProvider credentialProvider,
    CredentialReferenceGenerator referenceGenerator =
        const CredentialReferenceGenerator(),
  }) : _credentialProvider = credentialProvider,
       _referenceGenerator = referenceGenerator;

  final SshCredentialProvider _credentialProvider;
  final CredentialReferenceGenerator _referenceGenerator;

  @override
  Future<SshAuthOptions> resolve(ConnectionProfile profile) async {
    final SshCredentialRef credentialRef = _credentialRefFor(profile);

    return _credentialProvider.resolve(credentialRef);
  }

  SshCredentialRef _credentialRefFor(ConnectionProfile profile) {
    final String? rawReference = profile.credentialReference;
    if (rawReference == null || rawReference.trim().isEmpty) {
      throw const ActiveConnectionException(
        kind: ActiveConnectionFailureKind.credentialSetupPending,
      );
    }

    final String credentialReference = rawReference.trim();
    return switch (profile.authMethod) {
      ConnectionProfileAuthMethod.password => SshPasswordCredentialRef(
        passwordKey: credentialReference,
      ),
      ConnectionProfileAuthMethod.privateKey => _privateKeyRefFor(
        credentialReference,
      ),
    };
  }

  SshPrivateKeyCredentialRef _privateKeyRefFor(String credentialReference) {
    if (!_referenceGenerator.isPrivateKeyReference(credentialReference)) {
      throw const ActiveConnectionException(
        kind: ActiveConnectionFailureKind.credentialResolutionFailed,
      );
    }

    return SshPrivateKeyCredentialRef(
      privateKeyKey: credentialReference,
      passphraseKey: _referenceGenerator.derivePrivateKeyPassphraseReference(
        credentialReference,
      ),
    );
  }
}

final class SshLifecycleConnectionSessionStarter
    implements ConnectionSessionStarter {
  const SshLifecycleConnectionSessionStarter({
    required ConnectionCredentialResolver credentialResolver,
    required HostKeyTrustRepository hostKeyTrustRepository,
    required SshTargetResolver targetResolver,
    required SshConnectionLifecycleFactory lifecycleFactory,
  }) : _credentialResolver = credentialResolver,
       _hostKeyTrustRepository = hostKeyTrustRepository,
       _targetResolver = targetResolver,
       _lifecycleFactory = lifecycleFactory;

  final ConnectionCredentialResolver _credentialResolver;
  final HostKeyTrustRepository _hostKeyTrustRepository;
  final SshTargetResolver _targetResolver;
  final SshConnectionLifecycleFactory _lifecycleFactory;

  @override
  Future<SshConnectionSession> connect(ConnectionProfile profile) async {
    _validateProfileFields(profile);
    final SshTargetResolutionResult target = await _resolveTarget(profile.host);

    if (profile.authMethod == ConnectionProfileAuthMethod.privateKey) {
      return _connectPrivateKeyProfile(profile, target);
    }

    final SshAuthOptions auth = await _resolveCredential(profile);
    final HostKeyTrustStore trustStore = await _loadHostKeyTrustStore();
    final SshConnectionLifecycle lifecycle = _lifecycleFactory(trustStore);

    return lifecycle.connect(
      SshConnectionOptions(
        host: profile.host,
        port: profile.port,
        username: profile.username,
        auth: auth,
      ),
      target: target,
    );
  }

  Future<SshConnectionSession> _connectPrivateKeyProfile(
    ConnectionProfile profile,
    SshTargetResolutionResult target,
  ) async {
    final HostKeyTrustStore trustStore = await _loadHostKeyTrustStore();
    final SshConnectionLifecycle lifecycle = _lifecycleFactory(trustStore);

    await lifecycle.checkHostKey(
      SshHostKeyCheckOptions(
        host: profile.host,
        port: profile.port,
        username: profile.username,
      ),
      target: target,
    );

    final SshAuthOptions auth = await _resolveCredential(profile);

    return lifecycle.connect(
      SshConnectionOptions(
        host: profile.host,
        port: profile.port,
        username: profile.username,
        auth: auth,
      ),
      target: target,
    );
  }

  Future<SshAuthOptions> _resolveCredential(ConnectionProfile profile) async {
    try {
      return await _credentialResolver.resolve(profile);
    } on ActiveConnectionException {
      rethrow;
    } on SshCredentialException catch (exception) {
      throw ActiveConnectionException(
        kind: switch (exception.kind) {
          SshCredentialFailureKind.unlockRequired =>
            ActiveConnectionFailureKind.credentialUnlockRequired,
          SshCredentialFailureKind.unlockInvalidated =>
            ActiveConnectionFailureKind.credentialUnlockInvalidated,
          SshCredentialFailureKind.keyMaterialInvalid =>
            ActiveConnectionFailureKind.credentialKeyMaterialInvalid,
          _ => ActiveConnectionFailureKind.credentialResolutionFailed,
        },
      );
    } on Object {
      throw const ActiveConnectionException(
        kind: ActiveConnectionFailureKind.credentialResolutionFailed,
      );
    }
  }

  void _validateProfileFields(ConnectionProfile profile) {
    if (profile.host.trim().isEmpty ||
        profile.username.trim().isEmpty ||
        profile.port < 1 ||
        profile.port > 65535) {
      throw const ActiveConnectionException(
        kind: ActiveConnectionFailureKind.invalidOptions,
      );
    }
  }

  Future<SshTargetResolutionResult> _resolveTarget(String host) async {
    final SshTargetResolutionResult result;
    try {
      result = await _targetResolver.resolve(host);
    } on Object {
      throw const ActiveConnectionException(
        kind: ActiveConnectionFailureKind.targetRejected,
      );
    }

    if (!result.resolved) {
      throw const ActiveConnectionException(
        kind: ActiveConnectionFailureKind.targetRejected,
      );
    }

    return result;
  }

  @override
  Future<void> acceptHostKey({
    required ConnectionProfile profile,
    required HostKeyApprovalRequest hostKey,
  }) async {
    final HostKeyTrustStore trustStore = await _loadHostKeyTrustStore();
    final HostKeyAcceptResult result = trustStore.accept(
      host: profile.host,
      port: profile.port,
      keyType: hostKey.keyType,
      fingerprint: hostKey.fingerprint,
    );

    if (result == HostKeyAcceptResult.rejected) {
      throw const ActiveConnectionException(
        kind: ActiveConnectionFailureKind.hostKeyRejected,
      );
    }

    try {
      await _hostKeyTrustRepository.save(trustStore);
    } on Object {
      throw const ActiveConnectionException(
        kind: ActiveConnectionFailureKind.hostKeyAcceptanceFailed,
      );
    }
  }

  Future<HostKeyTrustStore> _loadHostKeyTrustStore() async {
    try {
      return await _hostKeyTrustRepository.load();
    } on Object {
      throw const ActiveConnectionException(
        kind: ActiveConnectionFailureKind.hostKeyTrustUnavailable,
      );
    }
  }
}

ActiveConnectionFailureKind _mapConnectionFailure(
  SshConnectionFailureKind kind,
) {
  return switch (kind) {
    SshConnectionFailureKind.invalidOptions =>
      ActiveConnectionFailureKind.invalidOptions,
    SshConnectionFailureKind.targetRejected =>
      ActiveConnectionFailureKind.targetRejected,
    SshConnectionFailureKind.connectFailed =>
      ActiveConnectionFailureKind.connectFailed,
    SshConnectionFailureKind.connectionRefused =>
      ActiveConnectionFailureKind.connectionRefused,
    SshConnectionFailureKind.connectionUnreachable =>
      ActiveConnectionFailureKind.connectionUnreachable,
    SshConnectionFailureKind.connectionTimedOut =>
      ActiveConnectionFailureKind.connectionTimedOut,
    SshConnectionFailureKind.protocolMismatch =>
      ActiveConnectionFailureKind.protocolMismatch,
    SshConnectionFailureKind.hostKeyNeedsApproval =>
      ActiveConnectionFailureKind.unknown,
    SshConnectionFailureKind.hostKeyRejected =>
      ActiveConnectionFailureKind.hostKeyRejected,
    SshConnectionFailureKind.authenticationFailed =>
      ActiveConnectionFailureKind.authenticationFailed,
    SshConnectionFailureKind.authenticationTimeout =>
      ActiveConnectionFailureKind.authenticationTimeout,
  };
}

ActiveConnectionRecoveryOutcome _recoveryOutcomeForFailure(
  ActiveConnectionFailureKind kind,
) {
  return switch (kind) {
    ActiveConnectionFailureKind.targetRejected =>
      ActiveConnectionRecoveryOutcome.targetRejected,
    ActiveConnectionFailureKind.authenticationFailed ||
    ActiveConnectionFailureKind.authenticationTimeout =>
      ActiveConnectionRecoveryOutcome.authenticationFailed,
    _ => ActiveConnectionRecoveryOutcome.failed,
  };
}
