import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/platform/method_channel_terminal_foreground_service.dart';
import 'package:telemux/services/platform/terminal_foreground_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel commandChannel = MethodChannel(
    MethodChannelTerminalForegroundService.channelName,
  );
  const EventChannel eventChannel = EventChannel(
    MethodChannelTerminalForegroundService.eventsChannelName,
  );

  late List<MethodCall> commandCalls;
  MockStreamHandlerEventSink? eventSink;

  setUp(() {
    commandCalls = <MethodCall>[];
    eventSink = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(commandChannel, (MethodCall call) async {
          commandCalls.add(call);
          return switch (call.method) {
            'permissionStatus' || 'requestNotificationPermission' => 'granted',
            'start' || 'stop' => 'succeeded',
            _ => 'unavailable',
          };
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(
          eventChannel,
          MockStreamHandler.inline(
            onListen: (Object? arguments, MockStreamHandlerEventSink events) {
              eventSink = events;
            },
          ),
        );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(commandChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockStreamHandler(eventChannel, null);
  });

  MethodChannelTerminalForegroundService createService() {
    return MethodChannelTerminalForegroundService(
      commandChannel: commandChannel,
      eventChannel: eventChannel,
    );
  }

  test(
    'starts and stops once after the platform grants notification access',
    () async {
      final MethodChannelTerminalForegroundService service = createService();

      expect(
        await service.permissionStatus(),
        TerminalForegroundServicePermissionStatus.granted,
      );
      expect(
        await service.start(),
        TerminalForegroundServiceCommandResult.succeeded,
      );
      expect(
        await service.start(),
        TerminalForegroundServiceCommandResult.succeeded,
      );
      expect(
        await service.stop(),
        TerminalForegroundServiceCommandResult.succeeded,
      );
      expect(
        await service.stop(),
        TerminalForegroundServiceCommandResult.succeeded,
      );

      expect(commandCalls.map((MethodCall call) => call.method), <String>[
        'permissionStatus',
        'permissionStatus',
        'start',
        'stop',
      ]);
      expect(
        commandCalls.every((MethodCall call) => call.arguments == null),
        isTrue,
      );
    },
  );

  test('delivers one task-removed event and ignores unknown events', () async {
    final MethodChannelTerminalForegroundService service = createService();
    final Future<TerminalForegroundServiceEvent> event = service.events.first;

    await pumpEventQueue();
    eventSink!.success('unknown');
    eventSink!.success('taskRemoved');

    expect(await event, TerminalForegroundServiceEvent.taskRemoved);
  });

  test('does not start after notification access is denied', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(commandChannel, (MethodCall call) async {
          commandCalls.add(call);
          if (call.method == 'requestNotificationPermission') {
            return 'denied';
          }
          return 'denied';
        });
    final MethodChannelTerminalForegroundService service = createService();

    expect(
      await service.requestNotificationPermission(),
      TerminalForegroundServicePermissionStatus.denied,
    );
    expect(
      await service.start(),
      TerminalForegroundServiceCommandResult.unavailable,
    );

    expect(commandCalls.map((MethodCall call) => call.method), <String>[
      'requestNotificationPermission',
      'permissionStatus',
    ]);
  });

  test(
    'does not start when the platform suppresses notification visibility',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(commandChannel, (MethodCall call) async {
            commandCalls.add(call);
            return 'unavailable';
          });
      final MethodChannelTerminalForegroundService service = createService();

      expect(
        await service.permissionStatus(),
        TerminalForegroundServicePermissionStatus.unavailable,
      );
      expect(
        await service.start(),
        TerminalForegroundServiceCommandResult.unavailable,
      );

      expect(commandCalls.map((MethodCall call) => call.method), <String>[
        'permissionStatus',
        'permissionStatus',
      ]);
    },
  );

  test('coalesces concurrent starts, stops, and permission requests', () async {
    final Completer<String> permission = Completer<String>();
    final Completer<String> start = Completer<String>();
    final Completer<String> stop = Completer<String>();
    var permissionChecks = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(commandChannel, (MethodCall call) {
          commandCalls.add(call);
          return switch (call.method) {
            'permissionStatus' =>
              permissionChecks++ == 0
                  ? Future<String>.value('granted')
                  : permission.future,
            'requestNotificationPermission' => permission.future,
            'start' => start.future,
            'stop' => stop.future,
            _ => Future<String>.value('unavailable'),
          };
        });
    final MethodChannelTerminalForegroundService service = createService();

    final Future<TerminalForegroundServicePermissionStatus> firstRequest =
        service.requestNotificationPermission();
    final Future<TerminalForegroundServicePermissionStatus> secondRequest =
        service.requestNotificationPermission();
    permission.complete('granted');
    expect(
      await Future.wait<TerminalForegroundServicePermissionStatus>(
        <Future<TerminalForegroundServicePermissionStatus>>[
          firstRequest,
          secondRequest,
        ],
      ),
      <TerminalForegroundServicePermissionStatus>[
        TerminalForegroundServicePermissionStatus.granted,
        TerminalForegroundServicePermissionStatus.granted,
      ],
    );

    final Future<TerminalForegroundServiceCommandResult> firstStart = service
        .start();
    final Future<TerminalForegroundServiceCommandResult> secondStart = service
        .start();
    await pumpEventQueue();
    start.complete('succeeded');
    expect(
      await Future.wait<TerminalForegroundServiceCommandResult>(
        <Future<TerminalForegroundServiceCommandResult>>[
          firstStart,
          secondStart,
        ],
      ),
      <TerminalForegroundServiceCommandResult>[
        TerminalForegroundServiceCommandResult.succeeded,
        TerminalForegroundServiceCommandResult.succeeded,
      ],
    );

    final Future<TerminalForegroundServiceCommandResult> firstStop = service
        .stop();
    final Future<TerminalForegroundServiceCommandResult> secondStop = service
        .stop();
    await pumpEventQueue();
    stop.complete('succeeded');
    expect(
      await Future.wait<TerminalForegroundServiceCommandResult>(
        <Future<TerminalForegroundServiceCommandResult>>[firstStop, secondStop],
      ),
      <TerminalForegroundServiceCommandResult>[
        TerminalForegroundServiceCommandResult.succeeded,
        TerminalForegroundServiceCommandResult.succeeded,
      ],
    );

    expect(commandCalls.map((MethodCall call) => call.method), <String>[
      'requestNotificationPermission',
      'permissionStatus',
      'start',
      'stop',
    ]);
  });

  test('serializes a start after a pending stop', () async {
    final Completer<String> firstStart = Completer<String>();
    final Completer<String> stop = Completer<String>();
    final Completer<String> finalStart = Completer<String>();
    var startCalls = 0;
    var nativeStarted = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(commandChannel, (MethodCall call) {
          commandCalls.add(call);
          return switch (call.method) {
            'permissionStatus' => Future<String>.value('granted'),
            'start' => switch (startCalls++) {
              0 => firstStart.future.then<String>((String result) {
                nativeStarted = result == 'succeeded';
                return result;
              }),
              _ => finalStart.future.then<String>((String result) {
                nativeStarted = result == 'succeeded';
                return result;
              }),
            },
            'stop' => stop.future.then<String>((String result) {
              if (result == 'succeeded') {
                nativeStarted = false;
              }
              return result;
            }),
            _ => Future<String>.value('unavailable'),
          };
        });
    final MethodChannelTerminalForegroundService service = createService();

    final Future<TerminalForegroundServiceCommandResult> initialStart = service
        .start();
    await pumpEventQueue();
    final Future<TerminalForegroundServiceCommandResult> queuedStop = service
        .stop();
    final Future<TerminalForegroundServiceCommandResult> queuedStart = service
        .start();

    expect(commandCalls.map((MethodCall call) => call.method), <String>[
      'permissionStatus',
      'start',
    ]);

    firstStart.complete('succeeded');
    await pumpEventQueue();
    expect(commandCalls.map((MethodCall call) => call.method), <String>[
      'permissionStatus',
      'start',
      'stop',
    ]);

    stop.complete('succeeded');
    await pumpEventQueue();
    expect(commandCalls.map((MethodCall call) => call.method), <String>[
      'permissionStatus',
      'start',
      'stop',
      'permissionStatus',
      'start',
    ]);

    finalStart.complete('succeeded');
    expect(
      await Future.wait<TerminalForegroundServiceCommandResult>(
        <Future<TerminalForegroundServiceCommandResult>>[
          initialStart,
          queuedStop,
          queuedStart,
        ],
      ),
      <TerminalForegroundServiceCommandResult>[
        TerminalForegroundServiceCommandResult.succeeded,
        TerminalForegroundServiceCommandResult.succeeded,
        TerminalForegroundServiceCommandResult.succeeded,
      ],
    );

    expect(nativeStarted, isTrue);
    expect(
      await service.start(),
      TerminalForegroundServiceCommandResult.succeeded,
    );
    expect(commandCalls.map((MethodCall call) => call.method), <String>[
      'permissionStatus',
      'start',
      'stop',
      'permissionStatus',
      'start',
    ]);
  });

  test('maps platform failures to generic unavailable results', () async {
    const String sensitiveMarker = 'private host and terminal output';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(commandChannel, (MethodCall call) async {
          throw PlatformException(code: 'failure', message: sensitiveMarker);
        });
    final MethodChannelTerminalForegroundService service = createService();

    expect(
      await service.permissionStatus(),
      TerminalForegroundServicePermissionStatus.unavailable,
    );
    expect(
      await service.start(),
      TerminalForegroundServiceCommandResult.unavailable,
    );
    expect(service.toString(), isNot(contains(sensitiveMarker)));
  });
}
