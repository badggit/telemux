import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/app_version.dart';
import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/providers/active_connection_provider.dart';
import 'package:telemux/providers/app_authentication_provider.dart';
import 'package:telemux/providers/connection_profiles_provider.dart';
import 'package:telemux/providers/credential_enrollment_provider.dart';
import 'package:telemux/providers/credential_invalidation_provider.dart';
import 'package:telemux/providers/sensitive_value_store_provider.dart';
import 'package:telemux/screens/connections/connection_profiles_screen.dart';
import 'package:telemux/screens/settings/terminal_settings_screen.dart';
import 'package:telemux/services/connections/connection_profile_codec.dart';
import 'package:telemux/services/connections/connection_profile_repository.dart';
import 'package:telemux/services/connections/connection_profile_validator.dart';
import 'package:telemux/services/connections/secure_connection_profile_repository.dart';
import 'package:telemux/services/security/biometric_dek_manager.dart';
import 'package:telemux/services/security/biometric_key_channel.dart';
import 'package:telemux/services/security/device_authentication.dart';
import 'package:telemux/services/security/flutter_secure_storage_adapter.dart';
import 'package:telemux/services/security/host_key_trust_codec.dart';
import 'package:telemux/services/security/host_key_trust_repository.dart';
import 'package:telemux/services/security/host_key_trust_store.dart';
import 'package:telemux/services/security/sensitive_value_store.dart';
import 'package:telemux/services/ssh/credential_reference_generator.dart';
import 'package:telemux/services/ssh/ssh_connection_lifecycle.dart';
import 'package:telemux/services/ssh/ssh_exec_client.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';
import 'package:telemux/widgets/connections/credentials_invalidated_banner.dart';
import 'package:telemux/widgets/connections/delete_connection_confirmation_dialog.dart';
import 'package:telemux/widgets/ssh/host_key_approval_sheet.dart';

void main() {
  group('ConnectionProfilesScreen password enrollment', () {
    testWidgets('uses neutral SSH connection labels', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _app(
          profiles: const <ConnectionProfile>[],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
        ),
      );
      await tester.pump();

      expect(find.byTooltip('Add SSH connection'), findsOneWidget);
      expect(find.text('Add connection'), findsOneWidget);
      expect(find.text('No saved connections'), findsOneWidget);
      expect(find.text('No saved local targets'), findsNothing);

      await tester.tap(find.byTooltip('Add SSH connection'));
      await tester.pumpAndSettle();

      expect(find.text('Add SSH connection'), findsOneWidget);
      expect(find.text('Add local target'), findsNothing);
    });

    testWidgets('shows the credential encryption note on the form', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _app(
          profiles: const <ConnectionProfile>[],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
        ),
      );
      await tester.pump();

      await _openProfileForm(tester);

      expect(
        find.text('Passwords and keys are stored encrypted on this device.'),
        findsOneWidget,
      );
    });

    testWidgets('saves public IPv4 and FQDN SSH targets through the form', (
      WidgetTester tester,
    ) async {
      final _FakeConnectionProfileRepository repository =
          _FakeConnectionProfileRepository(const <ConnectionProfile>[]);
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();

      await tester.pumpWidget(
        _app(
          profiles: const <ConnectionProfile>[],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          repository: repository,
          valueStore: valueStore,
        ),
      );
      await tester.pump();

      await _openProfileForm(tester);
      await _enterPasswordProfileWithHost(
        tester,
        displayName: 'Public IPv4',
        host: '203.0.113.42',
        password: 'ipv4-password',
      );
      await _saveProfileForm(tester);

      expect(find.text('Public IPv4'), findsOneWidget);
      expect(find.text('No saved connections'), findsNothing);

      await _openProfileForm(tester);
      await _enterPasswordProfileWithHost(
        tester,
        displayName: 'FQDN host',
        host: 'terminal.example.test',
        password: 'fqdn-password',
      );
      await _saveProfileForm(tester);

      expect(find.text('FQDN host'), findsOneWidget);
      expect(
        repository.savedDrafts
            .map((ConnectionProfileDraft draft) => draft.host)
            .toList(),
        <String>['203.0.113.42', 'terminal.example.test'],
      );
      expect(valueStore.writes, hasLength(2));
      expect(find.textContaining('ipv4-password'), findsNothing);
      expect(find.textContaining('fqdn-password'), findsNothing);
    });

    testWidgets('enrolls password before saving profile', (
      WidgetTester tester,
    ) async {
      final _FakeConnectionProfileRepository repository =
          _FakeConnectionProfileRepository(const <ConnectionProfile>[]);
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();

      await tester.pumpWidget(
        _app(
          profiles: const <ConnectionProfile>[],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          repository: repository,
          valueStore: valueStore,
        ),
      );
      await tester.pump();

      await _openProfileForm(tester);
      await _enterPasswordProfile(tester, password: 'test-password');
      await _saveProfileForm(tester);

      expect(valueStore.writes, hasLength(1));
      expect(valueStore.writes.single.value, 'test-password');
      expect(repository.savedDrafts, hasLength(1));
      expect(
        repository.savedDrafts.single.credentialReference,
        valueStore.writes.single.key,
      );
      expect(find.text('Office Mac'), findsOneWidget);
      expect(find.text('test-password'), findsNothing);
      expect(find.textContaining('test-password'), findsNothing);
    });

    testWidgets('does not enroll a blank password', (
      WidgetTester tester,
    ) async {
      final _FakeConnectionProfileRepository repository =
          _FakeConnectionProfileRepository(const <ConnectionProfile>[]);
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();

      await tester.pumpWidget(
        _app(
          profiles: const <ConnectionProfile>[],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          repository: repository,
          valueStore: valueStore,
        ),
      );
      await tester.pump();

      await _openProfileForm(tester);
      await _enterRequiredProfileFields(tester);
      await _saveProfileForm(tester);

      expect(find.text('Password is required'), findsOneWidget);
      expect(valueStore.writes, isEmpty);
      expect(repository.savedDrafts, isEmpty);
    });

    testWidgets('cleans up enrolled password when profile save fails', (
      WidgetTester tester,
    ) async {
      final _FakeConnectionProfileRepository repository =
          _FakeConnectionProfileRepository(
            const <ConnectionProfile>[],
            failSaves: true,
          );
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();

      await tester.pumpWidget(
        _app(
          profiles: const <ConnectionProfile>[],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          repository: repository,
          valueStore: valueStore,
        ),
      );
      await tester.pump();

      await _openProfileForm(tester);
      await _enterPasswordProfile(tester, password: 'cleanup-password');
      await _saveProfileForm(tester);

      expect(valueStore.writes, hasLength(1));
      expect(valueStore.deletedKeys, <String>[valueStore.writes.single.key]);
      expect(find.text('Profile could not be saved'), findsOneWidget);
      expect(find.textContaining('cleanup-password'), findsNothing);
      expect(find.textContaining('repository failure'), findsNothing);
    });

    testWidgets(
      'saves password profile through secure storage and reloads it',
      (WidgetTester tester) async {
        final _FakeSecureStorageClient profileStorage =
            _FakeSecureStorageClient();
        final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
        final _IdSequence ids = _IdSequence(<String>['connection-1']);

        await tester.pumpWidget(
          _app(
            profiles: const <ConnectionProfile>[],
            starter: _FakeConnectionStarter(outcomes: const <Object>[]),
            profileStorage: profileStorage,
            profileIdGenerator: ids.next,
            valueStore: valueStore,
          ),
        );
        await tester.pump();

        await _openProfileForm(tester);
        await _enterPasswordProfile(tester, password: 'persist-password');
        await _saveProfileForm(tester);

        final String credentialReference = valueStore.writes.single.key;
        final String? encodedProfiles =
            profileStorage.values[telemuxConnectionProfilesDocumentKey];
        expect(encodedProfiles, isNotNull);
        expect(encodedProfiles, isNot(contains('persist-password')));
        expect(encodedProfiles, contains(credentialReference));
        expect(
          const JsonConnectionProfileCodec().decodeProfiles(encodedProfiles!),
          <ConnectionProfile>[
            ConnectionProfile(
              id: 'connection-1',
              displayName: 'Office Mac',
              host: '192.168.1.20',
              port: 22,
              username: 'teleuser',
              authMethod: ConnectionProfileAuthMethod.password,
              credentialReference: credentialReference,
            ),
          ],
        );
        expect(find.text('Office Mac'), findsOneWidget);
        expect(find.textContaining('persist-password'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          _app(
            profiles: const <ConnectionProfile>[],
            starter: _FakeConnectionStarter(outcomes: const <Object>[]),
            profileStorage: profileStorage,
            valueStore: valueStore,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Office Mac'), findsOneWidget);
        expect(find.text('Ready'), findsOneWidget);

        await _deleteConnection(tester);

        expect(valueStore.deletedKeys, <String>[credentialReference]);
        expect(profileStorage.values, isEmpty);
        expect(find.text('No saved connections'), findsOneWidget);
      },
    );

    testWidgets('enrolls private keys before saving profiles', (
      WidgetTester tester,
    ) async {
      final _FakeConnectionProfileRepository repository =
          _FakeConnectionProfileRepository(const <ConnectionProfile>[]);
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
      final _FakePrivateKeyValidator privateKeyValidator =
          _FakePrivateKeyValidator();

      await tester.pumpWidget(
        _app(
          profiles: const <ConnectionProfile>[],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          repository: repository,
          valueStore: valueStore,
          privateKeyValidator: privateKeyValidator,
        ),
      );
      await tester.pump();

      await _openProfileForm(tester);
      await _selectPrivateKeyAuth(tester);
      expect(
        find.widgetWithText(TextField, 'Credential reference'),
        findsNothing,
      );
      await _enterPrivateKeyProfile(
        tester,
        privateKeyPem: '  TEST-PRIVATE-KEY  ',
      );
      await _saveProfileForm(tester);

      expect(valueStore.writes, hasLength(1));
      expect(valueStore.writes.single.key, _expectedPrivateKeyReference());
      expect(valueStore.writes.single.value, 'TEST-PRIVATE-KEY');
      expect(repository.savedDrafts, hasLength(1));
      expect(
        repository.savedDrafts.single.authMethod,
        ConnectionProfileAuthMethod.privateKey,
      );
      expect(
        repository.savedDrafts.single.credentialReference,
        _expectedPrivateKeyReference(),
      );
      expect(privateKeyValidator.parsedPrivateKeyPem, 'TEST-PRIVATE-KEY');
      expect(privateKeyValidator.parsedPassphrase, isNull);
      expect(find.text('Ready'), findsOneWidget);
      expect(find.textContaining('TEST-PRIVATE-KEY'), findsNothing);
    });

    testWidgets('enrolls encrypted private keys with passphrases', (
      WidgetTester tester,
    ) async {
      final _FakeConnectionProfileRepository repository =
          _FakeConnectionProfileRepository(const <ConnectionProfile>[]);
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
      final _FakePrivateKeyValidator privateKeyValidator =
          _FakePrivateKeyValidator(encrypted: true);

      await tester.pumpWidget(
        _app(
          profiles: const <ConnectionProfile>[],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          repository: repository,
          valueStore: valueStore,
          privateKeyValidator: privateKeyValidator,
        ),
      );
      await tester.pump();

      await _openProfileForm(tester);
      await _selectPrivateKeyAuth(tester);
      await _enterPrivateKeyProfile(
        tester,
        privateKeyPem: 'ENCRYPTED-PRIVATE-KEY',
        passphrase: '  key passphrase  ',
      );
      await _saveProfileForm(tester);

      expect(valueStore.writes, hasLength(2));
      expect(valueStore.values, <String, String>{
        _expectedPrivateKeyReference(): 'ENCRYPTED-PRIVATE-KEY',
        _expectedPrivateKeyPassphraseReference(): '  key passphrase  ',
      });
      expect(
        repository.savedDrafts.single.credentialReference,
        _expectedPrivateKeyReference(),
      );
      expect(privateKeyValidator.parsedPassphrase, '  key passphrase  ');
      expect(find.textContaining('ENCRYPTED-PRIVATE-KEY'), findsNothing);
      expect(find.textContaining('key passphrase'), findsNothing);
    });

    testWidgets('keeps private-key enrollment parser errors sanitized', (
      WidgetTester tester,
    ) async {
      final _FakeConnectionProfileRepository repository =
          _FakeConnectionProfileRepository(const <ConnectionProfile>[]);
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
      final _FakePrivateKeyValidator privateKeyValidator =
          _FakePrivateKeyValidator(encrypted: true, parserFailure: true);

      await tester.pumpWidget(
        _app(
          profiles: const <ConnectionProfile>[],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          repository: repository,
          valueStore: valueStore,
          privateKeyValidator: privateKeyValidator,
        ),
      );
      await tester.pump();

      await _openProfileForm(tester);
      await _selectPrivateKeyAuth(tester);
      await _enterPrivateKeyProfile(
        tester,
        privateKeyPem: 'RAW-PRIVATE-KEY',
        passphrase: 'raw-passphrase',
      );
      await _saveProfileForm(tester);

      expect(find.text('Private key could not be saved'), findsOneWidget);
      expect(find.textContaining('RAW-PRIVATE-KEY'), findsNothing);
      expect(find.textContaining('raw-passphrase'), findsNothing);
      expect(find.textContaining('parser failure'), findsNothing);
      expect(repository.savedDrafts, isEmpty);
      expect(valueStore.writes, isEmpty);
    });

    testWidgets('cleans up private-key enrollment when profile save fails', (
      WidgetTester tester,
    ) async {
      final _FakeConnectionProfileRepository repository =
          _FakeConnectionProfileRepository(
            const <ConnectionProfile>[],
            failSaves: true,
          );
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();

      await tester.pumpWidget(
        _app(
          profiles: const <ConnectionProfile>[],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          repository: repository,
          valueStore: valueStore,
        ),
      );
      await tester.pump();

      await _openProfileForm(tester);
      await _selectPrivateKeyAuth(tester);
      await _enterPrivateKeyProfile(
        tester,
        privateKeyPem: 'SAVE-FAIL-PRIVATE-KEY',
      );
      await _saveProfileForm(tester);

      expect(valueStore.writes, hasLength(1));
      expect(valueStore.deletedKeys, <String>[
        _expectedPrivateKeyReference(),
        _expectedPrivateKeyPassphraseReference(),
      ]);
      expect(valueStore.values, isEmpty);
      expect(find.text('Profile could not be saved'), findsOneWidget);
      expect(find.textContaining('SAVE-FAIL-PRIVATE-KEY'), findsNothing);
      expect(find.textContaining('repository failure'), findsNothing);
    });

    testWidgets('cleans up private-key enrollment on validation failure', (
      WidgetTester tester,
    ) async {
      final _FakeConnectionProfileRepository repository =
          _FakeConnectionProfileRepository(
            const <ConnectionProfile>[],
            validationErrors: const <ConnectionProfileValidationError>[
              ConnectionProfileValidationError(
                field: ConnectionProfileValidationField.host,
                reason: ConnectionProfileValidationReason.emptyHost,
              ),
            ],
          );
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();

      await tester.pumpWidget(
        _app(
          profiles: const <ConnectionProfile>[],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          repository: repository,
          valueStore: valueStore,
        ),
      );
      await tester.pump();

      await _openProfileForm(tester);
      await _selectPrivateKeyAuth(tester);
      await _enterPrivateKeyProfile(
        tester,
        privateKeyPem: 'VALIDATION-PRIVATE-KEY',
        enterHost: false,
      );
      await _saveProfileForm(tester);

      expect(valueStore.writes, hasLength(1));
      expect(valueStore.deletedKeys, <String>[
        _expectedPrivateKeyReference(),
        _expectedPrivateKeyPassphraseReference(),
      ]);
      expect(valueStore.values, isEmpty);
      expect(find.text('Host is required'), findsOneWidget);
      expect(find.textContaining('VALIDATION-PRIVATE-KEY'), findsNothing);
    });

    testWidgets(
      'cleans up enrolled private key after unmount before save fails',
      (WidgetTester tester) async {
        final Completer<void> saveGate = Completer<void>();
        final _FakeConnectionProfileRepository repository =
            _FakeConnectionProfileRepository(
              const <ConnectionProfile>[],
              failSaves: true,
              saveGate: saveGate,
            );
        final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();

        await tester.pumpWidget(
          _app(
            profiles: const <ConnectionProfile>[],
            starter: _FakeConnectionStarter(outcomes: const <Object>[]),
            repository: repository,
            valueStore: valueStore,
          ),
        );
        await tester.pump();

        await _openProfileForm(tester);
        await _selectPrivateKeyAuth(tester);
        await _enterPrivateKeyProfile(
          tester,
          privateKeyPem: 'UNMOUNT-PRIVATE-KEY',
        );
        await _tapSaveProfileForm(tester);
        for (
          int index = 0;
          index < 5 && valueStore.writes.isEmpty;
          index += 1
        ) {
          await tester.pump();
        }

        expect(valueStore.writes, hasLength(1));

        await tester.pumpWidget(const SizedBox.shrink());
        saveGate.complete();
        await tester.pump();
        await tester.pump();

        expect(valueStore.deletedKeys, <String>[
          _expectedPrivateKeyReference(),
          _expectedPrivateKeyPassphraseReference(),
        ]);
        expect(valueStore.values, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('clears private-key inputs on auth-method switch', (
      WidgetTester tester,
    ) async {
      final _FakeConnectionProfileRepository repository =
          _FakeConnectionProfileRepository(const <ConnectionProfile>[]);
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();

      await tester.pumpWidget(
        _app(
          profiles: const <ConnectionProfile>[],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          repository: repository,
          valueStore: valueStore,
        ),
      );
      await tester.pump();

      await _openProfileForm(tester);
      await _selectPrivateKeyAuth(tester);
      await _enterPrivateKeyProfile(
        tester,
        privateKeyPem: 'SWITCH-PRIVATE-KEY',
        passphrase: 'switch-passphrase',
      );
      await _selectPasswordAuth(tester);
      await _selectPrivateKeyAuth(tester);
      await _enterRequiredProfileFields(tester);
      await _saveProfileForm(tester);

      expect(find.text('Private key is required'), findsOneWidget);
      expect(valueStore.writes, isEmpty);
      expect(repository.savedDrafts, isEmpty);
      expect(find.textContaining('SWITCH-PRIVATE-KEY'), findsNothing);
      expect(find.textContaining('switch-passphrase'), findsNothing);
    });

    testWidgets('deletes password credential when deleting password profile', (
      WidgetTester tester,
    ) async {
      const String credentialReference = 'test.ssh.password.saved';
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
      valueStore.values[credentialReference] = 'stored-password';

      await tester.pumpWidget(
        _app(
          profiles: <ConnectionProfile>[
            _profile(id: 'profile-1', credentialReference: credentialReference),
          ],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          valueStore: valueStore,
        ),
      );
      await tester.pump();

      await _deleteConnection(tester);

      expect(valueStore.deletedKeys, <String>[credentialReference]);
      expect(valueStore.values, isEmpty);
      expect(find.text('No saved connections'), findsOneWidget);
    });

    testWidgets('keeps the profile when delete is not confirmed', (
      WidgetTester tester,
    ) async {
      const String credentialReference = 'test.ssh.password.saved';
      final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
      valueStore.values[credentialReference] = 'stored-password';

      await tester.pumpWidget(
        _app(
          profiles: <ConnectionProfile>[
            _profile(id: 'profile-1', credentialReference: credentialReference),
          ],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          valueStore: valueStore,
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Delete connection'));
      await tester.pumpAndSettle();

      // The destructive action stays disabled until the keyword is typed.
      final FilledButton confirmButton = tester.widget<FilledButton>(
        find.byKey(DeleteConnectionConfirmationDialog.confirmButtonKey),
      );
      expect(confirmButton.onPressed, isNull);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(valueStore.deletedKeys, isEmpty);
      expect(valueStore.values, isNotEmpty);
      expect(find.text('No saved connections'), findsNothing);
    });

    testWidgets(
      'deletes private-key credential refs only as private-key refs',
      (WidgetTester tester) async {
        final String credentialReference = _expectedPrivateKeyReference();
        final String passphraseReference =
            _expectedPrivateKeyPassphraseReference();
        final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();
        valueStore.values[credentialReference] = 'stored-private-key-ref';
        valueStore.values[passphraseReference] = 'stored-passphrase-ref';

        await tester.pumpWidget(
          _app(
            profiles: <ConnectionProfile>[
              _profile(
                id: 'profile-1',
                authMethod: ConnectionProfileAuthMethod.privateKey,
                credentialReference: credentialReference,
              ),
            ],
            starter: _FakeConnectionStarter(outcomes: const <Object>[]),
            valueStore: valueStore,
          ),
        );
        await tester.pump();

        await _deleteConnection(tester);

        expect(valueStore.deletedKeys, <String>[
          credentialReference,
          passphraseReference,
        ]);
        expect(valueStore.values, isEmpty);
        expect(find.text('No saved connections'), findsOneWidget);
      },
    );

    testWidgets(
      'cleans up enrolled password after unmount before save failure',
      (WidgetTester tester) async {
        final Completer<void> saveGate = Completer<void>();
        final _FakeConnectionProfileRepository repository =
            _FakeConnectionProfileRepository(
              const <ConnectionProfile>[],
              failSaves: true,
              saveGate: saveGate,
            );
        final _FakeSensitiveValueStore valueStore = _FakeSensitiveValueStore();

        await tester.pumpWidget(
          _app(
            profiles: const <ConnectionProfile>[],
            starter: _FakeConnectionStarter(outcomes: const <Object>[]),
            repository: repository,
            valueStore: valueStore,
          ),
        );
        await tester.pump();

        await _openProfileForm(tester);
        await _enterPasswordProfile(tester, password: 'unmount-password');
        await _tapSaveProfileForm(tester);
        for (
          int index = 0;
          index < 5 && valueStore.writes.isEmpty;
          index += 1
        ) {
          await tester.pump();
        }

        expect(valueStore.writes, hasLength(1));

        await tester.pumpWidget(const SizedBox.shrink());
        saveGate.complete();
        await tester.pump();
        await tester.pump();

        expect(valueStore.deletedKeys, <String>[valueStore.writes.single.key]);
        expect(valueStore.values, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('ConnectionProfilesScreen connection actions', () {
    testWidgets('shows credential setup pending without reading secrets', (
      WidgetTester tester,
    ) async {
      final _FakeConnectionStarter starter = _FakeConnectionStarter(
        outcomes: const <Object>[],
      );

      await tester.pumpWidget(
        _app(
          profiles: <ConnectionProfile>[
            _profile(id: 'profile-1', credentialReference: null),
          ],
          starter: starter,
        ),
      );
      await tester.pump();

      expect(find.text('Credential setup pending'), findsOneWidget);
      expect(find.byTooltip('Credential setup pending'), findsOneWidget);
      expect(starter.connectedProfiles, isEmpty);
    });

    testWidgets('renders a distinct label for each connection failure', (
      WidgetTester tester,
    ) async {
      final List<MapEntry<Object, String>> failures = <MapEntry<Object, String>>[
        const MapEntry<Object, String>(
          SshConnectionException(
            kind: SshConnectionFailureKind.connectionRefused,
          ),
          'Connection refused — check the host and SSH port',
        ),
        const MapEntry<Object, String>(
          SshConnectionException(
            kind: SshConnectionFailureKind.connectionUnreachable,
          ),
          'Host unreachable — check the address and network',
        ),
        const MapEntry<Object, String>(
          SshConnectionException(
            kind: SshConnectionFailureKind.connectionTimedOut,
          ),
          'Connection timed out',
        ),
        const MapEntry<Object, String>(
          SshConnectionException(
            kind: SshConnectionFailureKind.protocolMismatch,
          ),
          'Not an SSH server',
        ),
        const MapEntry<Object, String>(
          ActiveConnectionException(
            kind: ActiveConnectionFailureKind.credentialKeyMaterialInvalid,
          ),
          'Invalid private key or wrong passphrase',
        ),
      ];

      for (final MapEntry<Object, String> failure in failures) {
        // Dispose the previous ProviderScope before each case: pumping a new
        // ProviderScope alone reuses the element and keeps the old container,
        // so the fake-starter override (and its consumed outcome) would leak
        // across iterations. An empty tree in between forces a fresh container.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          _app(
            profiles: <ConnectionProfile>[_profile(id: 'profile-1')],
            starter: _FakeConnectionStarter(outcomes: <Object>[failure.key]),
          ),
        );
        await tester.pump();

        await tester.tap(find.byTooltip('Connect'));
        await tester.pumpAndSettle();

        expect(find.text(failure.value), findsOneWidget);
      }
    });

    testWidgets('connects private-key profiles with saved credentials', (
      WidgetTester tester,
    ) async {
      final _FakeConnectionSession session = _FakeConnectionSession();
      final _FakeConnectionStarter starter = _FakeConnectionStarter(
        outcomes: <Object>[session.session],
      );

      await tester.pumpWidget(
        _app(
          profiles: <ConnectionProfile>[
            _profile(
              id: 'profile-1',
              authMethod: ConnectionProfileAuthMethod.privateKey,
              credentialReference: _expectedPrivateKeyReference(),
            ),
          ],
          starter: starter,
        ),
      );
      await tester.pump();

      expect(find.text('Ready'), findsOneWidget);

      await tester.tap(find.byTooltip('Connect'));
      await tester.pumpAndSettle();

      expect(find.text('Workspace'), findsOneWidget);
      expect(
        starter.connectedProfiles.single.authMethod,
        ConnectionProfileAuthMethod.privateKey,
      );
    });

    testWidgets('connects a profile and opens the workspace directly', (
      WidgetTester tester,
    ) async {
      final _FakeConnectionSession session = _FakeConnectionSession();
      final _FakeConnectionStarter starter = _FakeConnectionStarter(
        outcomes: <Object>[session.session],
      );

      await tester.pumpWidget(
        _app(
          profiles: <ConnectionProfile>[_profile(id: 'profile-1')],
          starter: starter,
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Connect'));
      await tester.pumpAndSettle();

      // A successful connect navigates straight into the workspace and
      // auto-loads it, with no second manual tap.
      expect(find.text('Workspace'), findsOneWidget);
      expect(find.text('No tmux sessions'), findsOneWidget);
      expect(starter.connectedProfiles.single.id, 'profile-1');

      // Returning to the list keeps the connected profile's controls available.
      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.text('Connected'), findsOneWidget);
      expect(find.byTooltip('Open workspace'), findsOneWidget);
      expect(find.byTooltip('Disconnect'), findsOneWidget);
    });

    testWidgets('re-opens the workspace from a connected profile', (
      WidgetTester tester,
    ) async {
      final _FakeConnectionSession session = _FakeConnectionSession();
      final _FakeConnectionStarter starter = _FakeConnectionStarter(
        outcomes: <Object>[session.session],
      );

      await tester.pumpWidget(
        _app(
          profiles: <ConnectionProfile>[_profile(id: 'profile-1')],
          starter: starter,
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Connect'));
      await tester.pumpAndSettle();
      // Auto-opened once on connect; return to the list and re-open manually.
      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Open workspace'));
      await tester.pumpAndSettle();

      expect(find.text('Workspace'), findsOneWidget);
      expect(find.text('No tmux sessions'), findsOneWidget);
    });

    testWidgets(
      'shows host key approval sheet with only fingerprint metadata',
      (WidgetTester tester) async {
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

        await tester.pumpWidget(
          _app(
            profiles: <ConnectionProfile>[_profile(id: 'profile-1')],
            starter: starter,
          ),
        );
        await tester.pump();

        await tester.tap(find.byTooltip('Connect'));
        await tester.pumpAndSettle();

        final Finder sheet = find.byType(HostKeyApprovalSheet);
        expect(find.text('Host key approval required'), findsWidgets);
        expect(sheet, findsOneWidget);
        expect(
          find.descendant(of: sheet, matching: find.text('ssh-ed25519')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: sheet,
            matching: find.text('SHA256:fakefingerprint'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: sheet,
            matching: find.textContaining('192.168.1.20'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(of: sheet, matching: find.textContaining('teleuser')),
          findsNothing,
        );

        await tester.tap(find.text('Trust host key'));
        await tester.pumpAndSettle();

        expect(starter.acceptedHostKeys, hasLength(1));
        expect(
          starter.acceptedHostKeys.single,
          const HostKeyApprovalRequest(
            profileId: 'profile-1',
            profileLabel: 'MacBook',
            keyType: 'ssh-ed25519',
            fingerprint: 'SHA256:fakefingerprint',
          ),
        );
      },
    );

    testWidgets('keeps the connected profile tile within an extra-narrow '
        '320dp phone', (WidgetTester tester) async {
      _setSurfaceWidth(tester, 320);

      final _FakeConnectionSession session = _FakeConnectionSession();
      final _FakeConnectionStarter starter = _FakeConnectionStarter(
        outcomes: <Object>[session.session],
      );

      await tester.pumpWidget(
        _app(
          profiles: <ConnectionProfile>[_profile(id: 'profile-1')],
          starter: starter,
          // Stay on the list after connecting: this test is about the tile's
          // own layout, not the workspace it would otherwise push.
          onConnected:
              (BuildContext _, WidgetRef _, ActiveConnectionState _) async {
                return true;
              },
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Connect'));
      await tester.pumpAndSettle();

      // The connected state carries the tile's widest action set (four buttons,
      // 192dp), so it is the worst case on the narrowest supported phone.
      expect(find.text('Connected'), findsOneWidget);
      expect(find.byTooltip('Open workspace'), findsOneWidget);
      expect(find.byTooltip('Disconnect'), findsOneWidget);
      expect(find.byTooltip('Forget host key'), findsOneWidget);
      expect(find.byTooltip('Delete connection'), findsOneWidget);

      // Geometry, not takeException, is the instrument here: when the actions
      // shared a row with the text, ListTile clamped the identity column to a
      // zero-width sliver and grew the tile to ~848dp tall without ever raising
      // a RenderFlex overflow. Assert the text keeps a usable width and the
      // tile stays a normal three-line tile.
      expect(tester.getSize(find.text('MacBook')).width, greaterThan(150));
      expect(
        tester.getSize(find.text('teleuser@192.168.1.20:22')).width,
        greaterThan(150),
      );
      expect(tester.getSize(find.byType(ListTile)).height, lessThan(200));
      expect(tester.takeException(), isNull);
    });

    testWidgets('opens terminal settings and no longer shows the app '
        'security shield', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _app(
          profiles: const <ConnectionProfile>[],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          deviceAuthentication: _FakeDeviceAuthentication(hasFingerprint: true),
        ),
      );
      await tester.pumpAndSettle();

      // The security shield entry was removed; only terminal settings remains.
      expect(
        find.byKey(const Key('app-security-settings-button')),
        findsNothing,
      );
      expect(find.byTooltip('Security settings'), findsNothing);
      expect(find.byTooltip('Terminal settings'), findsOneWidget);

      await tester.tap(find.byTooltip('Terminal settings'));
      await tester.pumpAndSettle();

      expect(find.byType(TerminalSettingsScreen), findsOneWidget);
    });
  });

  group('ConnectionProfilesScreen host key trust', () {
    testWidgets('forgets the host key trust for a profile on demand', (
      WidgetTester tester,
    ) async {
      final _RecordingHostKeyTrustRepository trust =
          _RecordingHostKeyTrustRepository();

      await tester.pumpWidget(
        _app(
          profiles: <ConnectionProfile>[
            _profile(id: 'profile-1', host: 'shell.example.test', port: 2222),
          ],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          hostKeyTrust: trust,
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Forget host key'));
      await tester.pumpAndSettle();

      expect(trust.forgetHostCalls, hasLength(1));
      expect(trust.forgetHostCalls.single.host, 'shell.example.test');
      expect(trust.forgetHostCalls.single.port, 2222);
      expect(find.text('Host key trust cleared'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows a neutral message when forgetting the host key fails', (
      WidgetTester tester,
    ) async {
      final _RecordingHostKeyTrustRepository trust =
          _RecordingHostKeyTrustRepository(failForget: true);

      await tester.pumpWidget(
        _app(
          profiles: <ConnectionProfile>[_profile(id: 'profile-1')],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          hostKeyTrust: trust,
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Forget host key'));
      await tester.pumpAndSettle();

      // The screen survives and stays neutral: no crash, no leaked detail.
      expect(tester.takeException(), isNull);
      expect(find.text('Host key trust unavailable'), findsOneWidget);
      expect(find.text('Host key trust cleared'), findsNothing);
      expect(find.textContaining('writeFailed'), findsNothing);
      expect(find.byType(ConnectionProfilesScreen), findsOneWidget);
      expect(find.text('MacBook'), findsOneWidget);
    });

    testWidgets('forgets the host key when the last profile for a target is '
        'deleted', (WidgetTester tester) async {
      final _RecordingHostKeyTrustRepository trust =
          _RecordingHostKeyTrustRepository();

      await tester.pumpWidget(
        _app(
          profiles: <ConnectionProfile>[
            _profile(id: 'profile-1', host: 'shell.example.test', port: 2222),
          ],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          hostKeyTrust: trust,
        ),
      );
      await tester.pump();

      await _deleteConnection(tester);

      expect(find.text('No saved connections'), findsOneWidget);
      expect(trust.forgetHostCalls, hasLength(1));
      expect(trust.forgetHostCalls.single.host, 'shell.example.test');
      expect(trust.forgetHostCalls.single.port, 2222);
    });

    testWidgets('keeps the host key trust when another profile shares the '
        'target', (WidgetTester tester) async {
      final _RecordingHostKeyTrustRepository trust =
          _RecordingHostKeyTrustRepository();

      await tester.pumpWidget(
        _app(
          profiles: <ConnectionProfile>[
            _profile(
              id: 'profile-1',
              displayName: 'Admin login',
              host: 'shell.example.test',
              username: 'admin',
            ),
            _profile(
              id: 'profile-2',
              displayName: 'Deploy login',
              host: 'SHELL.example.test.',
              username: 'deploy',
            ),
          ],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          hostKeyTrust: trust,
        ),
      );
      await tester.pump();

      await _deleteConnection(
        tester,
        deleteButton: find.byTooltip('Delete connection').first,
      );

      expect(find.text('Admin login'), findsNothing);
      expect(find.text('Deploy login'), findsOneWidget);
      // The surviving profile still relies on the pin, and it is the same
      // canonical target despite the awkward spelling.
      expect(trust.forgetHostCalls, isEmpty);
    });

    testWidgets('forgets the host key when another profile shares only the '
        'host', (WidgetTester tester) async {
      final _RecordingHostKeyTrustRepository trust =
          _RecordingHostKeyTrustRepository();

      await tester.pumpWidget(
        _app(
          profiles: <ConnectionProfile>[
            _profile(
              id: 'profile-1',
              displayName: 'Standard port',
              host: 'shell.example.test',
            ),
            _profile(
              id: 'profile-2',
              displayName: 'Alternate port',
              host: 'shell.example.test',
              port: 2222,
            ),
          ],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          hostKeyTrust: trust,
        ),
      );
      await tester.pump();

      await _deleteConnection(
        tester,
        deleteButton: find.byTooltip('Delete connection').first,
      );

      // Pins are scoped to (host, port): a profile on another port pins a
      // different target and must not keep this one alive.
      expect(find.text('Alternate port'), findsOneWidget);
      expect(trust.forgetHostCalls, hasLength(1));
      expect(trust.forgetHostCalls.single.host, 'shell.example.test');
      expect(trust.forgetHostCalls.single.port, 22);
    });

    testWidgets('clears the canonical trust for an awkwardly spelled profile '
        'host', (WidgetTester tester) async {
      const HostKeyTrustCodec codec = JsonHostKeyTrustCodec();
      final _FakeHostKeyTrustStorage storage = _FakeHostKeyTrustStorage();
      storage.encodedPins = codec.encodePins(const <HostKeyPin>[
        HostKeyPin(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:seedfingerprint',
        ),
      ]);
      final HostKeyTrustRepository repository = PersistedHostKeyTrustRepository(
        storage: storage,
        codec: codec,
      );
      final _RecordingHostKeyTrustRepository trust =
          _RecordingHostKeyTrustRepository(delegate: repository);

      // The stored pin and the profile spelling genuinely differ byte-for-byte;
      // a raw string comparison anywhere on this path finds nothing to remove,
      // which is what review finding 5 actually was.
      expect(storage.encodedPins, contains('"host":"host.local"'));
      expect(storage.encodedPins, isNot(contains('HOST.local.')));

      // The pin is genuinely live before the tap, under the canonical spelling
      // the SSH lifecycle verifies against.
      expect(
        (await repository.load()).check(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:seedfingerprint',
        ),
        HostKeyTrustDecision.accepted,
      );

      await tester.pumpWidget(
        _app(
          profiles: <ConnectionProfile>[
            // Trailing dot plus mixed case: the profile spelling never matches
            // the stored pin byte-for-byte.
            _profile(id: 'profile-1', host: 'HOST.local.'),
          ],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          hostKeyTrust: trust,
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Forget host key'));
      await tester.pumpAndSettle();

      // The seam hands the repository the raw profile value, unmassaged.
      expect(trust.forgetHostCalls, hasLength(1));
      expect(trust.forgetHostCalls.single.host, 'HOST.local.');
      expect(trust.forgetHostCalls.single.port, 22);

      // And it still converges on the one canonical identity: the pin written
      // under 'host.local' is gone, so the host is first-use again.
      final HostKeyTrustStore reloaded = await repository.load();
      expect(reloaded.pins, isEmpty);
      expect(
        reloaded.check(
          host: 'host.local',
          port: 22,
          keyType: 'ssh-ed25519',
          fingerprint: 'SHA256:seedfingerprint',
        ),
        HostKeyTrustDecision.needsApproval,
      );
      expect(find.text('Host key trust cleared'), findsOneWidget);
    });
  });

  group('ConnectionProfilesScreen credentials invalidated banner', () {
    testWidgets('hides the banner when no invalidation notice is active', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _app(
          profiles: const <ConnectionProfile>[],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text(CredentialsInvalidatedBanner.title),
        findsNothing,
      );
    });

    testWidgets('shows the banner when the invalidation notice is active', (
      WidgetTester tester,
    ) async {
      final _FakeSensitiveValueStore noticeStore = _FakeSensitiveValueStore();
      noticeStore.values[credentialsInvalidatedNoticeStoreKey] = '1';

      await tester.pumpWidget(
        _app(
          profiles: const <ConnectionProfile>[],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          credentialsNoticeStore: noticeStore,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(CredentialsInvalidatedBanner.title), findsOneWidget);
      expect(
        find.text(CredentialsInvalidatedBanner.body),
        findsOneWidget,
      );
    });

    testWidgets('dismiss clears the notice and hides the banner', (
      WidgetTester tester,
    ) async {
      final _FakeSensitiveValueStore noticeStore = _FakeSensitiveValueStore();
      noticeStore.values[credentialsInvalidatedNoticeStoreKey] = '1';

      await tester.pumpWidget(
        _app(
          profiles: const <ConnectionProfile>[],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
          credentialsNoticeStore: noticeStore,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(CredentialsInvalidatedBanner.title), findsOneWidget);

      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();

      expect(find.text(CredentialsInvalidatedBanner.title), findsNothing);
      expect(
        noticeStore.values.containsKey(credentialsInvalidatedNoticeStoreKey),
        isFalse,
      );
    });
  });

  group('ConnectionProfilesScreen version label', () {
    testWidgets('shows the app version in the bottom-left corner', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _app(
          profiles: const <ConnectionProfile>[],
          starter: _FakeConnectionStarter(outcomes: const <Object>[]),
        ),
      );
      await tester.pump();

      final Finder versionText = find.text('v${appVersion.split('+').first}');
      expect(versionText, findsOneWidget);

      final Size screen = tester.getSize(find.byType(Scaffold));
      final Offset corner = tester.getBottomLeft(versionText);
      expect(corner.dx, lessThan(screen.width / 2));
      expect(corner.dy, greaterThan(screen.height / 2));
    });
  });
}

Widget _app({
  required List<ConnectionProfile> profiles,
  required _FakeConnectionStarter starter,
  _FakeConnectionProfileRepository? repository,
  _FakeSecureStorageClient? profileStorage,
  ConnectionProfileIdGenerator? profileIdGenerator,
  _FakeSensitiveValueStore? valueStore,
  CredentialReferenceGenerator? referenceGenerator,
  _FakePrivateKeyValidator? privateKeyValidator,
  DeviceAuthentication? deviceAuthentication,
  _RecordingHostKeyTrustRepository? hostKeyTrust,
  _FakeSensitiveValueStore? credentialsNoticeStore,
  ConnectionProfilesConnectionHandler? onConnected,
}) {
  final _FakeSensitiveValueStore effectiveValueStore =
      valueStore ?? _FakeSensitiveValueStore();
  // Keep the credential-invalidation probe fully in-memory and deterministic:
  // an empty DEK store reports "nothing saved" (no wipe), and the notice flag
  // store is a plain map. Existing tests never opt into a notice, so the banner
  // stays hidden without touching any real platform channel.
  final _FakeSensitiveValueStore effectiveNoticeStore =
      credentialsNoticeStore ?? _FakeSensitiveValueStore();
  final CredentialReferenceGenerator effectiveReferenceGenerator =
      referenceGenerator ?? _credentialReferenceGenerator();
  final _FakePrivateKeyValidator effectivePrivateKeyValidator =
      privateKeyValidator ?? _FakePrivateKeyValidator();
  // Always overridden: the real provider reaches flutter_secure_storage over a
  // MethodChannel, and profile deletion now touches host-key trust.
  final _RecordingHostKeyTrustRepository effectiveHostKeyTrust =
      hostKeyTrust ?? _RecordingHostKeyTrustRepository();
  final overrides = [
    activeConnectionStarterProvider.overrideWith((Ref ref) {
      return starter;
    }),
    hostKeyTrustRepositoryProvider.overrideWith((Ref ref) {
      return effectiveHostKeyTrust;
    }),
    credentialEnrollmentValueStoreProvider.overrideWith((Ref ref) {
      return effectiveValueStore;
    }),
    credentialReferenceGeneratorProvider.overrideWith((Ref ref) {
      return effectiveReferenceGenerator;
    }),
    privateKeyCredentialEnrollmentProvider.overrideWith((Ref ref) {
      return PrivateKeyCredentialEnrollmentService(
        valueStore: effectiveValueStore,
        referenceGenerator: effectiveReferenceGenerator,
        encryptedDetector: effectivePrivateKeyValidator.isEncrypted,
        privateKeyParser: effectivePrivateKeyValidator.parse,
      );
    }),
    biometricDekManagerProvider.overrideWith((Ref ref) {
      return BiometricDekManager(
        channel: _NoopBiometricKeyChannel(),
        wrappedDekStore: _FakeSensitiveValueStore(),
      );
    }),
    credentialsInvalidatedNoticeStoreProvider.overrideWith((Ref ref) {
      return effectiveNoticeStore;
    }),
  ];

  if (repository != null || profileStorage == null) {
    final _FakeConnectionProfileRepository effectiveRepository =
        repository ?? _FakeConnectionProfileRepository(profiles);
    overrides.add(
      connectionProfileRepositoryProvider.overrideWith((Ref ref) {
        return effectiveRepository;
      }),
    );
  } else {
    final _FakeSecureStorageClient effectiveProfileStorage = profileStorage;
    overrides.add(
      connectionProfileStorageClientProvider.overrideWith((Ref ref) {
        return effectiveProfileStorage;
      }),
    );
  }

  if (profileIdGenerator != null) {
    overrides.add(
      connectionProfileIdGeneratorProvider.overrideWith((Ref ref) {
        return profileIdGenerator;
      }),
    );
  }

  if (deviceAuthentication != null) {
    overrides.add(
      deviceAuthenticationProvider.overrideWith((Ref ref) {
        return deviceAuthentication;
      }),
    );
  }

  return ProviderScope(
    overrides: overrides,
    child: MaterialApp(home: ConnectionProfilesScreen(onConnected: onConnected)),
  );
}

// Pins the logical surface width for a single test so RenderFlex overflow on a
// real phone becomes reproducible, then restores the default surface afterwards.
void _setSurfaceWidth(WidgetTester tester, double logicalWidth) {
  const double dpr = 3.0;
  tester.view.devicePixelRatio = dpr;
  tester.view.physicalSize = Size(logicalWidth * dpr, 800 * dpr);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _openProfileForm(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Add SSH connection'));
  await tester.pumpAndSettle();
}

// Drives the typed-keyword confirmation dialog that now guards every deletion:
// taps the delete action, types "delete", and confirms.
Future<void> _deleteConnection(WidgetTester tester, {Finder? deleteButton}) async {
  await tester.tap(deleteButton ?? find.byTooltip('Delete connection'));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.byKey(DeleteConnectionConfirmationDialog.fieldKey),
    'delete',
  );
  await tester.pump();
  await tester.tap(
    find.byKey(DeleteConnectionConfirmationDialog.confirmButtonKey),
  );
  await tester.pumpAndSettle();
}

Future<void> _enterRequiredProfileFields(WidgetTester tester) async {
  await _enterRequiredProfileFieldsWithHost(tester, host: '192.168.1.20');
}

Future<void> _enterRequiredProfileFieldsWithHost(
  WidgetTester tester, {
  required String host,
  String displayName = 'Office Mac',
}) async {
  await tester.enterText(
    find.widgetWithText(TextField, 'Display name'),
    displayName,
  );
  await tester.enterText(find.widgetWithText(TextField, 'Host'), host);
  await tester.enterText(
    find.widgetWithText(TextField, 'Username'),
    'teleuser',
  );
}

Future<void> _enterPasswordProfile(
  WidgetTester tester, {
  required String password,
}) async {
  await _enterRequiredProfileFields(tester);
  await tester.enterText(find.widgetWithText(TextField, 'Password'), password);
}

Future<void> _enterPasswordProfileWithHost(
  WidgetTester tester, {
  required String displayName,
  required String host,
  required String password,
}) async {
  await _enterRequiredProfileFieldsWithHost(
    tester,
    host: host,
    displayName: displayName,
  );
  await tester.enterText(find.widgetWithText(TextField, 'Password'), password);
}

Future<void> _selectPrivateKeyAuth(WidgetTester tester) async {
  await tester.tap(
    find.byType(DropdownButtonFormField<ConnectionProfileAuthMethod>),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Private key').last);
  await tester.pumpAndSettle();
}

Future<void> _selectPasswordAuth(WidgetTester tester) async {
  await tester.tap(
    find.byType(DropdownButtonFormField<ConnectionProfileAuthMethod>),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('Password').last);
  await tester.pumpAndSettle();
}

Future<void> _enterPrivateKeyProfile(
  WidgetTester tester, {
  required String privateKeyPem,
  String? passphrase,
  bool enterHost = true,
}) async {
  if (enterHost) {
    await _enterRequiredProfileFields(tester);
  } else {
    await _enterRequiredProfileFieldsWithHost(tester, host: '');
  }

  final Finder privateKeyField = find.widgetWithText(TextField, 'Private key');
  await tester.ensureVisible(privateKeyField);
  await tester.enterText(privateKeyField, privateKeyPem);

  final String? privateKeyPassphrase = passphrase;
  if (privateKeyPassphrase != null) {
    final Finder passphraseField = find.widgetWithText(
      TextField,
      'Private key passphrase',
    );
    await tester.ensureVisible(passphraseField);
    await tester.enterText(passphraseField, privateKeyPassphrase);
  }
}

Future<void> _saveProfileForm(WidgetTester tester) async {
  await _tapSaveProfileForm(tester);
  await tester.pumpAndSettle();
}

Future<void> _tapSaveProfileForm(WidgetTester tester) async {
  final Finder saveButton = find.widgetWithText(FilledButton, 'Save');
  await tester.scrollUntilVisible(
    saveButton,
    250,
    scrollable: _verticalScrollable().last,
  );
  await tester.tap(saveButton);
}

Finder _verticalScrollable() {
  return find.byWidgetPredicate((Widget widget) {
    return widget is Scrollable && widget.axisDirection == AxisDirection.down;
  });
}

CredentialReferenceGenerator _credentialReferenceGenerator() {
  return CredentialReferenceGenerator(
    entropySource: (int byteLength) {
      return List<int>.generate(byteLength, (int index) {
        return index;
      }, growable: false);
    },
    prefix: 'test.ssh.password',
    byteLength: 16,
  );
}

String _expectedPrivateKeyReference() {
  return '$telemuxPrivateKeyCredentialReferencePrefix.${_expectedToken()}';
}

String _expectedPrivateKeyPassphraseReference() {
  return '$telemuxPrivateKeyPassphraseCredentialReferencePrefix.${_expectedToken()}';
}

String _expectedToken() {
  return base64Url
      .encode(
        List<int>.generate(16, (int index) {
          return index;
        }, growable: false),
      )
      .replaceAll('=', '');
}

ConnectionProfile _profile({
  required String id,
  String displayName = 'MacBook',
  String host = '192.168.1.20',
  int port = 22,
  String username = 'teleuser',
  ConnectionProfileAuthMethod authMethod = ConnectionProfileAuthMethod.password,
  String? credentialReference = 'ssh.password.profile-1',
}) {
  return ConnectionProfile(
    id: id,
    displayName: displayName,
    host: host,
    port: port,
    username: username,
    authMethod: authMethod,
    credentialReference: credentialReference,
  );
}

final class _ForgottenHostTarget {
  const _ForgottenHostTarget({required this.host, required this.port});

  final String host;
  final int port;
}

// Records every forgetHost call verbatim so the raw profile spelling reaching
// the repository stays observable. An optional delegate lets a test run the
// real repository behind the recorder and assert the trust actually cleared.
final class _RecordingHostKeyTrustRepository implements HostKeyTrustRepository {
  _RecordingHostKeyTrustRepository({this.delegate, this.failForget = false});

  final HostKeyTrustRepository? delegate;
  final bool failForget;
  final List<_ForgottenHostTarget> forgetHostCalls = <_ForgottenHostTarget>[];

  @override
  Future<HostKeyTrustStore> load() async {
    final HostKeyTrustRepository? target = delegate;
    if (target == null) {
      return HostKeyTrustStore();
    }

    return target.load();
  }

  @override
  Future<void> save(HostKeyTrustStore store) async {
    await delegate?.save(store);
  }

  @override
  Future<void> clear() async {
    await delegate?.clear();
  }

  @override
  Future<void> forgetHost({required String host, required int port}) async {
    forgetHostCalls.add(_ForgottenHostTarget(host: host, port: port));
    if (failForget) {
      throw const HostKeyTrustRepositoryException(
        kind: HostKeyTrustRepositoryFailureKind.writeFailed,
      );
    }

    await delegate?.forgetHost(host: host, port: port);
  }
}

final class _FakeHostKeyTrustStorage implements SecureHostKeyTrustStorage {
  String? encodedPins;

  @override
  Future<String?> readHostKeyPins() async {
    return encodedPins;
  }

  @override
  Future<void> writeHostKeyPins(String pins) async {
    encodedPins = pins;
  }

  @override
  Future<void> deleteHostKeyPins() async {
    encodedPins = null;
  }
}

final class _FakeDeviceAuthentication implements DeviceAuthentication {
  _FakeDeviceAuthentication({required this.hasFingerprint});

  final bool hasFingerprint;

  @override
  Future<DeviceAuthenticationResult> authenticate({required String reason}) {
    return Future<DeviceAuthenticationResult>.value(
      DeviceAuthenticationResult.authenticated,
    );
  }

  @override
  Future<DeviceFingerprintEnrollmentResult> checkFingerprintEnrollment() {
    return Future<DeviceFingerprintEnrollmentResult>.value(
      hasFingerprint
          ? DeviceFingerprintEnrollmentResult.enrolled
          : DeviceFingerprintEnrollmentResult.notEnrolled,
    );
  }
}

final class _FakeConnectionProfileRepository
    implements ConnectionProfileRepository {
  _FakeConnectionProfileRepository(
    List<ConnectionProfile> profiles, {
    this.failSaves = false,
    this.saveGate,
    this.validationErrors = const <ConnectionProfileValidationError>[],
  }) : _profiles = List<ConnectionProfile>.of(profiles);

  final List<ConnectionProfile> _profiles;
  final bool failSaves;
  final Completer<void>? saveGate;
  final List<ConnectionProfileValidationError> validationErrors;
  final List<ConnectionProfileDraft> savedDrafts = <ConnectionProfileDraft>[];

  @override
  Future<List<ConnectionProfile>> loadProfiles() async {
    return List<ConnectionProfile>.unmodifiable(_profiles);
  }

  @override
  Future<ConnectionProfile> saveDraft(ConnectionProfileDraft draft) async {
    savedDrafts.add(draft);
    final Completer<void>? gate = saveGate;
    if (gate != null) {
      await gate.future;
    }

    if (validationErrors.isNotEmpty) {
      throw ConnectionProfileValidationException(errors: validationErrors);
    }

    if (failSaves) {
      throw StateError('repository failure');
    }

    final String id = 'profile-${_profiles.length + 1}';
    final ConnectionProfile profile = ConnectionProfile(
      id: id,
      displayName: draft.displayName.trim().isEmpty
          ? draft.host.trim()
          : draft.displayName.trim(),
      host: draft.host.trim(),
      port: draft.port,
      username: draft.username.trim(),
      authMethod: draft.authMethod,
      credentialReference: draft.credentialReference,
    );
    _profiles.add(profile);

    return profile;
  }

  @override
  Future<void> deleteProfile(String id) async {
    _profiles.removeWhere((ConnectionProfile profile) {
      return profile.id == id;
    });
  }
}

final class _StoredSensitiveValue {
  const _StoredSensitiveValue({required this.key, required this.value});

  final String key;
  final String value;
}

final class _FakeSensitiveValueStore implements SensitiveValueStore {
  final Map<String, String> values = <String, String>{};
  final List<_StoredSensitiveValue> writes = <_StoredSensitiveValue>[];
  final List<String> deletedKeys = <String>[];

  @override
  Future<String?> read(String key) async {
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
    writes.add(_StoredSensitiveValue(key: key, value: value));
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
    deletedKeys.add(key);
  }
}

final class _FakePrivateKeyValidator {
  _FakePrivateKeyValidator({
    this.encrypted = false,
    this.parserFailure = false,
  });

  final bool encrypted;
  final bool parserFailure;
  String? parsedPrivateKeyPem;
  String? parsedPassphrase;

  bool isEncrypted(String privateKeyPem) {
    return encrypted;
  }

  int parse(String privateKeyPem, String? passphrase) {
    parsedPrivateKeyPem = privateKeyPem;
    parsedPassphrase = passphrase;
    if (parserFailure) {
      throw StateError('parser failure leaked $privateKeyPem $passphrase');
    }

    return 1;
  }
}

// The credential-invalidation probe is exercised end-to-end elsewhere; here it
// only needs to stay inert so the screen tests never reach a real key channel.
final class _NoopBiometricKeyChannel implements BiometricKeyChannel {
  @override
  Future<BiometricKeyAvailability> status() async =>
      BiometricKeyAvailability.unavailable;

  @override
  Future<BiometricKeyProbe> probe() async => BiometricKeyProbe.valid;

  @override
  Future<Uint8List> wrap(Uint8List data) async => data;

  @override
  Future<Uint8List> unwrap(Uint8List blob) async => blob;

  @override
  Future<void> deleteKey() async {}
}

final class _FakeSecureStorageClient implements SecureStorageClient {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read({required String key}) async {
    return values[key];
  }

  @override
  Future<void> write({required String key, required String value}) async {
    values[key] = value;
  }

  @override
  Future<void> delete({required String key}) async {
    values.remove(key);
  }
}

final class _IdSequence {
  _IdSequence(List<String> values) : _values = List<String>.of(values);

  final List<String> _values;

  String next() {
    return _values.removeAt(0);
  }
}

final class _FakeConnectionStarter implements ConnectionSessionStarter {
  _FakeConnectionStarter({required List<Object> outcomes})
    : _outcomes = List<Object>.of(outcomes);

  final List<Object> _outcomes;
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
  }) async {
    acceptedHostKeys.add(hostKey);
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

  @override
  Future<void> get authenticated async {}

  @override
  Future<void> close() async {}
}

final class _FakeExecClient implements SshExecClient {
  final List<String> outputCommands = <String>[];

  @override
  Future<SshExecChannel> execute(String command) {
    throw UnimplementedError();
  }

  // Returns an empty tmux listing so the workspace auto-load that now runs after
  // a successful connect resolves cleanly to the "No tmux sessions" state.
  @override
  Future<SshExecOutput> executeForOutput(
    String command, {
    required Duration timeout,
    int maxStdoutBytes = SshExecOutput.defaultMaxStdoutBytes,
    int maxStderrBytes = SshExecOutput.defaultMaxStderrBytes,
  }) async {
    outputCommands.add(command);
    return SshExecOutput(exitCode: 0, stdout: '', stderr: '');
  }
}

// These screen tests never open an interactive stream, so the fake only needs
// to satisfy the SshBackendConnection contract; opening throws if ever reached.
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
