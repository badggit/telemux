enum TerminalForegroundServicePermissionStatus { granted, denied, unavailable }

enum TerminalForegroundServiceCommandResult { succeeded, unavailable }

enum TerminalForegroundServiceEvent { taskRemoved }

abstract interface class TerminalForegroundService {
  Future<TerminalForegroundServicePermissionStatus> permissionStatus();

  Future<TerminalForegroundServicePermissionStatus>
  requestNotificationPermission();

  Future<TerminalForegroundServiceCommandResult> start();

  Future<TerminalForegroundServiceCommandResult> stop();

  Stream<TerminalForegroundServiceEvent> get events;
}
