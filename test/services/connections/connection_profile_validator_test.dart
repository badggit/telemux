import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/services/connections/connection_profile_validator.dart';

void main() {
  group('ConnectionProfileValidator', () {
    test('creates a normalized profile from a valid draft', () {
      const ConnectionProfileValidator validator = ConnectionProfileValidator();

      final ConnectionProfile profile = validator.createProfile(
        id: 'profile-1',
        draft: const ConnectionProfileDraft(
          displayName: '  MacBook  ',
          host: '  192.168.1.20  ',
          port: 22,
          username: '  teleuser  ',
          authMethod: ConnectionProfileAuthMethod.password,
          credentialReference: '  ssh.password.profile-1  ',
        ),
      );

      expect(profile.id, 'profile-1');
      expect(profile.displayName, 'MacBook');
      expect(profile.host, '192.168.1.20');
      expect(profile.port, 22);
      expect(profile.username, 'teleuser');
      expect(profile.authMethod, ConnectionProfileAuthMethod.password);
      expect(profile.credentialReference, 'ssh.password.profile-1');
    });

    test('uses host as display name when display name is blank', () {
      const ConnectionProfileValidator validator = ConnectionProfileValidator();

      final ConnectionProfile profile = validator.createProfile(
        id: 'profile-1',
        draft: const ConnectionProfileDraft(
          displayName: ' ',
          host: 'host.local',
          port: 22,
          username: 'teleuser',
          authMethod: ConnectionProfileAuthMethod.privateKey,
        ),
      );

      expect(profile.displayName, 'host.local');
      expect(profile.credentialReference, isNull);
    });

    test('allows arbitrary IPv4 and IPv6 addresses', () {
      const ConnectionProfileValidator validator = ConnectionProfileValidator();

      for (final String host in <String>[
        '10.0.0.24',
        '8.8.8.8',
        '2001:db8::1',
      ]) {
        final ConnectionProfile profile = validator.createProfile(
          id: 'profile-1',
          draft: ConnectionProfileDraft(
            displayName: 'SSH target',
            host: host,
            port: 22,
            username: 'teleuser',
            authMethod: ConnectionProfileAuthMethod.password,
          ),
        );

        expect(profile.host, host);
      }
    });

    test('allows arbitrary DNS hostname candidates before resolution', () {
      const ConnectionProfileValidator validator = ConnectionProfileValidator();

      for (final String host in <String>[
        'tmux-host.local',
        'shell.example.com',
        'localhost',
      ]) {
        final ConnectionProfile profile = validator.createProfile(
          id: 'profile-1',
          draft: ConnectionProfileDraft(
            displayName: 'SSH target',
            host: host,
            port: 22,
            username: 'teleuser',
            authMethod: ConnectionProfileAuthMethod.password,
          ),
        );

        expect(profile.host, host);
      }
    });

    test('rejects URI-shaped and invalid hosts', () {
      const ConnectionProfileValidator validator = ConnectionProfileValidator();

      for (final String host in <String>[
        'ssh://10.0.0.24',
        'https:'
            '//192.168.1.20',
        '999.999.999.999',
        'invalid host',
      ]) {
        expect(
          _validationReasonsFor(validator: validator, host: host),
          contains(ConnectionProfileValidationReason.invalidHost),
          reason: host,
        );
      }
    });

    test('rejects empty host, invalid port, and empty username', () {
      const ConnectionProfileValidator validator = ConnectionProfileValidator();

      expect(
        () => validator.createProfile(
          id: 'profile-1',
          draft: const ConnectionProfileDraft(
            displayName: 'Target',
            host: ' ',
            port: 0,
            username: '',
            authMethod: ConnectionProfileAuthMethod.password,
          ),
        ),
        throwsA(
          isA<ConnectionProfileValidationException>().having(
            (ConnectionProfileValidationException error) {
              return error.errors.map((
                ConnectionProfileValidationError validationError,
              ) {
                return validationError.reason;
              });
            },
            'reasons',
            containsAll(<ConnectionProfileValidationReason>[
              ConnectionProfileValidationReason.emptyHost,
              ConnectionProfileValidationReason.invalidPort,
              ConnectionProfileValidationReason.emptyUsername,
            ]),
          ),
        ),
      );
    });

    test('rejects blank credential references', () {
      const ConnectionProfileValidator validator = ConnectionProfileValidator();

      expect(
        () => validator.createProfile(
          id: 'profile-1',
          draft: const ConnectionProfileDraft(
            displayName: 'Target',
            host: 'host.local',
            port: 22,
            username: 'teleuser',
            authMethod: ConnectionProfileAuthMethod.password,
            credentialReference: ' ',
          ),
        ),
        throwsA(
          isA<ConnectionProfileValidationException>().having(
            (ConnectionProfileValidationException error) {
              return error.errors.single.reason;
            },
            'reason',
            ConnectionProfileValidationReason.blankCredentialReference,
          ),
        ),
      );
    });

    test('keeps validation exception strings sanitized', () {
      const ConnectionProfileValidator validator = ConnectionProfileValidator();

      try {
        validator.createProfile(
          id: 'profile-1',
          draft: const ConnectionProfileDraft(
            displayName: 'Target',
            host: 'secret-host.local',
            port: 70000,
            username: 'secret-user',
            authMethod: ConnectionProfileAuthMethod.password,
            credentialReference: 'secret-ref',
          ),
        );
      } on ConnectionProfileValidationException catch (error) {
        final String message = error.toString();

        expect(message, isNot(contains('secret-host.local')));
        expect(message, isNot(contains('secret-user')));
        expect(message, isNot(contains('secret-ref')));
        return;
      }

      fail('Expected ConnectionProfileValidationException');
    });
  });
}

Set<ConnectionProfileValidationReason> _validationReasonsFor({
  required ConnectionProfileValidator validator,
  required String host,
}) {
  return validator
      .validate(
        ConnectionProfileDraft(
          displayName: 'Target',
          host: host,
          port: 22,
          username: 'teleuser',
          authMethod: ConnectionProfileAuthMethod.password,
        ),
      )
      .map((ConnectionProfileValidationError error) {
        return error.reason;
      })
      .toSet();
}
