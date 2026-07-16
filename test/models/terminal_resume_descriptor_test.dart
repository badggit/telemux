import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/models/terminal_resume_descriptor.dart';

void main() {
  group('TerminalResumeDescriptor', () {
    test('has stable immutable v1 semantics and value equality', () {
      final TerminalResumeDescriptor descriptor = TerminalResumeDescriptor(
        profileReference: 'connection-opaque-42',
        sessionId: r'$0',
        paneId: '%3',
      );

      expect(TerminalResumeDescriptor.currentVersion, 1);
      expect(descriptor.mode, TerminalResumeMode.livePane);
      expect(descriptor.unfinished, isTrue);
      expect(
        descriptor,
        TerminalResumeDescriptor(
          profileReference: 'connection-opaque-42',
          sessionId: r'$0',
          paneId: '%3',
        ),
      );
      expect(
        descriptor.hashCode,
        TerminalResumeDescriptor(
          profileReference: 'connection-opaque-42',
          sessionId: r'$0',
          paneId: '%3',
        ).hashCode,
      );
    });

    test('rejects blank profile references and noncanonical tmux ids', () {
      expect(
        () => TerminalResumeDescriptor(
          profileReference: ' ',
          sessionId: r'$0',
          paneId: '%3',
        ),
        throwsA(isA<TerminalResumeDescriptorException>()),
      );
      expect(
        () => TerminalResumeDescriptor(
          profileReference: 'connection-opaque-42',
          sessionId: 'session-name',
          paneId: '%3',
        ),
        throwsA(isA<TerminalResumeDescriptorException>()),
      );
      expect(
        () => TerminalResumeDescriptor(
          profileReference: 'connection-opaque-42',
          sessionId: r'$0',
          paneId: '3',
        ),
        throwsA(isA<TerminalResumeDescriptorException>()),
      );
    });
  });
}
