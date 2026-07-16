import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/providers/active_connection_provider.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';

// Exposes the interactive client of the active connection while a usable
// session is present, mirroring tmuxWorkspaceExecClientProvider so callers can
// open PTY-backed streams without reaching into the connection state directly.
final Provider<SshInteractiveClient?> activeInteractiveClientProvider =
    Provider<SshInteractiveClient?>((Ref ref) {
  final ActiveConnectionState connection = ref.watch(activeConnectionProvider);
  if (!connection.hasUsableSession) {
    return null;
  }

  return connection.interactiveClient;
});
