import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/services/security/ssh_target_resolver.dart';

enum ConnectionProfileValidationField {
  host,
  port,
  username,
  credentialReference,
}

enum ConnectionProfileValidationReason {
  emptyHost,
  invalidPort,
  emptyUsername,
  blankCredentialReference,
  invalidHost,
}

final class ConnectionProfileValidationError {
  const ConnectionProfileValidationError({
    required this.field,
    required this.reason,
  });

  final ConnectionProfileValidationField field;
  final ConnectionProfileValidationReason reason;

  String get message {
    return switch (reason) {
      ConnectionProfileValidationReason.emptyHost => 'Host is required',
      ConnectionProfileValidationReason.invalidPort => 'Port must be 1-65535',
      ConnectionProfileValidationReason.emptyUsername => 'Username is required',
      ConnectionProfileValidationReason.blankCredentialReference =>
        'Credential reference is blank',
      ConnectionProfileValidationReason.invalidHost =>
        'Host must be a valid IP address or hostname',
    };
  }
}

final class ConnectionProfileValidationException implements Exception {
  ConnectionProfileValidationException({
    required List<ConnectionProfileValidationError> errors,
  }) : errors = List<ConnectionProfileValidationError>.unmodifiable(errors);

  final List<ConnectionProfileValidationError> errors;

  @override
  String toString() {
    return 'Connection profile validation failed';
  }
}

final class ConnectionProfileValidator {
  const ConnectionProfileValidator();

  List<ConnectionProfileValidationError> validate(
    ConnectionProfileDraft draft,
  ) {
    final List<ConnectionProfileValidationError> errors =
        <ConnectionProfileValidationError>[];
    final String host = draft.host.trim();
    if (host.isEmpty) {
      errors.add(
        const ConnectionProfileValidationError(
          field: ConnectionProfileValidationField.host,
          reason: ConnectionProfileValidationReason.emptyHost,
        ),
      );
    } else {
      _validateHostCandidate(host, errors);
    }

    if (draft.port < 1 || draft.port > 65535) {
      errors.add(
        const ConnectionProfileValidationError(
          field: ConnectionProfileValidationField.port,
          reason: ConnectionProfileValidationReason.invalidPort,
        ),
      );
    }

    if (draft.username.trim().isEmpty) {
      errors.add(
        const ConnectionProfileValidationError(
          field: ConnectionProfileValidationField.username,
          reason: ConnectionProfileValidationReason.emptyUsername,
        ),
      );
    }

    final String? credentialReference = draft.credentialReference;
    if (credentialReference != null && credentialReference.trim().isEmpty) {
      errors.add(
        const ConnectionProfileValidationError(
          field: ConnectionProfileValidationField.credentialReference,
          reason: ConnectionProfileValidationReason.blankCredentialReference,
        ),
      );
    }

    return List<ConnectionProfileValidationError>.unmodifiable(errors);
  }

  void _validateHostCandidate(
    String host,
    List<ConnectionProfileValidationError> errors,
  ) {
    if (SshTargetResolver.isValidHostCandidate(host)) {
      return;
    }

    errors.add(
      const ConnectionProfileValidationError(
        field: ConnectionProfileValidationField.host,
        reason: ConnectionProfileValidationReason.invalidHost,
      ),
    );
  }

  ConnectionProfile createProfile({
    required String id,
    required ConnectionProfileDraft draft,
  }) {
    final List<ConnectionProfileValidationError> errors = validate(draft);
    if (errors.isNotEmpty) {
      throw ConnectionProfileValidationException(errors: errors);
    }

    final String host = draft.host.trim();
    final String displayName = draft.displayName.trim().isEmpty
        ? host
        : draft.displayName.trim();
    final String? credentialReference = _normalizeOptional(
      draft.credentialReference,
    );

    return ConnectionProfile(
      id: id.trim(),
      displayName: displayName,
      host: host,
      port: draft.port,
      username: draft.username.trim(),
      authMethod: draft.authMethod,
      credentialReference: credentialReference,
    );
  }

  String? _normalizeOptional(String? value) {
    if (value == null) {
      return null;
    }

    final String normalized = value.trim();
    return normalized.isEmpty ? null : normalized;
  }
}
