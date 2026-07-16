enum TerminalResumeMode { livePane }

final class TerminalResumeDescriptorException implements Exception {
  const TerminalResumeDescriptorException();

  @override
  String toString() {
    return 'Terminal resume descriptor is invalid.';
  }
}

final class TerminalResumeDescriptor {
  TerminalResumeDescriptor({
    required this.profileReference,
    required this.sessionId,
    required this.paneId,
  }) {
    if (!isValidProfileReference(profileReference) ||
        !isCanonicalSessionId(sessionId) ||
        !isCanonicalPaneId(paneId)) {
      throw const TerminalResumeDescriptorException();
    }
  }

  static const int currentVersion = 1;

  final String profileReference;
  final String sessionId;
  final String paneId;
  final TerminalResumeMode mode = TerminalResumeMode.livePane;
  final bool unfinished = true;

  static bool isValidProfileReference(String value) {
    return value.trim().isNotEmpty;
  }

  static bool isCanonicalSessionId(String value) {
    return _isCanonicalTmuxId(value, prefix: r'$');
  }

  static bool isCanonicalPaneId(String value) {
    return _isCanonicalTmuxId(value, prefix: '%');
  }

  static bool _isCanonicalTmuxId(String value, {required String prefix}) {
    return value.length > 1 &&
        value.startsWith(prefix) &&
        value.codeUnits
            .skip(1)
            .every((int codeUnit) => codeUnit >= 48 && codeUnit <= 57);
  }

  @override
  bool operator ==(Object other) {
    return other is TerminalResumeDescriptor &&
        other.profileReference == profileReference &&
        other.sessionId == sessionId &&
        other.paneId == paneId &&
        other.mode == mode &&
        other.unfinished == unfinished;
  }

  @override
  int get hashCode {
    return Object.hash(profileReference, sessionId, paneId, mode, unfinished);
  }
}
