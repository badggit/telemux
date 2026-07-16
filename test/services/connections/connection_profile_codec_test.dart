import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/services/connections/connection_profile_codec.dart';

void main() {
  group('JsonConnectionProfileCodec', () {
    const JsonConnectionProfileCodec codec = JsonConnectionProfileCodec();

    test('encodes and decodes profile lists', () {
      final List<ConnectionProfile> profiles = <ConnectionProfile>[
        _profile(id: 'connection-1'),
        _profile(
          id: 'connection-2',
          authMethod: ConnectionProfileAuthMethod.privateKey,
          credentialReference: null,
        ),
      ];

      final String encoded = codec.encodeProfiles(profiles);
      final List<ConnectionProfile> decoded = codec.decodeProfiles(encoded);

      expect(decoded, profiles);
    });

    test('preserves profile ordering', () {
      final List<ConnectionProfile> profiles = <ConnectionProfile>[
        _profile(id: 'connection-1'),
        _profile(id: 'connection-2'),
        _profile(id: 'connection-3'),
      ];

      final List<ConnectionProfile> decoded = codec.decodeProfiles(
        codec.encodeProfiles(profiles),
      );

      expect(
        decoded.map((ConnectionProfile profile) => profile.id),
        <String>['connection-1', 'connection-2', 'connection-3'],
      );
    });

    test('rejects malformed JSON and wrong schema', () {
      expect(
        () => codec.decodeProfiles('{not-json'),
        throwsA(
          isA<ConnectionProfileCodecException>().having(
            (ConnectionProfileCodecException error) => error.kind,
            'kind',
            ConnectionProfileCodecFailureKind.malformedJson,
          ),
        ),
      );
      expect(
        () => codec.decodeProfiles('{"version":1,"profiles":{}}'),
        throwsA(
          isA<ConnectionProfileCodecException>().having(
            (ConnectionProfileCodecException error) => error.kind,
            'kind',
            ConnectionProfileCodecFailureKind.malformedDocument,
          ),
        ),
      );
      expect(
        () => codec.decodeProfiles('{"version":"1","profiles":[]}'),
        throwsA(
          isA<ConnectionProfileCodecException>().having(
            (ConnectionProfileCodecException error) => error.kind,
            'kind',
            ConnectionProfileCodecFailureKind.malformedDocument,
          ),
        ),
      );
    });

    test('rejects unsupported versions and unknown auth methods', () {
      expect(
        () => codec.decodeProfiles('{"version":2,"profiles":[]}'),
        throwsA(
          isA<ConnectionProfileCodecException>().having(
            (ConnectionProfileCodecException error) => error.kind,
            'kind',
            ConnectionProfileCodecFailureKind.unsupportedVersion,
          ),
        ),
      );

      final String encoded = _document(
        authMethod: 'keyboardInteractive',
      );
      expect(
        () => codec.decodeProfiles(encoded),
        throwsA(
          isA<ConnectionProfileCodecException>().having(
            (ConnectionProfileCodecException error) => error.kind,
            'kind',
            ConnectionProfileCodecFailureKind.unknownAuthMethod,
          ),
        ),
      );
    });

    test('rejects invalid ports', () {
      final String encoded = _document(port: 0);

      final ConnectionProfileCodecException error = _captureCodecFailure(
        () => codec.decodeProfiles(encoded),
      );

      expect(error.kind, ConnectionProfileCodecFailureKind.invalidProfile);
    });

    test('rejects blank required fields', () {
      for (final String fieldName in <String>[
        'displayName',
        'host',
        'username',
      ]) {
        final ConnectionProfileCodecException error = _captureCodecFailure(
          () => codec.decodeProfiles(_document(fieldName: fieldName, value: '')),
        );

        expect(error.kind, ConnectionProfileCodecFailureKind.invalidProfile);
      }
    });

    test('rejects blank ids and blank credential references', () {
      expect(
        _captureCodecFailure(
          () => codec.decodeProfiles(_document(fieldName: 'id', value: ' ')),
        ).kind,
        ConnectionProfileCodecFailureKind.invalidProfile,
      );
      expect(
        _captureCodecFailure(
          () => codec.decodeProfiles(
            _document(fieldName: 'credentialReference', value: ' '),
          ),
        ).kind,
        ConnectionProfileCodecFailureKind.invalidProfile,
      );
    });

    test('keeps codec exception strings sanitized', () {
      final ConnectionProfileCodecException error = _captureCodecFailure(
        () => codec.decodeProfiles(
          _document(fieldName: 'credentialReference', value: ' '),
        ),
      );

      final String message = error.toString();
      expect(message, isNot(contains('MacBook')));
      expect(message, isNot(contains('192.168.1.20')));
      expect(message, isNot(contains('teleuser')));
      expect(message, isNot(contains('secret-ref')));
      expect(message, isNot(contains('profiles')));
    });
  });
}

ConnectionProfile _profile({
  required String id,
  ConnectionProfileAuthMethod authMethod = ConnectionProfileAuthMethod.password,
  String? credentialReference = 'telemux.ssh.password.v1.ref001',
}) {
  return ConnectionProfile(
    id: id,
    displayName: 'MacBook',
    host: '192.168.1.20',
    port: 22,
    username: 'teleuser',
    authMethod: authMethod,
    credentialReference: credentialReference,
  );
}

String _document({
  String authMethod = 'password',
  int port = 22,
  String? fieldName,
  Object? value,
}) {
  final Map<String, Object?> profile = <String, Object?>{
    'id': 'connection-1',
    'displayName': 'MacBook',
    'host': '192.168.1.20',
    'port': port,
    'username': 'teleuser',
    'authMethod': authMethod,
    'credentialReference': 'secret-ref',
  };
  if (fieldName != null) {
    profile[fieldName] = value;
  }

  return jsonEncode(
    <String, Object?>{
      'version': 1,
      'profiles': <Map<String, Object?>>[profile],
    },
  );
}

ConnectionProfileCodecException _captureCodecFailure(
  List<ConnectionProfile> Function() callback,
) {
  try {
    callback();
  } on ConnectionProfileCodecException catch (error) {
    return error;
  }

  fail('Expected ConnectionProfileCodecException');
}
