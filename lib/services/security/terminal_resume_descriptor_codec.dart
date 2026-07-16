import 'dart:convert';

import 'package:telemux/models/terminal_resume_descriptor.dart';

abstract interface class TerminalResumeDescriptorCodec {
  String encode(TerminalResumeDescriptor descriptor);

  TerminalResumeDescriptor decode(String encoded);
}

enum TerminalResumeDescriptorCodecFailureKind {
  malformedJson,
  malformedDocument,
  unsupportedVersion,
  invalidDescriptor,
}

final class TerminalResumeDescriptorCodecException implements Exception {
  const TerminalResumeDescriptorCodecException({required this.kind});

  final TerminalResumeDescriptorCodecFailureKind kind;

  @override
  String toString() {
    return 'Terminal resume descriptor codec failed: ${kind.name}';
  }
}

final class JsonTerminalResumeDescriptorCodec
    implements TerminalResumeDescriptorCodec {
  const JsonTerminalResumeDescriptorCodec();

  static const Set<String> _documentFields = <String>{
    'version',
    'profileReference',
    'sessionId',
    'paneId',
    'mode',
    'unfinished',
  };

  @override
  String encode(TerminalResumeDescriptor descriptor) {
    return jsonEncode(<String, Object?>{
      'version': TerminalResumeDescriptor.currentVersion,
      'profileReference': descriptor.profileReference,
      'sessionId': descriptor.sessionId,
      'paneId': descriptor.paneId,
      'mode': descriptor.mode.name,
      'unfinished': descriptor.unfinished,
    });
  }

  @override
  TerminalResumeDescriptor decode(String encoded) {
    final Map<String, Object?> document = _readMap(_decodeJson(encoded));
    final int version = _readVersion(document);
    _validateDocumentFields(document);

    if (version != TerminalResumeDescriptor.currentVersion) {
      throw const TerminalResumeDescriptorCodecException(
        kind: TerminalResumeDescriptorCodecFailureKind.unsupportedVersion,
      );
    }

    final String mode = _readString(document, 'mode');
    final bool unfinished = _readBool(document, 'unfinished');
    if (mode != TerminalResumeMode.livePane.name || !unfinished) {
      throw const TerminalResumeDescriptorCodecException(
        kind: TerminalResumeDescriptorCodecFailureKind.invalidDescriptor,
      );
    }

    try {
      return TerminalResumeDescriptor(
        profileReference: _readString(document, 'profileReference'),
        sessionId: _readString(document, 'sessionId'),
        paneId: _readString(document, 'paneId'),
      );
    } on TerminalResumeDescriptorException {
      throw const TerminalResumeDescriptorCodecException(
        kind: TerminalResumeDescriptorCodecFailureKind.invalidDescriptor,
      );
    }
  }

  Object? _decodeJson(String encoded) {
    try {
      return jsonDecode(encoded);
    } on FormatException {
      throw const TerminalResumeDescriptorCodecException(
        kind: TerminalResumeDescriptorCodecFailureKind.malformedJson,
      );
    }
  }

  Map<String, Object?> _readMap(Object? value) {
    if (value is! Map<Object?, Object?>) {
      throw const TerminalResumeDescriptorCodecException(
        kind: TerminalResumeDescriptorCodecFailureKind.malformedDocument,
      );
    }

    final Map<String, Object?> document = <String, Object?>{};
    for (final MapEntry<Object?, Object?> entry in value.entries) {
      if (entry.key is! String) {
        throw const TerminalResumeDescriptorCodecException(
          kind: TerminalResumeDescriptorCodecFailureKind.malformedDocument,
        );
      }

      document[entry.key as String] = entry.value;
    }

    return document;
  }

  int _readVersion(Map<String, Object?> document) {
    final Object? value = document['version'];
    if (value is! int) {
      throw const TerminalResumeDescriptorCodecException(
        kind: TerminalResumeDescriptorCodecFailureKind.malformedDocument,
      );
    }

    return value;
  }

  void _validateDocumentFields(Map<String, Object?> document) {
    if (document.length != _documentFields.length ||
        !document.keys.every(_documentFields.contains)) {
      throw const TerminalResumeDescriptorCodecException(
        kind: TerminalResumeDescriptorCodecFailureKind.malformedDocument,
      );
    }
  }

  String _readString(Map<String, Object?> document, String fieldName) {
    final Object? value = document[fieldName];
    if (value is! String) {
      throw const TerminalResumeDescriptorCodecException(
        kind: TerminalResumeDescriptorCodecFailureKind.malformedDocument,
      );
    }

    return value;
  }

  bool _readBool(Map<String, Object?> document, String fieldName) {
    final Object? value = document[fieldName];
    if (value is! bool) {
      throw const TerminalResumeDescriptorCodecException(
        kind: TerminalResumeDescriptorCodecFailureKind.malformedDocument,
      );
    }

    return value;
  }
}
