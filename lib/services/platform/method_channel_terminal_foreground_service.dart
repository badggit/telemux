import 'dart:async';

import 'package:flutter/services.dart';

import 'terminal_foreground_service.dart';

final class MethodChannelTerminalForegroundService
    implements TerminalForegroundService {
  MethodChannelTerminalForegroundService({
    MethodChannel? commandChannel,
    EventChannel? eventChannel,
  }) : this._(
         commandChannel ?? const MethodChannel(channelName),
         eventChannel ?? const EventChannel(eventsChannelName),
       );

  MethodChannelTerminalForegroundService._(
    this._commandChannel,
    this._eventChannel,
  );

  static const String channelName =
      'com.badggit.telemux/terminal_foreground_service';
  static const String eventsChannelName =
      'com.badggit.telemux/terminal_foreground_service_events';

  final MethodChannel _commandChannel;
  final EventChannel _eventChannel;

  Future<TerminalForegroundServicePermissionStatus>? _permissionRequest;
  Future<TerminalForegroundServiceCommandResult>? _stateRequest;
  Future<void> _stateTransitionTail = Future<void>.value();
  bool _started = false;
  bool _requestedStarted = false;

  late final Stream<TerminalForegroundServiceEvent> _events = _eventChannel
      .receiveBroadcastStream()
      .map<Object?>((Object? event) => event)
      .where((Object? event) => event is String)
      .cast<String>()
      .map(_parseEvent)
      .where((TerminalForegroundServiceEvent? event) => event != null)
      .cast<TerminalForegroundServiceEvent>();

  @override
  Stream<TerminalForegroundServiceEvent> get events => _events;

  @override
  Future<TerminalForegroundServicePermissionStatus> permissionStatus() {
    return _readPermissionStatus('permissionStatus');
  }

  @override
  Future<TerminalForegroundServicePermissionStatus>
  requestNotificationPermission() {
    final Future<TerminalForegroundServicePermissionStatus>? pending =
        _permissionRequest;
    if (pending != null) {
      return pending;
    }

    late final Future<TerminalForegroundServicePermissionStatus> request;
    request = _readPermissionStatus('requestNotificationPermission')
        .whenComplete(() {
          if (identical(_permissionRequest, request)) {
            _permissionRequest = null;
          }
        });
    _permissionRequest = request;
    return request;
  }

  @override
  Future<TerminalForegroundServiceCommandResult> start() {
    return _requestStartedState(true);
  }

  @override
  Future<TerminalForegroundServiceCommandResult> stop() {
    return _requestStartedState(false);
  }

  Future<TerminalForegroundServiceCommandResult> _requestStartedState(
    bool shouldBeStarted,
  ) {
    if (_requestedStarted == shouldBeStarted) {
      final Future<TerminalForegroundServiceCommandResult>? pending =
          _stateRequest;
      if (pending != null) {
        return pending;
      }
      return Future<TerminalForegroundServiceCommandResult>.value(
        _started == shouldBeStarted
            ? TerminalForegroundServiceCommandResult.succeeded
            : TerminalForegroundServiceCommandResult.unavailable,
      );
    }

    _requestedStarted = shouldBeStarted;
    final Future<TerminalForegroundServiceCommandResult> request =
        _stateTransitionTail.then<TerminalForegroundServiceCommandResult>(
          (_) => _applyStartedState(shouldBeStarted),
        );
    _stateTransitionTail = request.then<void>(
      (_) {},
      onError: (Object _) {},
    );
    _stateRequest = request;
    _clearSettledStateRequest(request);
    return request;
  }

  void _clearSettledStateRequest(
    Future<TerminalForegroundServiceCommandResult> request,
  ) {
    request.then<void>(
      (TerminalForegroundServiceCommandResult result) {
        if (!identical(_stateRequest, request)) {
          return;
        }
        _stateRequest = null;
        if (result != TerminalForegroundServiceCommandResult.succeeded) {
          _requestedStarted = _started;
        }
      },
      onError: (Object _) {
        if (!identical(_stateRequest, request)) {
          return;
        }
        _stateRequest = null;
        _requestedStarted = _started;
      },
    );
  }

  Future<TerminalForegroundServiceCommandResult> _applyStartedState(
    bool shouldBeStarted,
  ) async {
    if (_started == shouldBeStarted) {
      return TerminalForegroundServiceCommandResult.succeeded;
    }

    if (shouldBeStarted) {
      final TerminalForegroundServicePermissionStatus permission =
          await permissionStatus();
      if (permission != TerminalForegroundServicePermissionStatus.granted) {
        return TerminalForegroundServiceCommandResult.unavailable;
      }
    }

    final TerminalForegroundServiceCommandResult result = await _invokeCommand(
      shouldBeStarted ? 'start' : 'stop',
    );
    if (result == TerminalForegroundServiceCommandResult.succeeded) {
      _started = shouldBeStarted;
    }
    return result;
  }

  Future<TerminalForegroundServicePermissionStatus> _readPermissionStatus(
    String method,
  ) async {
    final String? status = await _invokeString(method);
    return switch (status) {
      'granted' => TerminalForegroundServicePermissionStatus.granted,
      'denied' => TerminalForegroundServicePermissionStatus.denied,
      _ => TerminalForegroundServicePermissionStatus.unavailable,
    };
  }

  Future<TerminalForegroundServiceCommandResult> _invokeCommand(
    String method,
  ) async {
    final String? result = await _invokeString(method);
    return result == 'succeeded'
        ? TerminalForegroundServiceCommandResult.succeeded
        : TerminalForegroundServiceCommandResult.unavailable;
  }

  Future<String?> _invokeString(String method) async {
    try {
      return await _commandChannel.invokeMethod<String>(method);
    } on Object {
      return null;
    }
  }

  TerminalForegroundServiceEvent? _parseEvent(String event) {
    return switch (event) {
      'taskRemoved' => TerminalForegroundServiceEvent.taskRemoved,
      _ => null,
    };
  }
}
