import 'dart:async';

import 'package:flutter/services.dart';

enum BiometricKeyAvailability { available, unavailable }

// Outcome of a non-authenticating probe of the credential KEK. `valid` means the
// key can still decrypt saved secrets; `invalidated`/`missing` mean the wrapped
// secrets are permanently undecryptable (fingerprint enrollment changed or the
// entry is gone) and must be wiped; `unavailable` means the state could not be
// determined right now, so nothing should be destroyed.
enum BiometricKeyProbe { valid, invalidated, missing, unavailable }

enum BiometricKeyFailureKind {
  canceled,
  authFailed,
  foregroundRequired,
  invalidated,
  unavailable,
  timeout,
  unknown,

  // The KEK entry is absent from the Keystore or unusable as a SecretKey.
  // Permanent: existing wrapped blobs are unrecoverable and the key is safe to
  // regenerate. Contrast with `unavailable` ("not right now, destroy nothing")
  // and `invalidated` ("the key exists but the system revoked it").
  missing,
}

final class BiometricKeyException implements Exception {
  const BiometricKeyException({required this.kind});

  final BiometricKeyFailureKind kind;

  @override
  String toString() {
    return 'Biometric key operation failed: ${kind.name}';
  }
}

abstract interface class BiometricKeyChannel {
  Future<BiometricKeyAvailability> status();

  Future<BiometricKeyProbe> probe();

  Future<Uint8List> wrap(Uint8List data);

  Future<Uint8List> unwrap(Uint8List blob);

  Future<void> deleteKey();
}

// Dart facade over the native biometric-bound Keystore key. Maps the native
// PlatformException codes to typed failure kinds and bounds wrap/unwrap with a
// timeout so a lost native reply can never wedge a caller waiting on a prompt.
final class MethodChannelBiometricKey implements BiometricKeyChannel {
  const MethodChannelBiometricKey({
    this._channel = const MethodChannel(channelName),
    this._operationTimeout = const Duration(seconds: 60),
  });

  static const String channelName = 'com.badggit.telemux/biometric_key';

  final MethodChannel _channel;
  final Duration _operationTimeout;

  @override
  Future<BiometricKeyAvailability> status() async {
    try {
      final String? result = await _channel.invokeMethod<String>('status');
      return result == 'available'
          ? BiometricKeyAvailability.available
          : BiometricKeyAvailability.unavailable;
    } on MissingPluginException {
      return BiometricKeyAvailability.unavailable;
    } on PlatformException {
      return BiometricKeyAvailability.unavailable;
    }
  }

  // Never authenticates: the native probe is a synchronous status query like
  // status(), so a plugin/platform failure resolves to `unavailable` (destroy
  // nothing) rather than throwing.
  @override
  Future<BiometricKeyProbe> probe() async {
    try {
      final String? result = await _channel.invokeMethod<String>(
        'probeCredentialKey',
      );
      return _probeForCode(result);
    } on MissingPluginException {
      return BiometricKeyProbe.unavailable;
    } on PlatformException {
      return BiometricKeyProbe.unavailable;
    }
  }

  @override
  Future<Uint8List> wrap(Uint8List data) {
    return _invokeCrypto('wrap', data);
  }

  @override
  Future<Uint8List> unwrap(Uint8List blob) {
    return _invokeCrypto('unwrap', blob);
  }

  @override
  Future<void> deleteKey() async {
    try {
      await _channel.invokeMethod<void>('deleteKey');
    } on MissingPluginException {
      return;
    } on PlatformException catch (exception) {
      throw BiometricKeyException(kind: _kindForCode(exception.code));
    }
  }

  Future<Uint8List> _invokeCrypto(String method, Uint8List argument) async {
    try {
      final Uint8List? result = await _channel
          .invokeMethod<Uint8List>(method, argument)
          .timeout(_operationTimeout);
      if (result == null) {
        throw const BiometricKeyException(
          kind: BiometricKeyFailureKind.unknown,
        );
      }
      return result;
    } on TimeoutException {
      throw const BiometricKeyException(kind: BiometricKeyFailureKind.timeout);
    } on MissingPluginException {
      throw const BiometricKeyException(
        kind: BiometricKeyFailureKind.unavailable,
      );
    } on PlatformException catch (exception) {
      throw BiometricKeyException(kind: _kindForCode(exception.code));
    }
  }

  static BiometricKeyProbe _probeForCode(String? code) {
    return switch (code) {
      'valid' => BiometricKeyProbe.valid,
      'invalidated' => BiometricKeyProbe.invalidated,
      'missing' => BiometricKeyProbe.missing,
      // Any unrecognized or null reply fails safe: treat it as "cannot tell
      // right now" so the caller never wipes on an ambiguous answer.
      _ => BiometricKeyProbe.unavailable,
    };
  }

  static BiometricKeyFailureKind _kindForCode(String code) {
    return switch (code) {
      'auth_canceled' => BiometricKeyFailureKind.canceled,
      'auth_failed' => BiometricKeyFailureKind.authFailed,
      'foreground_required' => BiometricKeyFailureKind.foregroundRequired,
      'key_invalidated' => BiometricKeyFailureKind.invalidated,
      'key_missing' => BiometricKeyFailureKind.missing,
      'unavailable' => BiometricKeyFailureKind.unavailable,
      // Another prompt owner holds the native single-flight slot; the operation
      // never started, so it is momentarily unavailable rather than a failure.
      'auth_in_progress' => BiometricKeyFailureKind.unavailable,
      _ => BiometricKeyFailureKind.unknown,
    };
  }
}
