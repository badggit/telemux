import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

enum SecretEnvelopeFailureKind { malformed, tampered, supersededScheme }

final class SecretEnvelopeException implements Exception {
  const SecretEnvelopeException({required this.kind});

  final SecretEnvelopeFailureKind kind;

  @override
  String toString() {
    return 'Secret envelope operation failed: ${kind.name}';
  }
}

// Self-describing AES-GCM-256 envelope keyed by a caller-supplied 32-byte DEK.
// Encoding: prefix + base64(nonce(12) ++ cipherText ++ mac(16)). The GCM AAD
// binds both the scheme prefix and the caller's storage key, so a blob can
// neither be replayed under another scheme nor re-filed into another slot.
final class SecretEnvelopeCodec {
  SecretEnvelopeCodec({AesGcm? algorithm})
    : _algorithm = algorithm ?? AesGcm.with256bits();

  static const String _prefix = 'tmxk2:';
  static const String _retiredPrefix = 'tmxk1:';
  static const int _nonceLength = 12;
  static const int _macLength = 16;

  final AesGcm _algorithm;

  // Injective composition: _prefix is a fixed-length constant ending in ':',
  // so two different storage keys can never produce the same AAD.
  static Uint8List _aadFor(String storageKey) {
    return Uint8List.fromList(utf8.encode('$_prefix$storageKey'));
  }

  // True for ANY known scheme, current or retired: a tmxk1: blob is still our
  // envelope (just no longer openable), and must never be mistaken for
  // foreign plaintext by callers routing on this check.
  bool isEnvelope(String value) {
    return value.startsWith(_prefix) || value.startsWith(_retiredPrefix);
  }

  bool isSupersededScheme(String value) {
    return value.startsWith(_retiredPrefix);
  }

  Future<String> seal(
    String plaintext,
    String storageKey,
    List<int> dek,
  ) async {
    final SecretKey secretKey = SecretKey(dek);
    final List<int> nonce = _algorithm.newNonce();
    final SecretBox box = await _algorithm.encrypt(
      utf8.encode(plaintext),
      secretKey: secretKey,
      nonce: nonce,
      aad: _aadFor(storageKey),
    );
    final Uint8List concatenation = box.concatenation();
    return '$_prefix${base64.encode(concatenation)}';
  }

  Future<String> open(
    String envelope,
    String storageKey,
    List<int> dek,
  ) async {
    // A retired-scheme blob is rejected before any cryptography: it can never
    // authenticate under the current AAD, so attempting GCM would only
    // misreport it as tampered.
    if (isSupersededScheme(envelope)) {
      throw const SecretEnvelopeException(
        kind: SecretEnvelopeFailureKind.supersededScheme,
      );
    }
    if (!envelope.startsWith(_prefix)) {
      throw const SecretEnvelopeException(
        kind: SecretEnvelopeFailureKind.malformed,
      );
    }
    final SecretBox box = _decodeBox(envelope);
    final SecretKey secretKey = SecretKey(dek);
    try {
      final List<int> clearText = await _algorithm.decrypt(
        box,
        secretKey: secretKey,
        aad: _aadFor(storageKey),
      );
      return utf8.decode(clearText);
    } on SecretBoxAuthenticationError {
      throw const SecretEnvelopeException(
        kind: SecretEnvelopeFailureKind.tampered,
      );
    } on FormatException {
      throw const SecretEnvelopeException(
        kind: SecretEnvelopeFailureKind.malformed,
      );
    }
  }

  SecretBox _decodeBox(String envelope) {
    final String encoded = envelope.substring(_prefix.length);
    final Uint8List data = _decodeBase64(encoded);
    if (data.length < _nonceLength + _macLength) {
      throw const SecretEnvelopeException(
        kind: SecretEnvelopeFailureKind.malformed,
      );
    }
    return SecretBox.fromConcatenation(
      data,
      nonceLength: _nonceLength,
      macLength: _macLength,
    );
  }

  Uint8List _decodeBase64(String encoded) {
    try {
      return base64.decode(encoded);
    } on FormatException {
      throw const SecretEnvelopeException(
        kind: SecretEnvelopeFailureKind.malformed,
      );
    }
  }
}
