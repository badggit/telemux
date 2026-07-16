import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/security/ssh_target_resolver.dart';

void main() {
  group('SshTargetResolver', () {
    test('accepts direct public IPv4 and IPv6 addresses without DNS', () async {
      final _FakeAddressResolver addressResolver = _FakeAddressResolver(
        addresses: const <InternetAddress>[],
      );
      final SshTargetResolver resolver = SshTargetResolver(
        addressResolver: addressResolver,
      );

      for (final String target in <String>['8.8.8.8', '2001:4860:4860::8888']) {
        final SshTargetResolutionResult result = await resolver.resolve(target);

        expect(result.resolved, isTrue, reason: target);
        expect(result.reason, SshTargetResolutionReason.directAddress);
        expect(result.host, target);
        expect(result.addresses.single.address, target);
      }
      expect(addressResolver.requestedHosts, isEmpty);
    });

    test(
      'resolves arbitrary DNS hostnames to public address candidates',
      () async {
        final _FakeAddressResolver addressResolver = _FakeAddressResolver(
          addresses: <InternetAddress>[
            InternetAddress('203.0.113.10'),
            InternetAddress('2001:db8::10'),
          ],
        );
        final SshTargetResolver resolver = SshTargetResolver(
          addressResolver: addressResolver,
        );

        final SshTargetResolutionResult result = await resolver.resolve(
          'SHELL.Example.COM',
        );

        expect(result.resolved, isTrue);
        expect(result.reason, SshTargetResolutionReason.hostname);
        expect(result.host, 'shell.example.com');
        expect(
          result.addresses.map((InternetAddress address) => address.address),
          <String>['203.0.113.10', '2001:db8::10'],
        );
        expect(addressResolver.requestedHosts, <String>['shell.example.com']);
      },
    );

    test('normalizes a trailing DNS root dot before resolution', () async {
      final _FakeAddressResolver addressResolver = _FakeAddressResolver(
        addresses: <InternetAddress>[InternetAddress('203.0.113.11')],
      );
      final SshTargetResolver resolver = SshTargetResolver(
        addressResolver: addressResolver,
      );

      final SshTargetResolutionResult result = await resolver.resolve(
        'SHELL.Example.COM.',
      );

      expect(result.resolved, isTrue);
      expect(result.host, 'shell.example.com');
      expect(addressResolver.requestedHosts, <String>['shell.example.com']);
    });

    test('rejects empty and URI values without DNS lookup', () async {
      final _FakeAddressResolver addressResolver = _FakeAddressResolver(
        addresses: const <InternetAddress>[],
      );
      final SshTargetResolver resolver = SshTargetResolver(
        addressResolver: addressResolver,
      );

      final SshTargetResolutionResult empty = await resolver.resolve('  ');
      final SshTargetResolutionResult uri = await resolver.resolve(
        'ssh://shell.example.com',
      );
      final SshTargetResolutionResult schemeOnlyUri = await resolver.resolve(
        'ssh:shell.example.com',
      );

      expect(empty.resolved, isFalse);
      expect(empty.reason, SshTargetResolutionReason.empty);
      expect(uri.resolved, isFalse);
      expect(uri.reason, SshTargetResolutionReason.uri);
      expect(schemeOnlyUri.resolved, isFalse);
      expect(schemeOnlyUri.reason, SshTargetResolutionReason.uri);
      expect(addressResolver.requestedHosts, isEmpty);
    });

    test(
      'rejects invalid and unresolved hostnames with sanitized results',
      () async {
        final _ThrowingAddressResolver addressResolver =
            _ThrowingAddressResolver();
        final SshTargetResolver resolver = SshTargetResolver(
          addressResolver: addressResolver,
        );

        final SshTargetResolutionResult invalid = await resolver.resolve(
          '999.999.999.999',
        );
        final SshTargetResolutionResult unresolved = await resolver.resolve(
          'shell.example.com',
        );

        expect(invalid.resolved, isFalse);
        expect(invalid.reason, SshTargetResolutionReason.invalidHost);
        expect(unresolved.resolved, isFalse);
        expect(unresolved.reason, SshTargetResolutionReason.unresolved);
        expect(addressResolver.requestedHosts, <String>['shell.example.com']);
      },
    );
  });
}

final class _FakeAddressResolver implements SshTargetAddressResolver {
  _FakeAddressResolver({required List<InternetAddress> addresses})
    : _addresses = addresses;

  final List<InternetAddress> _addresses;
  final List<String> requestedHosts = <String>[];

  @override
  Future<List<InternetAddress>> resolve(String host) async {
    requestedHosts.add(host);
    return _addresses;
  }
}

final class _ThrowingAddressResolver implements SshTargetAddressResolver {
  final List<String> requestedHosts = <String>[];

  @override
  Future<List<InternetAddress>> resolve(String host) async {
    requestedHosts.add(host);
    throw const SocketException('lookup failed');
  }
}
