import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/widgets/terminal/terminal_follow_controller.dart';

void main() {
  group('TerminalFollowController', () {
    test('starts in the Following state', () {
      final TerminalFollowController controller = TerminalFollowController();
      addTearDown(controller.dispose);

      expect(controller.following, isTrue);
      expect(controller.resumeTicket, 0);
    });

    test('noteUserPosition pauses and notifies only on a state change', () {
      final TerminalFollowController controller = TerminalFollowController();
      addTearDown(controller.dispose);
      int notifications = 0;
      controller.addListener(() => notifications++);

      controller.noteUserPosition(atBottom: false);
      expect(controller.following, isFalse);
      expect(notifications, 1);

      controller.noteUserPosition(atBottom: false);
      expect(controller.following, isFalse);
      expect(notifications, 1);
    });

    test('requestResume snaps back to Following and bumps the ticket', () {
      final TerminalFollowController controller = TerminalFollowController();
      addTearDown(controller.dispose);
      controller.noteUserPosition(atBottom: false);

      int notifications = 0;
      controller.addListener(() => notifications++);

      controller.requestResume();
      expect(controller.following, isTrue);
      expect(controller.resumeTicket, 1);
      expect(notifications, 1);
    });

    test('requestResume while already Following still bumps and notifies', () {
      final TerminalFollowController controller = TerminalFollowController();
      addTearDown(controller.dispose);
      int notifications = 0;
      controller.addListener(() => notifications++);

      controller.requestResume();
      expect(controller.following, isTrue);
      expect(controller.resumeTicket, 1);
      expect(notifications, 1);
    });
  });
}
