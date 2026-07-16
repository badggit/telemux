import 'dart:convert';

import 'package:telemux/models/connection_profile.dart';

abstract interface class ConnectionProfileCodec {
  String encodeProfiles(List<ConnectionProfile> profiles);

  List<ConnectionProfile> decodeProfiles(String encodedProfiles);
}

enum ConnectionProfileCodecFailureKind {
  malformedJson,
  malformedDocument,
  unsupportedVersion,
  unknownAuthMethod,
  invalidProfile,
}

final class ConnectionProfileCodecException implements Exception {
  const ConnectionProfileCodecException({
    required this.kind,
  });

  final ConnectionProfileCodecFailureKind kind;

  @override
  String toString() {
    return 'Connection profile codec failed: ${kind.name}';
  }
}

final class JsonConnectionProfileCodec implements ConnectionProfileCodec {
  const JsonConnectionProfileCodec();

  static const int _version = 1;

  @override
  String encodeProfiles(List<ConnectionProfile> profiles) {
    final List<Map<String, Object?>> encodedProfiles = profiles.map(
      (ConnectionProfile profile) {
        _validateProfile(profile);

        final Map<String, Object?> encodedProfile = <String, Object?>{
          'id': profile.id,
          'displayName': profile.displayName,
          'host': profile.host,
          'port': profile.port,
          'username': profile.username,
          'authMethod': _authMethodWireValue(profile.authMethod),
        };
        final String? credentialReference = profile.credentialReference;
        if (credentialReference != null) {
          encodedProfile['credentialReference'] = credentialReference;
        }

        return encodedProfile;
      },
    ).toList(growable: false);

    return jsonEncode(
      <String, Object?>{
        'version': _version,
        'profiles': encodedProfiles,
      },
    );
  }

  @override
  List<ConnectionProfile> decodeProfiles(String encodedProfiles) {
    final Object? decoded = _decodeJson(encodedProfiles);
    final Map<String, Object?> document = _readMap(decoded);

    final Object? version = document['version'];
    if (version is! int) {
      throw const ConnectionProfileCodecException(
        kind: ConnectionProfileCodecFailureKind.malformedDocument,
      );
    }

    if (version != _version) {
      throw const ConnectionProfileCodecException(
        kind: ConnectionProfileCodecFailureKind.unsupportedVersion,
      );
    }

    final Object? profilesValue = document['profiles'];
    if (profilesValue is! List<Object?>) {
      throw const ConnectionProfileCodecException(
        kind: ConnectionProfileCodecFailureKind.malformedDocument,
      );
    }

    return List<ConnectionProfile>.unmodifiable(
      profilesValue.map(_readProfile),
    );
  }

  Object? _decodeJson(String encodedProfiles) {
    try {
      return jsonDecode(encodedProfiles) as Object?;
    } on FormatException {
      throw const ConnectionProfileCodecException(
        kind: ConnectionProfileCodecFailureKind.malformedJson,
      );
    }
  }

  Map<String, Object?> _readMap(Object? value) {
    if (value is! Map<Object?, Object?>) {
      throw const ConnectionProfileCodecException(
        kind: ConnectionProfileCodecFailureKind.malformedDocument,
      );
    }

    final Map<String, Object?> result = <String, Object?>{};
    for (final MapEntry<Object?, Object?> entry in value.entries) {
      final Object? key = entry.key;
      if (key is! String) {
        throw const ConnectionProfileCodecException(
          kind: ConnectionProfileCodecFailureKind.malformedDocument,
        );
      }

      result[key] = entry.value;
    }

    return result;
  }

  ConnectionProfile _readProfile(Object? value) {
    final Map<String, Object?> profile = _readMap(value);
    final String id = _readString(profile, 'id');
    final String displayName = _readString(profile, 'displayName');
    final String host = _readString(profile, 'host');
    final int port = _readPort(profile, 'port');
    final String username = _readString(profile, 'username');
    final ConnectionProfileAuthMethod authMethod = _readAuthMethod(
      profile,
      'authMethod',
    );
    final String? credentialReference = _readOptionalString(
      profile,
      'credentialReference',
    );

    final ConnectionProfile result = ConnectionProfile(
      id: id,
      displayName: displayName,
      host: host,
      port: port,
      username: username,
      authMethod: authMethod,
      credentialReference: credentialReference,
    );
    _validateProfile(result);

    return result;
  }

  String _readString(Map<String, Object?> value, String fieldName) {
    final Object? fieldValue = value[fieldName];
    if (fieldValue is! String) {
      throw const ConnectionProfileCodecException(
        kind: ConnectionProfileCodecFailureKind.malformedDocument,
      );
    }

    return fieldValue;
  }

  String? _readOptionalString(Map<String, Object?> value, String fieldName) {
    final Object? fieldValue = value[fieldName];
    if (fieldValue == null) {
      return null;
    }

    if (fieldValue is! String) {
      throw const ConnectionProfileCodecException(
        kind: ConnectionProfileCodecFailureKind.malformedDocument,
      );
    }

    return fieldValue;
  }

  int _readPort(Map<String, Object?> value, String fieldName) {
    final Object? fieldValue = value[fieldName];
    if (fieldValue is! int) {
      throw const ConnectionProfileCodecException(
        kind: ConnectionProfileCodecFailureKind.malformedDocument,
      );
    }

    return fieldValue;
  }

  ConnectionProfileAuthMethod _readAuthMethod(
    Map<String, Object?> value,
    String fieldName,
  ) {
    final String wireValue = _readString(value, fieldName);

    return switch (wireValue) {
      'password' => ConnectionProfileAuthMethod.password,
      'privateKey' => ConnectionProfileAuthMethod.privateKey,
      _ => throw const ConnectionProfileCodecException(
          kind: ConnectionProfileCodecFailureKind.unknownAuthMethod,
        ),
    };
  }

  void _validateProfile(ConnectionProfile profile) {
    if (profile.id.trim().isEmpty ||
        profile.displayName.trim().isEmpty ||
        profile.host.trim().isEmpty ||
        profile.username.trim().isEmpty ||
        profile.port < 1 ||
        profile.port > 65535 ||
        (profile.credentialReference != null &&
            profile.credentialReference!.trim().isEmpty)) {
      throw const ConnectionProfileCodecException(
        kind: ConnectionProfileCodecFailureKind.invalidProfile,
      );
    }
  }

  String _authMethodWireValue(ConnectionProfileAuthMethod authMethod) {
    return switch (authMethod) {
      ConnectionProfileAuthMethod.password => 'password',
      ConnectionProfileAuthMethod.privateKey => 'privateKey',
    };
  }
}
