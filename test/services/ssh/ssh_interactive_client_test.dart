import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/ssh/ssh_interactive_client.dart';

void main() {
  group('SshPtyConfig', () {
    test('exposes conservative terminal defaults', () {
      const SshPtyConfig pty = SshPtyConfig();

      expect(pty.cols, 80);
      expect(pty.rows, 24);
      expect(pty.type, 'xterm-256color');
    });

    test('retains explicitly configured geometry and type', () {
      const SshPtyConfig pty = SshPtyConfig(cols: 120, rows: 40, type: 'xterm');

      expect(pty.cols, 120);
      expect(pty.rows, 40);
      expect(pty.type, 'xterm');
    });
  });

  group('SshInteractiveException', () {
    test('preserves the failure kind it was constructed with', () {
      const SshInteractiveException exception =
          SshInteractiveException(SshInteractiveFailureKind.ptyOpenFailed);

      expect(exception.kind, SshInteractiveFailureKind.ptyOpenFailed);
    });

    test('renders the failure kind name in toString', () {
      const SshInteractiveException exception =
          SshInteractiveException(SshInteractiveFailureKind.ptyRejected);

      expect(exception.toString(), contains('ptyRejected'));
    });

    test('carries only the kind name for every failure kind', () {
      for (final SshInteractiveFailureKind kind
          in SshInteractiveFailureKind.values) {
        final SshInteractiveException exception = SshInteractiveException(kind);

        expect(exception.kind, kind);
        expect(exception.toString(), contains(kind.name));
      }
    });

    test('never leaks host, command, or payload details in toString', () {
      // Construct with only a kind: no host/user/pane/command/payload is ever
      // passed in, so the sanitized string must not surface these samples.
      const SshInteractiveException exception =
          SshInteractiveException(SshInteractiveFailureKind.exited);

      final String rendered = exception.toString();
      expect(rendered, isNot(contains('secret-host.example')));
      expect(rendered, isNot(contains('tmux attach')));
      expect(rendered, 'SshInteractiveException(exited)');
    });
  });
}
