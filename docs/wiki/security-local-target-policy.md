# SSH Target Resolution

## Overview

TeleMux accepts a user-selected SSH target as a literal IP address or a DNS
hostname. The resolver is a narrow security boundary: it validates input,
normalizes the original host used for host-key trust, resolves hostnames, and
returns ordered address candidates. It does not decide whether an address is
local or public.

## Where it lives

- `lib/services/security/ssh_target_resolver.dart` defines target parsing and
  resolver interfaces.
- `test/services/security/ssh_target_resolver_test.dart` covers pure validation
  and injected lookup behavior.
- `lib/providers/active_connection_provider.dart` resolves the profile target
  before it resolves a credential.
- `lib/services/ssh/ssh_connection_lifecycle.dart` consumes the result before
  opening an SSH socket.

## Behavior

The resolver trims input and rejects empty candidates, URI-shaped strings,
malformed numeric addresses, and malformed DNS hostnames. It accepts IPv4,
IPv6, and valid DNS labels, including public IP addresses and FQDNs.

A literal IP returns one candidate without DNS. A hostname is normalized for
host-key trust and resolved through an injected address lookup boundary. Lookup
errors or an empty result produce a sanitized unresolved result; raw resolver
details are not surfaced to UI state or logs.

`SshTargetResolver.normalizeHostCandidate` is no longer only the resolver's own
normalisation: it now backs `HostKeyTrustStore.canonicalizeHost` (with a
trim + lowercase fallback), which is the **single** canonicalisation shared by
host-key approval, verification, restore, and forget. Approval under a raw
`profile.host` and verification under the resolver-normalised host therefore
converge on one pin. Any new host-key call site must route through
`canonicalizeHost`; a raw string comparison splits one target into two pins and
quietly reopens first-use approval for an already-trusted host.

The connection lifecycle tries resolved candidates in order only after a socket
connection failure. It must not advance after a host-key or authentication
failure, because those failures are security decisions for the original host.

## Constraints and gotchas

- URI support is intentionally absent. Host and port are separate profile
  fields, so `ssh://...` input is rejected.
- Target resolution is not host-key verification. First use still requires
  explicit approval, and a later key that does not match any pin for the
  canonical (host, port) is rejected — including under a key type never seen
  before, which previously fell through to a benign first-use approval sheet.
  Recovery from a legitimate re-key is the explicit `Forget host key` action,
  not a silent re-approval. See
  [Host Key Trust Persistence](./security-host-key-trust-persistence.md).
- Resolution runs before credential access. This prevents a malformed or
  unresolvable target from triggering secret reads.
- The resolver permits only the DNS lookup required for an explicit
  user-initiated SSH connection. It does not authorize HTTP(S), WebSocket,
  telemetry, updates, or background destination discovery.

## Related

- [SSH Destination Policy](./security-local-only-runtime-policy.md)
- [SSH Connection Lifecycle](./security-ssh-connection-lifecycle.md)
- [Connection Profiles](./feature-connection-profiles.md)
