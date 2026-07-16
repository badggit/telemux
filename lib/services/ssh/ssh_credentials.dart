import 'package:dartssh2/dartssh2.dart';

import '../security/biometric_key_channel.dart';
import '../security/secret_envelope_codec.dart';
import '../security/sensitive_value_store.dart';
import 'ssh_connection_lifecycle.dart';

typedef SshKeyPairParser = List<SSHKeyPair> Function(
  String privateKeyPem,
  String? passphrase,
);

sealed class SshCredentialRef {
  const SshCredentialRef();
}

final class SshPasswordCredentialRef extends SshCredentialRef {
  const SshPasswordCredentialRef({
    required this.passwordKey,
  });

  final String passwordKey;
}

final class SshPrivateKeyCredentialRef extends SshCredentialRef {
  const SshPrivateKeyCredentialRef({
    required this.privateKeyKey,
    this.passphraseKey,
  });

  final String privateKeyKey;
  final String? passphraseKey;
}

enum SshCredentialFailureKind {
  invalidReference,
  missingSecret,
  readFailed,
  invalidPrivateKey,
  // The private key could not be decoded or decrypted: a malformed key or a
  // wrong passphrase. Distinct from invalidPrivateKey so the UI can hint at the
  // passphrase.
  keyMaterialInvalid,
  emptyKeyPairList,
  // The fingerprint prompt was cancelled/failed or no strong biometric is
  // available, so the secret could not be unlocked.
  unlockRequired,
  // The stored secret is permanently gone: either the device biometrics
  // changed (invalidating the key) or the envelope scheme was retired and the
  // blob discarded. Either way the credential must be re-entered.
  unlockInvalidated,
}

final class SshCredentialException implements Exception {
  const SshCredentialException({
    required this.kind,
  });

  final SshCredentialFailureKind kind;

  @override
  String toString() {
    return 'SSH credential failed: ${kind.name}';
  }
}

final class SshCredentialProvider {
  const SshCredentialProvider({
    required SensitiveValueStore valueStore,
    SshKeyPairParser keyPairParser = SSHKeyPair.fromPem,
  })  : _valueStore = valueStore,
        _keyPairParser = keyPairParser;

  final SensitiveValueStore _valueStore;
  final SshKeyPairParser _keyPairParser;

  Future<SshAuthOptions> resolve(SshCredentialRef ref) async {
    return switch (ref) {
      SshPasswordCredentialRef(:final passwordKey) =>
        _resolvePassword(passwordKey),
      SshPrivateKeyCredentialRef(
        :final privateKeyKey,
        :final passphraseKey,
      ) =>
        _resolvePrivateKey(
          privateKeyKey: privateKeyKey,
          passphraseKey: passphraseKey,
        ),
    };
  }

  // Reads the password eagerly during resolve() so a biometric prompt (from the
  // decorated secret store) never fires mid-handshake inside passwordProvider;
  // the callback just replays the already-materialized value. A missing/empty
  // secret still surfaces as SshCredentialException(missingSecret), now thrown
  // eagerly from resolve() rather than from the callback.
  Future<SshAuthOptions> _resolvePassword(String passwordKey) async {
    _validateKey(passwordKey);

    final String password = await _readRequired(passwordKey);

    return SshPasswordAuthOptions(
      passwordProvider: () => Future<String>.value(password),
    );
  }

  Future<SshAuthOptions> _resolvePrivateKey({
    required String privateKeyKey,
    required String? passphraseKey,
  }) async {
    _validateKey(privateKeyKey);

    final String privateKeyPem = await _readRequired(privateKeyKey);
    final String? passphrase =
        passphraseKey == null ? null : await _readOptional(passphraseKey);
    final List<SSHKeyPair> identities;

    try {
      identities = _keyPairParser(privateKeyPem, passphrase);
    } on SSHKeyDecodeError {
      // Also catches SSHKeyDecryptError (a subclass): a corrupt key blob or a
      // wrong passphrase, both of which the user fixes by re-entering material.
      throw const SshCredentialException(
        kind: SshCredentialFailureKind.keyMaterialInvalid,
      );
    } on Object {
      throw const SshCredentialException(
        kind: SshCredentialFailureKind.invalidPrivateKey,
      );
    }

    if (identities.isEmpty) {
      throw const SshCredentialException(
        kind: SshCredentialFailureKind.emptyKeyPairList,
      );
    }

    return SshKeyPairAuthOptions(identities: identities);
  }

  Future<String> _readRequired(String key) async {
    final String? value = await _readOptional(key);

    if (value == null || value.isEmpty) {
      throw const SshCredentialException(
        kind: SshCredentialFailureKind.missingSecret,
      );
    }

    return value;
  }

  Future<String?> _readOptional(String key) async {
    _validateKey(key);

    try {
      return await _valueStore.read(key);
    } on BiometricKeyException catch (exception) {
      // A revoked or absent key is permanent (the wrapped secret can never be
      // decrypted again), so it must self-heal into re-entry; a canceled or
      // otherwise transient prompt only needs another unlock attempt.
      throw SshCredentialException(
        kind: switch (exception.kind) {
          BiometricKeyFailureKind.invalidated ||
          BiometricKeyFailureKind.missing =>
            SshCredentialFailureKind.unlockInvalidated,
          _ => SshCredentialFailureKind.unlockRequired,
        },
      );
    } on SecretEnvelopeException catch (exception) {
      // Exhaustive on purpose: a new SecretEnvelopeFailureKind member must be
      // mapped here explicitly instead of silently degrading into readFailed.
      throw SshCredentialException(
        kind: switch (exception.kind) {
          SecretEnvelopeFailureKind.tampered ||
          SecretEnvelopeFailureKind.supersededScheme =>
            SshCredentialFailureKind.unlockInvalidated,
          SecretEnvelopeFailureKind.malformed =>
            SshCredentialFailureKind.readFailed,
        },
      );
    } on Object {
      throw const SshCredentialException(
        kind: SshCredentialFailureKind.readFailed,
      );
    }
  }

  void _validateKey(String key) {
    if (key.trim().isEmpty) {
      throw const SshCredentialException(
        kind: SshCredentialFailureKind.invalidReference,
      );
    }
  }
}
