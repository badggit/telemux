import 'ssh_target_resolver.dart';

enum HostKeyTrustDecision {
  needsApproval,
  accepted,
  rejected,
}

enum HostKeyAcceptResult {
  stored,
  alreadyTrusted,
  rejected,
}

final class HostKeyPin {
  const HostKeyPin({
    required this.host,
    required this.port,
    required this.keyType,
    required this.fingerprint,
  });

  factory HostKeyPin.normalized({
    required String host,
    required int port,
    required String keyType,
    required String fingerprint,
  }) {
    return HostKeyPin(
      host: HostKeyTrustStore.canonicalizeHost(host),
      port: port,
      keyType: keyType.trim().toLowerCase(),
      fingerprint: fingerprint.trim(),
    );
  }

  final String host;
  final int port;
  final String keyType;
  final String fingerprint;
}

// Trust is decided by fingerprint, scoped to (canonical host, port). keyType is
// recorded metadata only: dartssh2 fingerprints the host key blob but reports
// the negotiated signature algorithm, so one RSA key legitimately appears as
// ssh-rsa, rsa-sha2-256 or rsa-sha2-512 with an identical fingerprint. Scoping
// trust by keyType would both refuse the user's own unchanged server and let a
// MITM that negotiates another algorithm masquerade as a first-use host.
final class HostKeyTrustStore {
  HostKeyTrustStore();

  // Rebuilds a store from persisted records without replaying the accept rule.
  // Restoration never throws: a document that survived decoding must always
  // load, otherwise one bad record would destroy every pin the user trusts.
  factory HostKeyTrustStore.restore(List<HostKeyPin> pins) {
    final HostKeyTrustStore store = HostKeyTrustStore();
    for (final HostKeyPin pin in pins) {
      store._restore(pin);
    }

    return store;
  }

  final List<HostKeyPin> _pins = <HostKeyPin>[];

  // The single host canonicalisation shared by approval, verification,
  // persistence and forget, so a pin written under a raw profile spelling is
  // found again under the resolver-normalized host.
  static String canonicalizeHost(String host) {
    return SshTargetResolver.normalizeHostCandidate(host) ??
        host.trim().toLowerCase();
  }

  List<HostKeyPin> get pins {
    return List<HostKeyPin>.unmodifiable(_pins);
  }

  HostKeyTrustDecision check({
    required String host,
    required int port,
    required String keyType,
    required String fingerprint,
  }) {
    final HostKeyPin candidate = HostKeyPin.normalized(
      host: host,
      port: port,
      keyType: keyType,
      fingerprint: fingerprint,
    );
    final List<HostKeyPin> pinned = _pinsForTarget(candidate);

    if (pinned.isEmpty) {
      return HostKeyTrustDecision.needsApproval;
    }

    if (_matchesAny(pinned, candidate)) {
      return HostKeyTrustDecision.accepted;
    }

    return HostKeyTrustDecision.rejected;
  }

  // Mirrors check exactly: any divergence would let the approval path pin a key
  // that verification would refuse, or vice versa.
  HostKeyAcceptResult accept({
    required String host,
    required int port,
    required String keyType,
    required String fingerprint,
  }) {
    final HostKeyPin candidate = HostKeyPin.normalized(
      host: host,
      port: port,
      keyType: keyType,
      fingerprint: fingerprint,
    );
    final List<HostKeyPin> pinned = _pinsForTarget(candidate);

    if (pinned.isEmpty) {
      _pins.add(candidate);
      return HostKeyAcceptResult.stored;
    }

    if (_matchesAny(pinned, candidate)) {
      return HostKeyAcceptResult.alreadyTrusted;
    }

    return HostKeyAcceptResult.rejected;
  }

  bool removeTarget({required String host, required int port}) {
    final String canonicalHost = canonicalizeHost(host);
    final int countBefore = _pins.length;
    _pins.removeWhere((HostKeyPin pin) {
      return pin.host == canonicalHost && pin.port == port;
    });

    return _pins.length != countBefore;
  }

  // Earlier records win: a later record colliding on (host, port, keyType) is
  // dropped whatever its fingerprint, which also dedupes exact duplicates.
  // Restore is a pure function of the record list, so a given document always
  // yields the same store — but the winner depends on that list's order, and
  // reversing it flips which record survives.
  void _restore(HostKeyPin pin) {
    final HostKeyPin canonical = HostKeyPin.normalized(
      host: pin.host,
      port: pin.port,
      keyType: pin.keyType,
      fingerprint: pin.fingerprint,
    );
    final bool collides = _pins.any((HostKeyPin existing) {
      return existing.host == canonical.host &&
          existing.port == canonical.port &&
          existing.keyType == canonical.keyType;
    });

    if (collides) {
      return;
    }

    _pins.add(canonical);
  }

  List<HostKeyPin> _pinsForTarget(HostKeyPin candidate) {
    return _pins.where((HostKeyPin pin) {
      return pin.host == candidate.host && pin.port == candidate.port;
    }).toList(growable: false);
  }

  bool _matchesAny(List<HostKeyPin> pinned, HostKeyPin candidate) {
    return pinned.any((HostKeyPin pin) {
      return pin.fingerprint == candidate.fingerprint;
    });
  }
}
