import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/providers/active_connection_provider.dart';
import 'package:telemux/providers/active_interactive_client_provider.dart';
import 'package:telemux/services/security/host_key_trust_repository.dart';
import 'package:telemux/services/security/host_key_trust_store.dart';
import 'package:telemux/services/security/ssh_target_resolver.dart';
import 'package:telemux/services/security/sensitive_value_store.dart';
import 'package:telemux/services/ssh/credential_reference_generator.dart';
import 'package:telemux/services/ssh/ssh_connection_lifecycle.dart';
import 'package:telemux/services/ssh/ssh_credentials.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';

void main() {
  group('ActiveConnectionController', () {
    test('connects a profile and exposes a usable exec client', () async {
      final _FakeConnectionSession firstSession = _FakeConnectionSession();
      final _FakeConnectionStarter starter = _FakeConnectionStarter(
        outcomes: <Object>[firstSession.session],
      );
      final ProviderContainer container = _container(starter);
      addTearDown(container.dispose);

      await container
          .read(activeConnectionProvider.notifier)
          .connectProfile(_profile(id: 'profile-1'));

      final ActiveConnectionState state = container.read(
        activeConnectionProvider,
      );
      expect(state.status, ActiveConnectionStatus.connected);
      expect(state.selectedProfileId, 'profile-1');
      expect(state.hasUsableSession, isTrue);
      expect(state.execClient, same(firstSession.connection.execClient));
      expect(starter.connectedProfiles.single.id, 'profile-1');
    });

    test('exposes the interactive client from the connected session', () async {
      final _FakeConnectionSession firstSession = _FakeConnectionSession();
      final _FakeConnectionStarter starter = _FakeConnectionStarter(
        outcomes: <Object>[firstSession.session],
      );
      final ProviderContainer container = _container(starter);
      addTearDown(container.dispose);

      await container
          .read(activeConnectionProvider.notifier)
          .connectProfile(_profile(id: 'profile-1'));

      final ActiveConnectionState state = container.read(
        activeConnectionProvider,
      );
      expect(
        state.interactiveClient,
        same(firstSession.connection.interactiveClient),
      );
      expect(
        container.read(activeInteractiveClientProvider),
        same(firstSession.connection.interactiveClient),
      );
    });

    test('interactive client provider is null when not connected', () async {
      final _FakeConnectionStarter starter = _FakeConnectionStarter(
        outcomes: <Object>[
          const SshConnectionException(
            kind: SshConnectionFailureKind.targetRejected,
          ),
        ],
      );
      final ProviderContainer container = _container(starter);
      addTearDown(container.dispose);

      // Disconnected initial state carries no interactive client.
      expect(container.read(activeInteractiveClientProvider), isNull);

      await container
          .read(activeConnectionProvider.notifier)
          .connectProfile(_profile(id: 'profile-1'));

      // A failed connect leaves the interactive client null as well.
      expect(
        container.read(activeConnectionProvider).status,
        ActiveConnectionStatus.failed,
      );
      expect(container.read(activeInteractiveClientProvider), isNull);
    });

    test('connected states compare on the interactive client identity', () {
      final _FakeExecClient execClient = _FakeExecClient();
      final _FakeInteractiveClient interactiveA = _FakeInteractiveClient();
      final _FakeInteractiveClient interactiveB = _FakeInteractiveClient();

      final ActiveConnectionState stateA = ActiveConnectionState.connected(
        profileId: 'profile-1',
        profileLabel: 'MacBook',
        execClient: execClient,
        interactiveClient: interactiveA,
      );
      final ActiveConnectionState stateAClone = ActiveConnectionState.connected(
        profileId: 'profile-1',
        profileLabel: 'MacBook',
        execClient: execClient,
        interactiveClient: interactiveA,
      );
      final ActiveConnectionState stateB = ActiveConnectionState.connected(
        profileId: 'profile-1',
        profileLabel: 'MacBook',
        execClient: execClient,
        interactiveClient: interactiveB,
      );

      expect(stateA, equals(stateAClone));
      expect(stateA.hashCode, stateAClone.hashCode);
      expect(stateA, isNot(equals(stateB)));
    });

    test('maps target rejection to a sanitized failed state', () async {
      final _FakeConnectionStarter starter = _FakeConnectionStarter(
        outcomes: <Object>[
          const SshConnectionException(
            kind: SshConnectionFailureKind.targetRejected,
          ),
        ],
      );
      final ProviderContainer container = _container(starter);
      addTearDown(container.dispose);

      await container
          .read(activeConnectionProvider.notifier)
          .connectProfile(_profile(id: 'profile-1'));

      final ActiveConnectionState state = container.read(
        activeConnectionProvider,
      );
      expect(state.status, ActiveConnectionStatus.failed);
      expect(state.failureKind, ActiveConnectionFailureKind.targetRejected);
      expect(state.execClient, isNull);
      expect(state.toString(), isNot(contains('192.168.1.20')));
      expect(state.toString(), isNot(contains('teleuser')));
    });

    test(
      'maps distinct connection-stage failures to matching failure kinds',
      () async {
        const Map<SshConnectionFailureKind, ActiveConnectionFailureKind>
        expectations = <SshConnectionFailureKind, ActiveConnectionFailureKind>{
          SshConnectionFailureKind.connectionRefused:
              ActiveConnectionFailureKind.connectionRefused,
          SshConnectionFailureKind.connectionUnreachable:
              ActiveConnectionFailureKind.connectionUnreachable,
          SshConnectionFailureKind.connectionTimedOut:
              ActiveConnectionFailureKind.connectionTimedOut,
          SshConnectionFailureKind.protocolMismatch:
              ActiveConnectionFailureKind.protocolMismatch,
        };

        for (final MapEntry<
          SshConnectionFailureKind,
          ActiveConnectionFailureKind
        >
        expectation in expectations.entries) {
          final _FakeConnectionStarter starter = _FakeConnectionStarter(
            outcomes: <Object>[SshConnectionException(kind: expectation.key)],
          );
          final ProviderContainer container = _container(starter);
          addTearDown(container.dispose);

          await container
              .read(activeConnectionProvider.notifier)
              .connectProfile(_profile(id: 'profile-1'));

          expect(
            container.read(activeConnectionProvider).failureKind,
            expectation.value,
          );
        }
      },
    );

    test(
      'stores host key approval state without host or credential values',
      () async {
        final _FakeConnectionStarter starter = _FakeConnectionStarter(
          outcomes: <Object>[
            const SshConnectionException(
              kind: SshConnectionFailureKind.hostKeyNeedsApproval,
              hostKey: SshObservedHostKey(
                keyType: 'ssh-ed25519',
                fingerprint: 'SHA256:fakefingerprint',
              ),
            ),
          ],
        );
        final ProviderContainer container = _container(starter);
        addTearDown(container.dispose);

        await container
            .read(activeConnectionProvider.notifier)
            .connectProfile(_profile(id: 'profile-1'));

        final ActiveConnectionState state = container.read(
          activeConnectionProvider,
        );
        final HostKeyApprovalRequest? request = state.hostKeyApproval;
        expect(state.status, ActiveConnectionStatus.hostKeyNeedsApproval);
        expect(request, isNotNull);
        expect(request?.profileId, 'profile-1');
        expect(request?.profileLabel, 'MacBook');
        expect(request?.keyType, 'ssh-ed25519');
        expect(request?.fingerprint, 'SHA256:fakefingerprint');
        expect(state.execClient, isNull);
        expect(state.toString(), isNot(contains('192.168.1.20')));
        expect(state.toString(), isNot(contains('ssh.password.profile-1')));
      },
    );

    test(
      'approves a pending host key through starter and reconnects',
      () async {
        final _FakeConnectionSession session = _FakeConnectionSession();
        final _FakeConnectionStarter starter = _FakeConnectionStarter(
          outcomes: <Object>[
            const SshConnectionException(
              kind: SshConnectionFailureKind.hostKeyNeedsApproval,
              hostKey: SshObservedHostKey(
                keyType: 'ssh-ed25519',
                fingerprint: 'SHA256:fakefingerprint',
              ),
            ),
            session.session,
          ],
        );
        final ProviderContainer container = _container(starter);
        addTearDown(container.dispose);
        final ActiveConnectionController controller = container.read(
          activeConnectionProvider.notifier,
        );

        await controller.connectProfile(_profile(id: 'profile-1'));
        final HostKeyApprovalRequest request = container
            .read(activeConnectionProvider)
            .hostKeyApproval!;

        await controller.approvePendingHostKey(request);

        final ActiveConnectionState state = container.read(
          activeConnectionProvider,
        );
        expect(state.status, ActiveConnectionStatus.connected);
        expect(starter.acceptedHostKeys, hasLength(1));
        expect(starter.connectedProfiles, hasLength(2));
        expect(starter.acceptedHostKeys.single.keyType, 'ssh-ed25519');
      },
    );

    test(
      'deduplicates pending host-key approvals and preserves a newer connection state',
      () async {
        final Completer<void> acceptanceCompleter = Completer<void>();
        final _FakeConnectionSession replacementSession =
            _FakeConnectionSession();
        final _FakeConnectionStarter starter = _FakeConnectionStarter(
          outcomes: <Object>[
            const SshConnectionException(
              kind: SshConnectionFailureKind.hostKeyNeedsApproval,
              hostKey: SshObservedHostKey(
                keyType: 'ssh-ed25519',
                fingerprint: 'SHA256:fakefingerprint',
              ),
            ),
            replacementSession.session,
          ],
          acceptanceCompleter: acceptanceCompleter,
        );
        final ProviderContainer container = _container(starter);
        addTearDown(container.dispose);
        final ActiveConnectionController controller = container.read(
          activeConnectionProvider.notifier,
        );
        final ConnectionProfile pendingProfile = _profile(id: 'profile-1');
        final ConnectionProfile replacementProfile = _profile(id: 'profile-2');

        await controller.connectProfile(pendingProfile);
        final HostKeyApprovalRequest request = container
            .read(activeConnectionProvider)
            .hostKeyApproval!;

        final Future<void> firstApproval = controller.approvePendingHostKey(
          request,
        );
        final Future<void> duplicateApproval = controller.approvePendingHostKey(
          request,
        );

        expect(starter.acceptedHostKeys, hasLength(1));
        expect(
          container.read(activeConnectionProvider).status,
          ActiveConnectionStatus.connecting,
        );

        await controller.connectProfile(replacementProfile);
        acceptanceCompleter.complete();
        await Future.wait<void>(<Future<void>>[
          firstApproval,
          duplicateApproval,
        ]);

        final ActiveConnectionState state = container.read(
          activeConnectionProvider,
        );
        expect(starter.acceptedHostKeys, hasLength(1));
        expect(starter.connectedProfiles, <ConnectionProfile>[
          pendingProfile,
          replacementProfile,
        ]);
        expect(state.status, ActiveConnectionStatus.connected);
        expect(state.selectedProfileId, replacementProfile.id);
        expect(
          state.execClient,
          same(replacementSession.connection.execClient),
        );
      },
    );

    test(
      'ignores stale host key approvals without persistence or reconnect',
      () async {
        final _FakeConnectionStarter starter = _FakeConnectionStarter(
          outcomes: <Object>[
            const SshConnectionException(
              kind: SshConnectionFailureKind.hostKeyNeedsApproval,
              hostKey: SshObservedHostKey(
                keyType: 'ssh-ed25519',
                fingerprint: 'SHA256:fakefingerprint',
              ),
            ),
          ],
        );
        final ProviderContainer container = _container(starter);
        addTearDown(container.dispose);
        final ActiveConnectionController controller = container.read(
          activeConnectionProvider.notifier,
        );

        await controller.connectProfile(_profile(id: 'profile-1'));
        await controller.approvePendingHostKey(
          const HostKeyApprovalRequest(
            profileId: 'profile-1',
            profileLabel: 'MacBook',
            keyType: 'ssh-ed25519',
            fingerprint: 'SHA256:otherfingerprint',
          ),
        );

        final ActiveConnectionState state = container.read(
          activeConnectionProvider,
        );
        expect(state.status, ActiveConnectionStatus.hostKeyNeedsApproval);
        expect(starter.acceptedHostKeys, isEmpty);
        expect(starter.connectedProfiles, hasLength(1));
      },
    );

    test(
      'rejects host key approvals with a mismatched profile label',
      () async {
        final _FakeConnectionStarter starter = _FakeConnectionStarter(
          outcomes: <Object>[
            const SshConnectionException(
              kind: SshConnectionFailureKind.hostKeyNeedsApproval,
              hostKey: SshObservedHostKey(
                keyType: 'ssh-ed25519',
                fingerprint: 'SHA256:fakefingerprint',
              ),
            ),
          ],
        );
        final ProviderContainer container = _container(starter);
        addTearDown(container.dispose);
        final ActiveConnectionController controller = container.read(
          activeConnectionProvider.notifier,
        );

        await controller.connectProfile(_profile(id: 'profile-1'));
        await controller.approvePendingHostKey(
          const HostKeyApprovalRequest(
            profileId: 'profile-1',
            profileLabel: 'Renamed target',
            keyType: 'ssh-ed25519',
            fingerprint: 'SHA256:fakefingerprint',
          ),
        );

        final ActiveConnectionState state = container.read(
          activeConnectionProvider,
        );
        expect(state.status, ActiveConnectionStatus.hostKeyNeedsApproval);
        expect(starter.acceptedHostKeys, isEmpty);
        expect(starter.connectedProfiles, hasLength(1));
      },
    );

    test('closes previous sessions before replacing and on dispose', () async {
      final _FakeConnectionSession firstSession = _FakeConnectionSession();
      final _FakeConnectionSession secondSession = _FakeConnectionSession();
      final _FakeConnectionStarter starter = _FakeConnectionStarter(
        outcomes: <Object>[firstSession.session, secondSession.session],
      );
      final ProviderContainer container = _container(starter);
      final ActiveConnectionController controller = container.read(
        activeConnectionProvider.notifier,
      );

      await controller.connectProfile(_profile(id: 'profile-1'));
      await controller.connectProfile(_profile(id: 'profile-2'));

      expect(firstSession.connection.closed, isTrue);
      expect(secondSession.connection.closed, isFalse);

      container.dispose();

      expect(secondSession.connection.closed, isTrue);
    });

    test('closes a late returned session after provider disposal', () async {
      final _PendingConnectionStarter starter = _PendingConnectionStarter();
      final ProviderContainer container = _container(starter);
      final ActiveConnectionController controller = container.read(
        activeConnectionProvider.notifier,
      );

      final Future<void> connectFuture = controller.connectProfile(
        _profile(id: 'profile-1'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        container.read(activeConnectionProvider).status,
        ActiveConnectionStatus.connecting,
      );

      final _FakeConnectionSession lateSession = _FakeConnectionSession();
      container.dispose();
      starter.complete(lateSession.session);
      await connectFuture;

      expect(lateSession.connection.closed, isTrue);
    });

    test(
      'recovers a profile through the starter and publishes fresh clients',
      () async {
        final _FakeConnectionSession staleSession = _FakeConnectionSession();
        final _FakeConnectionSession recoveredSession =
            _FakeConnectionSession();
        final _FakeConnectionStarter starter = _FakeConnectionStarter(
          outcomes: <Object>[staleSession.session, recoveredSession.session],
        );
        final ProviderContainer container = _container(starter);
        addTearDown(container.dispose);
        final ActiveConnectionController controller = container.read(
          activeConnectionProvider.notifier,
        );
        final ConnectionProfile profile = _profile(id: 'profile-1');

        await controller.connectProfile(profile);
        final ActiveConnectionRecoveryOutcome outcome = await controller
            .recoverProfile(profile);

        final ActiveConnectionState state = container.read(
          activeConnectionProvider,
        );
        expect(outcome, ActiveConnectionRecoveryOutcome.connected);
        expect(staleSession.connection.closed, isTrue);
        expect(state.status, ActiveConnectionStatus.connected);
        expect(state.execClient, same(recoveredSession.connection.execClient));
        expect(
          state.interactiveClient,
          same(recoveredSession.connection.interactiveClient),
        );
        expect(starter.connectedProfiles, <ConnectionProfile>[
          profile,
          profile,
        ]);
      },
    );

    test(
      'coalesces duplicate recovery calls and closes stale results',
      () async {
        final _QueuedConnectionStarter starter = _QueuedConnectionStarter();
        final ProviderContainer container = _container(starter);
        addTearDown(container.dispose);
        final ActiveConnectionController controller = container.read(
          activeConnectionProvider.notifier,
        );
        final ConnectionProfile profile = _profile(id: 'profile-1');

        final Future<ActiveConnectionRecoveryOutcome> firstRecovery = controller
            .recoverProfile(profile);
        await Future<void>.delayed(Duration.zero);
        final Future<ActiveConnectionRecoveryOutcome> secondRecovery =
            controller.recoverProfile(profile);
        await Future<void>.delayed(Duration.zero);

        final _FakeConnectionSession staleResult = _FakeConnectionSession();
        starter.complete(0, staleResult.session);
        expect(await firstRecovery, ActiveConnectionRecoveryOutcome.superseded);
        expect(staleResult.connection.closed, isTrue);

        final _FakeConnectionSession currentResult = _FakeConnectionSession();
        starter.complete(1, currentResult.session);
        expect(await secondRecovery, ActiveConnectionRecoveryOutcome.connected);
        expect(
          container.read(activeConnectionProvider).execClient,
          same(currentResult.connection.execClient),
        );
      },
    );

    test(
      'supersedes recovery after disconnect or profile replacement',
      () async {
        final _QueuedConnectionStarter starter = _QueuedConnectionStarter();
        final ProviderContainer container = _container(starter);
        addTearDown(container.dispose);
        final ActiveConnectionController controller = container.read(
          activeConnectionProvider.notifier,
        );
        final ConnectionProfile firstProfile = _profile(id: 'profile-1');
        final ConnectionProfile replacementProfile = _profile(id: 'profile-2');

        final Future<ActiveConnectionRecoveryOutcome> disconnectedRecovery =
            controller.recoverProfile(firstProfile);
        await Future<void>.delayed(Duration.zero);
        await controller.disconnect();
        final _FakeConnectionSession disconnectedResult =
            _FakeConnectionSession();
        starter.complete(0, disconnectedResult.session);
        expect(
          await disconnectedRecovery,
          ActiveConnectionRecoveryOutcome.superseded,
        );
        expect(disconnectedResult.connection.closed, isTrue);

        final Future<ActiveConnectionRecoveryOutcome> replacedRecovery =
            controller.recoverProfile(firstProfile);
        await Future<void>.delayed(Duration.zero);
        final Future<void> replacementConnect = controller.connectProfile(
          replacementProfile,
        );
        await Future<void>.delayed(Duration.zero);
        final _FakeConnectionSession replacedResult = _FakeConnectionSession();
        starter.complete(1, replacedResult.session);
        expect(
          await replacedRecovery,
          ActiveConnectionRecoveryOutcome.superseded,
        );
        expect(replacedResult.connection.closed, isTrue);

        final _FakeConnectionSession replacementResult =
            _FakeConnectionSession();
        starter.complete(2, replacementResult.session);
        await replacementConnect;
        final ActiveConnectionState state = container.read(
          activeConnectionProvider,
        );
        expect(state.selectedProfileId, replacementProfile.id);
        expect(state.execClient, same(replacementResult.connection.execClient));
      },
    );

    test('requires explicit host-key approval during recovery', () async {
      final _FakeConnectionStarter starter = _FakeConnectionStarter(
        outcomes: <Object>[
          const SshConnectionException(
            kind: SshConnectionFailureKind.hostKeyNeedsApproval,
            hostKey: SshObservedHostKey(
              keyType: 'ssh-ed25519',
              fingerprint: 'SHA256:changedfingerprint',
            ),
          ),
        ],
      );
      final ProviderContainer container = _container(starter);
      addTearDown(container.dispose);
      final ActiveConnectionRecoveryOutcome outcome = await container
          .read(activeConnectionProvider.notifier)
          .recoverProfile(_profile(id: 'profile-1'));

      final ActiveConnectionState state = container.read(
        activeConnectionProvider,
      );
      expect(outcome, ActiveConnectionRecoveryOutcome.hostKeyApprovalRequired);
      expect(state.status, ActiveConnectionStatus.hostKeyNeedsApproval);
      expect(starter.acceptedHostKeys, isEmpty);
      expect(outcome.toString(), isNot(contains('192.168.1.20')));
      expect(outcome.toString(), isNot(contains('teleuser')));
      expect(outcome.toString(), isNot(contains('MacBook')));
    });

    test(
      'rejects invalid targets before credentials during recovery',
      () async {
        final _RecordingCredentialResolver credentialResolver =
            _RecordingCredentialResolver();
        final SshLifecycleConnectionSessionStarter starter = _lifecycleStarter(
          credentialResolver: credentialResolver,
        );
        final ProviderContainer container = _container(starter);
        addTearDown(container.dispose);

        final ActiveConnectionRecoveryOutcome outcome = await container
            .read(activeConnectionProvider.notifier)
            .recoverProfile(
              _profile(id: 'profile-1', host: 'ssh://shell.example'),
            );

        expect(outcome, ActiveConnectionRecoveryOutcome.targetRejected);
        expect(credentialResolver.resolveCount, 0);
      },
    );

    test('maps recovery failures to safe outcomes', () async {
      final _FakeConnectionStarter starter = _FakeConnectionStarter(
        outcomes: <Object>[
          const ActiveConnectionException(
            kind: ActiveConnectionFailureKind.targetRejected,
          ),
          const SshConnectionException(
            kind: SshConnectionFailureKind.authenticationFailed,
          ),
          StateError('unsafe failure details'),
        ],
      );
      final ProviderContainer container = _container(starter);
      addTearDown(container.dispose);
      final ActiveConnectionController controller = container.read(
        activeConnectionProvider.notifier,
      );
      final ConnectionProfile profile = _profile(id: 'profile-1');

      expect(
        await controller.recoverProfile(profile),
        ActiveConnectionRecoveryOutcome.targetRejected,
      );
      final ActiveConnectionRecoveryOutcome authenticationOutcome =
          await controller.recoverProfile(profile);

      expect(
        authenticationOutcome,
        ActiveConnectionRecoveryOutcome.authenticationFailed,
      );
      expect(
        container.read(activeConnectionProvider).failureKind,
        ActiveConnectionFailureKind.authenticationFailed,
      );
      final ActiveConnectionRecoveryOutcome unknownOutcome = await controller
          .recoverProfile(profile);

      expect(unknownOutcome, ActiveConnectionRecoveryOutcome.failed);
      expect(
        container.read(activeConnectionProvider).failureKind,
        ActiveConnectionFailureKind.unknown,
      );
      expect(authenticationOutcome.toString(), isNot(contains('192.168.1.20')));
      expect(authenticationOutcome.toString(), isNot(contains('teleuser')));
      expect(authenticationOutcome.toString(), isNot(contains('MacBook')));
    });
  });

  group('SshConnectionProfileCredentialResolver', () {
    test(
      'resolves private-key profiles through the credential provider',
      () async {
        const String privateKeyReference =
            '$telemuxPrivateKeyCredentialReferencePrefix.profile-1';
        const String passphraseReference =
            '$telemuxPrivateKeyPassphraseCredentialReferencePrefix.profile-1';
        final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore(
          values: <String, String>{
            privateKeyReference: 'PRIVATE KEY CONTENT',
            passphraseReference: 'key passphrase',
          },
        );
        final _RecordingKeyPairParser parser = _RecordingKeyPairParser();
        final SshConnectionProfileCredentialResolver resolver =
            SshConnectionProfileCredentialResolver(
              credentialProvider: SshCredentialProvider(
                valueStore: valueStore,
                keyPairParser: parser.parse,
              ),
            );

        await expectLater(
          resolver.resolve(
            _profile(
              id: 'profile-1',
              authMethod: ConnectionProfileAuthMethod.privateKey,
              credentialReference: privateKeyReference,
            ),
          ),
          throwsA(
            isA<SshCredentialException>().having(
              (SshCredentialException error) => error.kind,
              'kind',
              SshCredentialFailureKind.emptyKeyPairList,
            ),
          ),
        );

        expect(valueStore.readKeys, <String>[
          privateKeyReference,
          passphraseReference,
        ]);
        expect(parser.privateKeyPem, 'PRIVATE KEY CONTENT');
        expect(parser.passphrase, 'key passphrase');
      },
    );
  });

  group('SshLifecycleConnectionSessionStarter target resolution', () {
    test(
      'rejects unresolved or URI targets before credential resolution',
      () async {
        for (final String host in <String>[
          'ssh://shell.example',
          'shell.example',
        ]) {
          final _RecordingCredentialResolver credentialResolver =
              _RecordingCredentialResolver();
          final SshLifecycleConnectionSessionStarter starter =
              _lifecycleStarter(credentialResolver: credentialResolver);

          final ActiveConnectionException error = await _captureActiveFailure(
            starter.connect(_profile(id: 'profile-1', host: host)),
          );

          expect(error.kind, ActiveConnectionFailureKind.targetRejected);
          expect(credentialResolver.resolveCount, 0);
        }
      },
    );

    test(
      'rejects invalid profile fields before credential resolution',
      () async {
        final List<ConnectionProfile> profiles = <ConnectionProfile>[
          _profile(id: 'empty-host', host: ' '),
          _profile(id: 'invalid-port', port: 0),
          _profile(id: 'empty-user', username: ' '),
        ];

        for (final ConnectionProfile profile in profiles) {
          final _RecordingCredentialResolver credentialResolver =
              _RecordingCredentialResolver();
          final SshLifecycleConnectionSessionStarter starter =
              _lifecycleStarter(credentialResolver: credentialResolver);

          final ActiveConnectionException error = await _captureActiveFailure(
            starter.connect(profile),
          );

          expect(error.kind, ActiveConnectionFailureKind.invalidOptions);
          expect(credentialResolver.resolveCount, 0);
        }
      },
    );

    test('resolves credentials for public IP targets', () async {
      final _RecordingCredentialResolver credentialResolver =
          _RecordingCredentialResolver();
      final _FakeBackend backend = _FakeBackend();
      final SshLifecycleConnectionSessionStarter starter = _lifecycleStarter(
        credentialResolver: credentialResolver,
        backend: backend,
        trustStore: _trustedStore(host: '8.8.8.8'),
      );

      final SshConnectionSession session = await starter.connect(
        _profile(id: 'profile-1', host: '8.8.8.8'),
      );

      expect(credentialResolver.resolveCount, 1);
      expect(backend.connectCount, 1);
      expect(session.execClient, same(backend.connection.execClient));

      await session.close();
    });

    test(
      'resolves a hostname once before credentials and reaches backend',
      () async {
        final List<String> events = <String>[];
        final _RecordingCredentialResolver credentialResolver =
            _RecordingCredentialResolver(events: events);
        final _FakeBackend backend = _FakeBackend();
        final _FakeAddressResolver addressResolver = _FakeAddressResolver(
          addresses: <InternetAddress>[InternetAddress('203.0.113.60')],
          events: events,
        );
        final SshLifecycleConnectionSessionStarter starter = _lifecycleStarter(
          credentialResolver: credentialResolver,
          backend: backend,
          addressResolver: addressResolver,
          trustStore: _trustedStore(host: 'shell.example'),
        );

        final SshConnectionSession session = await starter.connect(
          _profile(id: 'profile-1', host: 'SHELL.example'),
        );

        expect(addressResolver.requestedHosts, <String>['shell.example']);
        expect(events, <String>['target', 'resolve']);
        expect(credentialResolver.resolveCount, 1);
        expect(backend.connectCount, 1);
        await session.close();
      },
    );

    test('checks private-key host keys before credential resolution', () async {
      final List<String> events = <String>[];
      final _RecordingCredentialResolver credentialResolver =
          _RecordingCredentialResolver(events: events);
      final _FakeBackend backend = _FakeBackend(events: events);
      final SshLifecycleConnectionSessionStarter starter = _lifecycleStarter(
        credentialResolver: credentialResolver,
        backend: backend,
      );

      final SshConnectionException error = await _captureConnectionFailure(
        starter.connect(
          _profile(
            id: 'profile-1',
            authMethod: ConnectionProfileAuthMethod.privateKey,
            credentialReference: _privateKeyReference('profile-1'),
          ),
        ),
      );

      expect(error.kind, SshConnectionFailureKind.hostKeyNeedsApproval);
      expect(credentialResolver.resolveCount, 0);
      expect(backend.connectCount, 1);
      expect(backend.connection.closed, isTrue);
      expect(events, <String>['connect']);
    });

    test(
      'resolves private-key credentials after a trusted host-key check',
      () async {
        final List<String> events = <String>[];
        final _RecordingCredentialResolver credentialResolver =
            _RecordingCredentialResolver(events: events);
        final _FakeBackend backend = _FakeBackend(events: events);
        final SshLifecycleConnectionSessionStarter starter = _lifecycleStarter(
          credentialResolver: credentialResolver,
          backend: backend,
          trustStore: _trustedStore(host: '192.168.1.20'),
        );

        final SshConnectionSession session = await starter.connect(
          _profile(
            id: 'profile-1',
            authMethod: ConnectionProfileAuthMethod.privateKey,
            credentialReference: _privateKeyReference('profile-1'),
          ),
        );

        expect(credentialResolver.resolveCount, 1);
        expect(backend.connectCount, 2);
        expect(events, <String>['connect', 'resolve', 'connect']);
        expect(session.execClient, same(backend.connection.execClient));

        await session.close();
      },
    );

    test(
      'honours an approval pinned under an awkwardly spelled profile host',
      () async {
        final _RecordingCredentialResolver credentialResolver =
            _RecordingCredentialResolver();
        final _FakeBackend backend = _FakeBackend();
        final SshLifecycleConnectionSessionStarter starter = _lifecycleStarter(
          credentialResolver: credentialResolver,
          backend: backend,
          addressResolver: _FakeAddressResolver(
            addresses: <InternetAddress>[InternetAddress('203.0.113.60')],
          ),
        );
        final ConnectionProfile profile = _profile(
          id: 'profile-1',
          host: 'HOST.local.',
        );

        final SshConnectionException firstAttempt =
            await _captureConnectionFailure(starter.connect(profile));

        expect(
          firstAttempt.kind,
          SshConnectionFailureKind.hostKeyNeedsApproval,
        );

        await starter.acceptHostKey(
          profile: profile,
          hostKey: const HostKeyApprovalRequest(
            profileId: 'profile-1',
            profileLabel: 'MacBook',
            keyType: _FakeBackend.keyType,
            fingerprint: _FakeBackend.fingerprint,
          ),
        );

        // Approval pins under the raw profile host while verification looks the
        // pin up under the resolver-canonical host. Unless both spellings
        // collapse to the same key, the pin lands where it is never read and
        // this reconnect asks for approval again — forever, which silently
        // degrades trust to approve-every-time and can never reject a changed
        // key.
        final SshConnectionSession session = await starter.connect(profile);

        expect(session.execClient, same(backend.connection.execClient));

        await session.close();
      },
    );

    test(
      'maps credential failures to matching active failure kinds',
      () async {
        const Map<SshCredentialFailureKind, ActiveConnectionFailureKind>
        expectations =
            <SshCredentialFailureKind, ActiveConnectionFailureKind>{
              SshCredentialFailureKind.unlockRequired:
                  ActiveConnectionFailureKind.credentialUnlockRequired,
              SshCredentialFailureKind.unlockInvalidated:
                  ActiveConnectionFailureKind.credentialUnlockInvalidated,
              SshCredentialFailureKind.keyMaterialInvalid:
                  ActiveConnectionFailureKind.credentialKeyMaterialInvalid,
              SshCredentialFailureKind.readFailed:
                  ActiveConnectionFailureKind.credentialResolutionFailed,
            };

        for (final MapEntry<
          SshCredentialFailureKind,
          ActiveConnectionFailureKind
        >
        expectation in expectations.entries) {
          final SshLifecycleConnectionSessionStarter starter = _lifecycleStarter(
            credentialResolver: _ThrowingCredentialResolver(
              SshCredentialException(kind: expectation.key),
            ),
          );

          final ActiveConnectionException error = await _captureActiveFailure(
            starter.connect(_profile(id: 'profile-1', host: '8.8.8.8')),
          );

          expect(error.kind, expectation.value);
        }
      },
    );
  });
}

ProviderContainer _container(ConnectionSessionStarter starter) {
  return ProviderContainer(
    overrides: [
      activeConnectionStarterProvider.overrideWith((Ref ref) {
        return starter;
      }),
    ],
  );
}

ConnectionProfile _profile({
  required String id,
  ConnectionProfileAuthMethod authMethod = ConnectionProfileAuthMethod.password,
  String? credentialReference,
  String host = '192.168.1.20',
  int port = 22,
  String username = 'teleuser',
}) {
  return ConnectionProfile(
    id: id,
    displayName: 'MacBook',
    host: host,
    port: port,
    username: username,
    authMethod: authMethod,
    credentialReference: credentialReference ?? 'ssh.password.$id',
  );
}

Future<ActiveConnectionException> _captureActiveFailure(
  Future<SshConnectionSession> future,
) async {
  try {
    await future;
  } on ActiveConnectionException catch (error) {
    return error;
  }

  fail('Expected ActiveConnectionException');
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

String _privateKeyReference(String id) {
  return '$telemuxPrivateKeyCredentialReferencePrefix.$id';
}

SshLifecycleConnectionSessionStarter _lifecycleStarter({
  required ConnectionCredentialResolver credentialResolver,
  _FakeBackend? backend,
  HostKeyTrustStore? trustStore,
  _FakeAddressResolver? addressResolver,
}) {
  final SshTargetResolver targetResolver = SshTargetResolver(
    addressResolver: addressResolver ?? _FakeAddressResolver(),
  );

  return SshLifecycleConnectionSessionStarter(
    credentialResolver: credentialResolver,
    hostKeyTrustRepository: _FakeHostKeyTrustRepository(
      trustStore: trustStore ?? HostKeyTrustStore(),
    ),
    targetResolver: targetResolver,
    lifecycleFactory: (HostKeyTrustStore trustStore) {
      return SshConnectionLifecycle(
        targetResolver: targetResolver,
        hostKeyTrustStore: trustStore,
        backend: backend ?? _FakeBackend(),
      );
    },
  );
}

HostKeyTrustStore _trustedStore({required String host}) {
  return HostKeyTrustStore()..accept(
    host: host,
    port: 22,
    keyType: _FakeBackend.keyType,
    fingerprint: _FakeBackend.fingerprint,
  );
}

final class _FakeConnectionStarter implements ConnectionSessionStarter {
  _FakeConnectionStarter({
    required List<Object> outcomes,
    this.acceptanceCompleter,
  }) : _outcomes = List<Object>.of(outcomes);

  final List<Object> _outcomes;
  final Completer<void>? acceptanceCompleter;
  final List<ConnectionProfile> connectedProfiles = <ConnectionProfile>[];
  final List<HostKeyApprovalRequest> acceptedHostKeys =
      <HostKeyApprovalRequest>[];

  @override
  Future<SshConnectionSession> connect(ConnectionProfile profile) async {
    connectedProfiles.add(profile);
    if (_outcomes.isEmpty) {
      throw StateError('unexpected connection attempt');
    }

    final Object outcome = _outcomes.removeAt(0);
    if (outcome is SshConnectionSession) {
      return outcome;
    }

    throw outcome;
  }

  @override
  Future<void> acceptHostKey({
    required ConnectionProfile profile,
    required HostKeyApprovalRequest hostKey,
  }) {
    acceptedHostKeys.add(hostKey);
    return acceptanceCompleter?.future ?? Future<void>.value();
  }
}

final class _PendingConnectionStarter implements ConnectionSessionStarter {
  final Completer<SshConnectionSession> _completer =
      Completer<SshConnectionSession>();

  void complete(SshConnectionSession session) {
    _completer.complete(session);
  }

  @override
  Future<SshConnectionSession> connect(ConnectionProfile profile) {
    return _completer.future;
  }

  @override
  Future<void> acceptHostKey({
    required ConnectionProfile profile,
    required HostKeyApprovalRequest hostKey,
  }) async {}
}

final class _QueuedConnectionStarter implements ConnectionSessionStarter {
  final List<Completer<SshConnectionSession>> _connectionCompleters =
      <Completer<SshConnectionSession>>[];

  void complete(int index, SshConnectionSession session) {
    _connectionCompleters[index].complete(session);
  }

  @override
  Future<SshConnectionSession> connect(ConnectionProfile profile) {
    final Completer<SshConnectionSession> completer =
        Completer<SshConnectionSession>();
    _connectionCompleters.add(completer);
    return completer.future;
  }

  @override
  Future<void> acceptHostKey({
    required ConnectionProfile profile,
    required HostKeyApprovalRequest hostKey,
  }) async {}
}

final class _RecordingCredentialResolver
    implements ConnectionCredentialResolver {
  _RecordingCredentialResolver({List<String>? events}) : _events = events;

  final List<String>? _events;
  int resolveCount = 0;

  @override
  Future<SshAuthOptions> resolve(ConnectionProfile profile) async {
    resolveCount += 1;
    _events?.add('resolve');

    return SshPasswordAuthOptions(passwordProvider: () => 'placeholder');
  }
}

final class _ThrowingCredentialResolver implements ConnectionCredentialResolver {
  _ThrowingCredentialResolver(this._error);

  final Object _error;

  @override
  Future<SshAuthOptions> resolve(ConnectionProfile profile) async {
    throw _error;
  }
}

final class _FakeHostKeyTrustRepository implements HostKeyTrustRepository {
  _FakeHostKeyTrustRepository({required HostKeyTrustStore trustStore})
    : _trustStore = trustStore;

  final HostKeyTrustStore _trustStore;

  @override
  Future<HostKeyTrustStore> load() async {
    return _trustStore;
  }

  @override
  Future<void> save(HostKeyTrustStore store) async {}

  @override
  Future<void> clear() async {}

  @override
  Future<void> forgetHost({required String host, required int port}) async {
    _trustStore.removeTarget(host: host, port: port);
  }
}

final class _FakeAddressResolver implements SshTargetAddressResolver {
  _FakeAddressResolver({List<InternetAddress>? addresses, List<String>? events})
    : _addresses = addresses,
      _events = events;

  final List<InternetAddress>? _addresses;
  final List<String>? _events;
  final List<String> requestedHosts = <String>[];

  @override
  Future<List<InternetAddress>> resolve(String host) async {
    requestedHosts.add(host);
    _events?.add('target');
    final List<InternetAddress>? addresses = _addresses;
    if (addresses == null) {
      throw StateError('unexpected DNS resolution');
    }

    return addresses;
  }
}

final class _FakeConnectionSession {
  _FakeConnectionSession() : connection = _FakeBackendConnection();

  final _FakeBackendConnection connection;

  SshConnectionSession get session {
    return SshConnectionSession(connection);
  }
}

final class _FakeBackendConnection implements SshBackendConnection {
  @override
  final _FakeExecClient execClient = _FakeExecClient();
  @override
  final _FakeInteractiveClient interactiveClient = _FakeInteractiveClient();
  bool closed = false;

  @override
  Future<void> get authenticated async {}

  @override
  Future<void> close() async {
    closed = true;
  }
}

final class _FakeBackend implements SshConnectionBackend {
  _FakeBackend({List<String>? events}) : _events = events;

  static const String keyType = 'ssh-ed25519';
  static const String fingerprint = 'SHA256:fakefingerprint';

  final List<String>? _events;
  late _FakeLifecycleConnection connection;
  int connectCount = 0;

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
    _events?.add('connect');
    connection = _FakeLifecycleConnection(onVerifyHostKey: onVerifyHostKey);

    return connection;
  }
}

final class _FakeLifecycleConnection implements SshBackendConnection {
  _FakeLifecycleConnection({required this.onVerifyHostKey});

  final SshHostKeyVerifier onVerifyHostKey;
  @override
  final _FakeExecClient execClient = _FakeExecClient();
  @override
  final _FakeInteractiveClient interactiveClient = _FakeInteractiveClient();
  bool closed = false;

  @override
  Future<void> get authenticated async {
    final bool accepted = await onVerifyHostKey(
      _FakeBackend.keyType,
      _FakeBackend.fingerprint,
    );

    if (!accepted) {
      throw StateError('host key rejected');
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

// A connected session carries this alongside the exec client; the tests only
// assert identity/equality, so opening a stream is never exercised.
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

final class _FakeSensitiveValueStore implements SensitiveValueStore {
  _FakeSensitiveValueStore({required Map<String, String> values})
    : _values = Map<String, String>.of(values);

  final Map<String, String> _values;
  final List<String> readKeys = <String>[];

  @override
  Future<String?> read(String key) async {
    readKeys.add(key);
    return _values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

final class _RecordingKeyPairParser {
  String? privateKeyPem;
  String? passphrase;

  List<SSHKeyPair> parse(String privateKeyPem, String? passphrase) {
    this.privateKeyPem = privateKeyPem;
    this.passphrase = passphrase;

    return <SSHKeyPair>[];
  }
}
