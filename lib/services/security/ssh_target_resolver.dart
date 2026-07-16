import 'dart:io';

abstract interface class SshTargetAddressResolver {
  Future<List<InternetAddress>> resolve(String host);
}

final class SystemSshTargetAddressResolver implements SshTargetAddressResolver {
  const SystemSshTargetAddressResolver();

  @override
  Future<List<InternetAddress>> resolve(String host) {
    return InternetAddress.lookup(host);
  }
}

enum SshTargetResolutionReason {
  directAddress,
  hostname,
  empty,
  uri,
  invalidHost,
  unresolved,
}

sealed class SshTargetResolutionResult {
  const SshTargetResolutionResult();

  bool get resolved;

  SshTargetResolutionReason get reason;

  List<InternetAddress> get addresses;

  String? get host;
}

final class SshTargetResolver {
  const SshTargetResolver({required SshTargetAddressResolver addressResolver})
    : _addressResolver = addressResolver;

  final SshTargetAddressResolver _addressResolver;

  static bool isValidHostCandidate(String value) {
    return _parse(value).isValid;
  }

  static String? normalizeHostCandidate(String value) {
    final _SshTargetCandidate candidate = _parse(value);
    return candidate.isValid ? candidate.host : null;
  }

  Future<SshTargetResolutionResult> resolve(String target) async {
    final _SshTargetCandidate candidate = _parse(target);
    if (!candidate.isValid) {
      return _RejectedSshTargetResolution(candidate.reason);
    }

    final InternetAddress? address = candidate.address;
    if (address != null) {
      return _ResolvedSshTargetResolution(
        host: candidate.host!,
        reason: SshTargetResolutionReason.directAddress,
        addresses: <InternetAddress>[address],
      );
    }

    final List<InternetAddress> addresses;
    try {
      addresses = await _addressResolver.resolve(candidate.host!);
    } on Object {
      return const _RejectedSshTargetResolution(
        SshTargetResolutionReason.unresolved,
      );
    }

    if (addresses.isEmpty) {
      return const _RejectedSshTargetResolution(
        SshTargetResolutionReason.unresolved,
      );
    }

    return _ResolvedSshTargetResolution(
      host: candidate.host!,
      reason: SshTargetResolutionReason.hostname,
      addresses: addresses,
    );
  }
}

final class _ResolvedSshTargetResolution extends SshTargetResolutionResult {
  _ResolvedSshTargetResolution({
    required this.host,
    required this.reason,
    required List<InternetAddress> addresses,
  }) : addresses = List<InternetAddress>.unmodifiable(addresses);

  @override
  final bool resolved = true;

  @override
  final String host;

  @override
  final SshTargetResolutionReason reason;

  @override
  final List<InternetAddress> addresses;
}

final class _RejectedSshTargetResolution extends SshTargetResolutionResult {
  const _RejectedSshTargetResolution(this.reason);

  @override
  final bool resolved = false;

  @override
  final String? host = null;

  @override
  final List<InternetAddress> addresses = const <InternetAddress>[];

  @override
  final SshTargetResolutionReason reason;
}

final class _SshTargetCandidate {
  const _SshTargetCandidate._({
    required this.isValid,
    required this.reason,
    this.host,
    this.address,
  });

  factory _SshTargetCandidate.validAddress(InternetAddress address) {
    return _SshTargetCandidate._(
      isValid: true,
      reason: SshTargetResolutionReason.directAddress,
      host: address.address,
      address: address,
    );
  }

  factory _SshTargetCandidate.validHostname(String host) {
    return _SshTargetCandidate._(
      isValid: true,
      reason: SshTargetResolutionReason.hostname,
      host: host,
    );
  }

  factory _SshTargetCandidate.invalid(SshTargetResolutionReason reason) {
    return _SshTargetCandidate._(isValid: false, reason: reason);
  }

  final bool isValid;
  final SshTargetResolutionReason reason;
  final String? host;
  final InternetAddress? address;
}

_SshTargetCandidate _parse(String value) {
  final String candidate = value.trim();
  if (candidate.isEmpty) {
    return _SshTargetCandidate.invalid(SshTargetResolutionReason.empty);
  }

  if (candidate.contains('://') ||
      RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*:').hasMatch(candidate)) {
    return _SshTargetCandidate.invalid(SshTargetResolutionReason.uri);
  }

  final InternetAddress? address = InternetAddress.tryParse(candidate);
  if (address != null) {
    return _SshTargetCandidate.validAddress(address);
  }

  final String hostname = candidate.endsWith('.')
      ? candidate.substring(0, candidate.length - 1)
      : candidate;
  if (RegExp(r'^[0-9.]+$').hasMatch(hostname) || !_isDnsHostname(hostname)) {
    return _SshTargetCandidate.invalid(SshTargetResolutionReason.invalidHost);
  }

  return _SshTargetCandidate.validHostname(hostname.toLowerCase());
}

bool _isDnsHostname(String value) {
  if (value.length > 253 || value.isEmpty || value.endsWith('.')) {
    return false;
  }

  final List<String> labels = value.split('.');
  if (labels.any((String label) => label.isEmpty || label.length > 63)) {
    return false;
  }

  final RegExp labelPattern = RegExp(
    r'^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?$',
  );
  return labels.every(labelPattern.hasMatch);
}
