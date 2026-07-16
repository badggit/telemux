import 'dart:convert';
import 'dart:math';

const String telemuxPasswordCredentialReferencePrefix =
    'telemux.ssh.password.v1';
const String telemuxPrivateKeyCredentialReferencePrefix =
    'telemux.ssh.private_key.v1';
const String telemuxPrivateKeyPassphraseCredentialReferencePrefix =
    'telemux.ssh.private_key_passphrase.v1';

typedef CredentialEntropySource = List<int> Function(int byteLength);

enum CredentialReferenceFailureKind {
  invalidByteLength,
  invalidEntropyLength,
  invalidReference,
}

final class CredentialReferenceException implements Exception {
  const CredentialReferenceException({
    required this.kind,
  });

  final CredentialReferenceFailureKind kind;

  @override
  String toString() {
    return 'Credential reference generation failed: ${kind.name}';
  }
}

final class CredentialReferenceGenerator {
  const CredentialReferenceGenerator({
    CredentialEntropySource entropySource = secureCredentialEntropy,
    this.prefix = telemuxPasswordCredentialReferencePrefix,
    this.privateKeyPrefix = telemuxPrivateKeyCredentialReferencePrefix,
    this.privateKeyPassphrasePrefix =
        telemuxPrivateKeyPassphraseCredentialReferencePrefix,
    this.byteLength = 18,
  }) : _entropySource = entropySource;

  final CredentialEntropySource _entropySource;
  final String prefix;
  final String privateKeyPrefix;
  final String privateKeyPassphrasePrefix;
  final int byteLength;

  String generatePasswordReference() {
    return _generateReference(prefix);
  }

  String generatePrivateKeyReference() {
    return _generateReference(privateKeyPrefix);
  }

  bool isPasswordReference(String credentialReference) {
    return _isReferenceForPrefix(credentialReference.trim(), prefix);
  }

  bool isPrivateKeyReference(String credentialReference) {
    return _isReferenceForPrefix(credentialReference.trim(), privateKeyPrefix);
  }

  String derivePrivateKeyPassphraseReference(String privateKeyReference) {
    final String normalizedReference = privateKeyReference.trim();
    if (!isPrivateKeyReference(normalizedReference)) {
      throw const CredentialReferenceException(
        kind: CredentialReferenceFailureKind.invalidReference,
      );
    }

    final String token =
        normalizedReference.substring(privateKeyPrefix.length + 1);

    return '$privateKeyPassphrasePrefix.$token';
  }

  String _generateReference(String referencePrefix) {
    if (byteLength < 16) {
      throw const CredentialReferenceException(
        kind: CredentialReferenceFailureKind.invalidByteLength,
      );
    }

    final List<int> entropy = List<int>.unmodifiable(
      _entropySource(byteLength),
    );
    if (entropy.length != byteLength) {
      throw const CredentialReferenceException(
        kind: CredentialReferenceFailureKind.invalidEntropyLength,
      );
    }

    final String token = base64Url.encode(entropy).replaceAll('=', '');

    return '$referencePrefix.$token';
  }

  bool _isReferenceForPrefix(
      String credentialReference, String referencePrefix) {
    return credentialReference.startsWith('$referencePrefix.') &&
        credentialReference.length > referencePrefix.length + 1;
  }
}

List<int> secureCredentialEntropy(int byteLength) {
  final Random random = Random.secure();

  return List<int>.generate(byteLength, (int index) {
    return random.nextInt(256);
  }, growable: false);
}
