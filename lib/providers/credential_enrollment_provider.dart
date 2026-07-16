import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:telemux/providers/sensitive_value_store_provider.dart';
import 'package:telemux/services/security/sensitive_value_store.dart';
import 'package:telemux/services/ssh/credential_reference_generator.dart';

typedef PrivateKeyEncryptedDetector = bool Function(String privateKeyPem);
typedef PrivateKeyParser = int Function(
  String privateKeyPem,
  String? passphrase,
);

final Provider<SensitiveValueStore> credentialEnrollmentValueStoreProvider =
    Provider<SensitiveValueStore>((Ref ref) {
  return ref.watch(sensitiveValueStoreProvider);
});

final Provider<CredentialReferenceGenerator>
    credentialReferenceGeneratorProvider =
    Provider<CredentialReferenceGenerator>((Ref ref) {
  return const CredentialReferenceGenerator();
});

final Provider<CredentialEnrollmentService> credentialEnrollmentProvider =
    Provider<CredentialEnrollmentService>((Ref ref) {
  return CredentialEnrollmentService(
    valueStore: ref.watch(credentialEnrollmentValueStoreProvider),
    referenceGenerator: ref.watch(credentialReferenceGeneratorProvider),
  );
});

final Provider<PrivateKeyCredentialEnrollmentService>
    privateKeyCredentialEnrollmentProvider =
    Provider<PrivateKeyCredentialEnrollmentService>((Ref ref) {
  return PrivateKeyCredentialEnrollmentService(
    valueStore: ref.watch(credentialEnrollmentValueStoreProvider),
    referenceGenerator: ref.watch(credentialReferenceGeneratorProvider),
  );
});

enum CredentialEnrollmentFailureKind {
  emptyPassword,
  invalidReference,
  referenceGenerationFailed,
  writeFailed,
  deleteFailed,
}

final class CredentialEnrollmentException implements Exception {
  const CredentialEnrollmentException({
    required this.kind,
  });

  final CredentialEnrollmentFailureKind kind;

  @override
  String toString() {
    return 'Credential enrollment failed: ${kind.name}';
  }
}

final class CredentialEnrollmentService {
  const CredentialEnrollmentService({
    required SensitiveValueStore valueStore,
    required CredentialReferenceGenerator referenceGenerator,
  })  : _valueStore = valueStore,
        _referenceGenerator = referenceGenerator;

  final SensitiveValueStore _valueStore;
  final CredentialReferenceGenerator _referenceGenerator;

  Future<String> enrollPassword(String password) async {
    if (password.trim().isEmpty) {
      throw const CredentialEnrollmentException(
        kind: CredentialEnrollmentFailureKind.emptyPassword,
      );
    }

    final String credentialReference;
    try {
      credentialReference = _referenceGenerator.generatePasswordReference();
    } on Object {
      throw const CredentialEnrollmentException(
        kind: CredentialEnrollmentFailureKind.referenceGenerationFailed,
      );
    }

    try {
      await _valueStore.write(credentialReference, password);
    } on Object {
      throw const CredentialEnrollmentException(
        kind: CredentialEnrollmentFailureKind.writeFailed,
      );
    }

    return credentialReference;
  }

  Future<void> deletePasswordCredential(String credentialReference) async {
    final String normalizedReference = credentialReference.trim();
    if (!_isPasswordCredentialReference(normalizedReference)) {
      throw const CredentialEnrollmentException(
        kind: CredentialEnrollmentFailureKind.invalidReference,
      );
    }

    try {
      await _valueStore.delete(normalizedReference);
    } on Object {
      throw const CredentialEnrollmentException(
        kind: CredentialEnrollmentFailureKind.deleteFailed,
      );
    }
  }

  bool _isPasswordCredentialReference(String credentialReference) {
    return _referenceGenerator.isPasswordReference(credentialReference);
  }
}

enum PrivateKeyCredentialEnrollmentFailureKind {
  emptyPrivateKey,
  missingPassphrase,
  unnecessaryPassphrase,
  invalidPrivateKey,
  invalidReference,
  referenceGenerationFailed,
  writeFailed,
  deleteFailed,
}

final class PrivateKeyCredentialEnrollmentException implements Exception {
  const PrivateKeyCredentialEnrollmentException({
    required this.kind,
  });

  final PrivateKeyCredentialEnrollmentFailureKind kind;

  @override
  String toString() {
    return 'Private-key credential enrollment failed: ${kind.name}';
  }
}

final class PrivateKeyCredentialEnrollmentService {
  const PrivateKeyCredentialEnrollmentService({
    required SensitiveValueStore valueStore,
    required CredentialReferenceGenerator referenceGenerator,
    PrivateKeyEncryptedDetector encryptedDetector =
        dartSsh2PrivateKeyEncryptedDetector,
    PrivateKeyParser privateKeyParser = dartSsh2PrivateKeyParser,
  })  : _valueStore = valueStore,
        _referenceGenerator = referenceGenerator,
        _encryptedDetector = encryptedDetector,
        _privateKeyParser = privateKeyParser;

  final SensitiveValueStore _valueStore;
  final CredentialReferenceGenerator _referenceGenerator;
  final PrivateKeyEncryptedDetector _encryptedDetector;
  final PrivateKeyParser _privateKeyParser;

  Future<String> enrollPrivateKey({
    required String privateKeyPem,
    String? passphrase,
  }) async {
    final String normalizedPrivateKeyPem = privateKeyPem.trim();
    if (normalizedPrivateKeyPem.isEmpty) {
      throw const PrivateKeyCredentialEnrollmentException(
        kind: PrivateKeyCredentialEnrollmentFailureKind.emptyPrivateKey,
      );
    }

    final String? normalizedPassphrase =
        passphrase == null || passphrase.isEmpty ? null : passphrase;

    _validatePrivateKey(
      privateKeyPem: normalizedPrivateKeyPem,
      passphrase: normalizedPassphrase,
    );

    final String privateKeyReference;
    try {
      privateKeyReference = _referenceGenerator.generatePrivateKeyReference();
    } on Object {
      throw const PrivateKeyCredentialEnrollmentException(
        kind:
            PrivateKeyCredentialEnrollmentFailureKind.referenceGenerationFailed,
      );
    }

    final String? passphraseReference = normalizedPassphrase == null
        ? null
        : _referenceGenerator.derivePrivateKeyPassphraseReference(
            privateKeyReference,
          );

    try {
      await _valueStore.write(privateKeyReference, normalizedPrivateKeyPem);
    } on Object {
      throw const PrivateKeyCredentialEnrollmentException(
        kind: PrivateKeyCredentialEnrollmentFailureKind.writeFailed,
      );
    }

    if (passphraseReference == null) {
      return privateKeyReference;
    }

    try {
      await _valueStore.write(passphraseReference, normalizedPassphrase!);
    } on Object {
      await _deleteQuietly(privateKeyReference);
      throw const PrivateKeyCredentialEnrollmentException(
        kind: PrivateKeyCredentialEnrollmentFailureKind.writeFailed,
      );
    }

    return privateKeyReference;
  }

  Future<void> deletePrivateKeyCredential(String credentialReference) async {
    final String normalizedReference = credentialReference.trim();
    if (!_referenceGenerator.isPrivateKeyReference(normalizedReference)) {
      throw const PrivateKeyCredentialEnrollmentException(
        kind: PrivateKeyCredentialEnrollmentFailureKind.invalidReference,
      );
    }

    final String passphraseReference = _referenceGenerator
        .derivePrivateKeyPassphraseReference(normalizedReference);
    bool failed = false;

    try {
      await _valueStore.delete(normalizedReference);
    } on Object {
      failed = true;
    }

    try {
      await _valueStore.delete(passphraseReference);
    } on Object {
      failed = true;
    }

    if (failed) {
      throw const PrivateKeyCredentialEnrollmentException(
        kind: PrivateKeyCredentialEnrollmentFailureKind.deleteFailed,
      );
    }
  }

  void _validatePrivateKey({
    required String privateKeyPem,
    required String? passphrase,
  }) {
    final bool encrypted;
    try {
      encrypted = _encryptedDetector(privateKeyPem);
    } on Object {
      throw const PrivateKeyCredentialEnrollmentException(
        kind: PrivateKeyCredentialEnrollmentFailureKind.invalidPrivateKey,
      );
    }

    if (encrypted && passphrase == null) {
      throw const PrivateKeyCredentialEnrollmentException(
        kind: PrivateKeyCredentialEnrollmentFailureKind.missingPassphrase,
      );
    }

    if (!encrypted && passphrase != null) {
      throw const PrivateKeyCredentialEnrollmentException(
        kind: PrivateKeyCredentialEnrollmentFailureKind.unnecessaryPassphrase,
      );
    }

    final int keyPairCount;
    try {
      keyPairCount = _privateKeyParser(privateKeyPem, passphrase);
    } on Object {
      throw const PrivateKeyCredentialEnrollmentException(
        kind: PrivateKeyCredentialEnrollmentFailureKind.invalidPrivateKey,
      );
    }

    if (keyPairCount <= 0) {
      throw const PrivateKeyCredentialEnrollmentException(
        kind: PrivateKeyCredentialEnrollmentFailureKind.invalidPrivateKey,
      );
    }
  }

  Future<void> _deleteQuietly(String credentialReference) async {
    try {
      await _valueStore.delete(credentialReference);
    } on Object {
      return;
    }
  }
}

bool dartSsh2PrivateKeyEncryptedDetector(String privateKeyPem) {
  return SSHKeyPair.isEncryptedPem(privateKeyPem);
}

int dartSsh2PrivateKeyParser(String privateKeyPem, String? passphrase) {
  return SSHKeyPair.fromPem(privateKeyPem, passphrase).length;
}
