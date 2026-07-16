import 'dart:convert';

import 'host_key_trust_store.dart';

abstract interface class HostKeyTrustCodec {
  String encodePins(List<HostKeyPin> pins);

  List<HostKeyPin> decodePins(String encodedPins);
}

enum HostKeyTrustCodecFailureKind {
  malformedData,
  unsupportedVersion,
}

final class HostKeyTrustCodecException implements Exception {
  const HostKeyTrustCodecException({
    required this.kind,
  });

  final HostKeyTrustCodecFailureKind kind;

  @override
  String toString() {
    return 'Host key trust codec failed: ${kind.name}';
  }
}

final class JsonHostKeyTrustCodec implements HostKeyTrustCodec {
  const JsonHostKeyTrustCodec();

  static const int _version = 1;

  @override
  String encodePins(List<HostKeyPin> pins) {
    final List<Map<String, Object?>> encodedPins = pins.map(
      (HostKeyPin pin) {
        final HostKeyPin normalized = HostKeyPin.normalized(
          host: pin.host,
          port: pin.port,
          keyType: pin.keyType,
          fingerprint: pin.fingerprint,
        );

        return <String, Object?>{
          'host': normalized.host,
          'port': normalized.port,
          'keyType': normalized.keyType,
          'fingerprint': normalized.fingerprint,
        };
      },
    ).toList(growable: false);

    return jsonEncode(
      <String, Object?>{
        'version': _version,
        'pins': encodedPins,
      },
    );
  }

  @override
  List<HostKeyPin> decodePins(String encodedPins) {
    final Object? decoded = _decodeJson(encodedPins);
    final Map<String, Object?> document = _readMap(decoded);
    final Object? version = document['version'];
    if (version != _version) {
      throw const HostKeyTrustCodecException(
        kind: HostKeyTrustCodecFailureKind.unsupportedVersion,
      );
    }

    final Object? pinsValue = document['pins'];
    if (pinsValue is! List<Object?>) {
      throw const HostKeyTrustCodecException(
        kind: HostKeyTrustCodecFailureKind.malformedData,
      );
    }

    return pinsValue.map(_readPin).toList(growable: false);
  }

  Object? _decodeJson(String encodedPins) {
    try {
      return jsonDecode(encodedPins) as Object?;
    } on FormatException {
      throw const HostKeyTrustCodecException(
        kind: HostKeyTrustCodecFailureKind.malformedData,
      );
    }
  }

  Map<String, Object?> _readMap(Object? value) {
    if (value is! Map<Object?, Object?>) {
      throw const HostKeyTrustCodecException(
        kind: HostKeyTrustCodecFailureKind.malformedData,
      );
    }

    final Map<String, Object?> result = <String, Object?>{};
    for (final MapEntry<Object?, Object?> entry in value.entries) {
      final Object? key = entry.key;
      if (key is! String) {
        throw const HostKeyTrustCodecException(
          kind: HostKeyTrustCodecFailureKind.malformedData,
        );
      }

      result[key] = entry.value;
    }

    return result;
  }

  HostKeyPin _readPin(Object? value) {
    final Map<String, Object?> pin = _readMap(value);
    final String host = _readString(pin, 'host');
    final int port = _readPort(pin, 'port');
    final String keyType = _readString(pin, 'keyType');
    final String fingerprint = _readString(pin, 'fingerprint');

    if (host.trim().isEmpty ||
        keyType.trim().isEmpty ||
        fingerprint.trim().isEmpty) {
      throw const HostKeyTrustCodecException(
        kind: HostKeyTrustCodecFailureKind.malformedData,
      );
    }

    return HostKeyPin.normalized(
      host: host,
      port: port,
      keyType: keyType,
      fingerprint: fingerprint,
    );
  }

  String _readString(Map<String, Object?> value, String fieldName) {
    final Object? fieldValue = value[fieldName];
    if (fieldValue is! String) {
      throw const HostKeyTrustCodecException(
        kind: HostKeyTrustCodecFailureKind.malformedData,
      );
    }

    return fieldValue;
  }

  int _readPort(Map<String, Object?> value, String fieldName) {
    final Object? fieldValue = value[fieldName];
    if (fieldValue is! int || fieldValue < 1 || fieldValue > 65535) {
      throw const HostKeyTrustCodecException(
        kind: HostKeyTrustCodecFailureKind.malformedData,
      );
    }

    return fieldValue;
  }
}
