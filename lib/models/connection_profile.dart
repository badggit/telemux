enum ConnectionProfileAuthMethod {
  password,
  privateKey,
}

extension ConnectionProfileAuthMethodLabel on ConnectionProfileAuthMethod {
  String get label {
    return switch (this) {
      ConnectionProfileAuthMethod.password => 'Password',
      ConnectionProfileAuthMethod.privateKey => 'Private key',
    };
  }
}

final class ConnectionProfile {
  const ConnectionProfile({
    required this.id,
    required this.displayName,
    required this.host,
    required this.port,
    required this.username,
    required this.authMethod,
    this.credentialReference,
  });

  final String id;
  final String displayName;
  final String host;
  final int port;
  final String username;
  final ConnectionProfileAuthMethod authMethod;
  final String? credentialReference;

  @override
  bool operator ==(Object other) {
    return other is ConnectionProfile &&
        other.id == id &&
        other.displayName == displayName &&
        other.host == host &&
        other.port == port &&
        other.username == username &&
        other.authMethod == authMethod &&
        other.credentialReference == credentialReference;
  }

  @override
  int get hashCode {
    return Object.hash(
      id,
      displayName,
      host,
      port,
      username,
      authMethod,
      credentialReference,
    );
  }
}

final class ConnectionProfileDraft {
  const ConnectionProfileDraft({
    required this.displayName,
    required this.host,
    required this.port,
    required this.username,
    required this.authMethod,
    this.credentialReference,
  });

  final String displayName;
  final String host;
  final int port;
  final String username;
  final ConnectionProfileAuthMethod authMethod;
  final String? credentialReference;
}
