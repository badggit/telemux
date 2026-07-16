# SSH Destination Policy

Last reviewed: 2026-07-12

## Scope

TeleMux may perform DNS lookup and SSH only when the user explicitly starts a
connection to a saved SSH target. A target may be any valid IP address or DNS
hostname, including a public address or FQDN. This exception does not authorize
HTTP(S), WebSocket, cloud, update, telemetry, analytics, crash-reporting,
remote-config, hosted-asset, or unrelated background traffic.

## Confirmed facts

- Connection profiles accept a non-empty IP address or DNS hostname, while
  rejecting URI-shaped input and invalid host syntax.
- The connection path resolves a hostname before the SSH socket is opened. A
  literal address becomes the only candidate; a resolved hostname supplies its
  candidate addresses in resolver order.
- Socket connection failures may advance to the next resolved address. Host-key
  and authentication failures do not cause fallback to another address.
- Host-key trust is keyed by the normalized host the user entered and its port,
  rather than a transient resolved address. First use requires user approval;
  a changed pinned key is rejected.
- Target resolution occurs before credential resolution. A failed resolution
  produces a sanitized connection failure without reading credentials.
- Android declares `INTERNET` only because SSH and DNS require it. The current
  source has no boot receiver, deep link, camera, media, or external-URL
  surface. Foreground-service, notification, and biometric permissions support
  visible Live continuity and local device authentication; they do not grant a
  network destination.

## Allowed and rejected input

Allowed connection targets are valid literal IPv4 or IPv6 addresses and valid
DNS hostnames. The user must explicitly select the saved profile before a
lookup or socket connection is attempted.

The input boundary rejects empty values, URI-shaped strings, malformed numeric
addresses, malformed DNS hostnames, and names that cannot resolve. It does not
categorize a target as local or public. Network protocols and destinations that
are not the DNS-and-SSH path for the selected profile remain prohibited.

## Required order before socket connect

1. Read the saved profile after an explicit user connection action.
2. Normalize and validate the host, port, and username without reading secret
   credentials.
3. Resolve a hostname, or retain the literal IP as the sole candidate.
4. Resolve credentials only after a usable target result exists.
5. Attempt SSH candidates in order, retrying only after socket connection
   failure.
6. Verify or pin the SSH host key using the normalized original host and port.
7. Authenticate, then start tmux interaction only through the authenticated
   SSH session.

Recovery may reuse an authenticated session or ask the user to confirm a saved
Live resume. It must not create a connection to an unconfirmed profile or a
new network destination.

## Evidence expected

Future release evidence should include:

- unit tests for literal IPs, valid public and local DNS names, malformed or
  URI-shaped input, lookup failure, and candidate ordering;
- tests proving credentials are not read before target resolution and that only
  socket failures use DNS-address fallback;
- tests or review evidence for mandatory host-key verification and pinning;
- Android manifest and dependency review proving no component introduces HTTP,
  WebSocket, cloud, telemetry, analytics, crash reporting, remote config,
  hosted-asset, or unsolicited background traffic;
- release APK string scans for those prohibited runtime surfaces;
- packet capture for an exercised explicit connection, showing only any
  necessary name-resolution traffic and SSH to the selected destination.

Static scans and unit tests do not by themselves prove runtime behavior.

## Assumptions / pending verification

- Real-device packet-capture evidence for the final artifact remains required.
- Real SSH/tmux verification must exercise a literal IP and a DNS hostname,
  including host-key first use, mismatch, and socket-only fallback behavior.
- Private-key SSH connection is implemented as a two-socket flow: a no-secret
  host-key probe gates the read of PEM/passphrase material, then a credentialed
  reconnect re-verifies the same host key. The accepted residual risk is the
  TOCTOU gap between the two sockets. Real-device runtime evidence for this path
  is still pending.
- This policy is evidence-oriented and does not claim SOC2 compliance.
