import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

abstract interface class ScreenWakeService {
  Future<void> setKeepScreenOn(bool enabled);
}

final class MethodChannelScreenWakeService implements ScreenWakeService {
  const MethodChannelScreenWakeService();

  static const MethodChannel _channel =
      MethodChannel('com.badggit.telemux/screen_wake');

  @override
  Future<void> setKeepScreenOn(bool enabled) async {
    // Keeping the screen on is best-effort; the channel is absent in tests,
    // so swallow platform failures instead of surfacing them to callers.
    try {
      await _channel.invokeMethod<void>('setKeepScreenOn', enabled);
    } on PlatformException {
      return;
    } on MissingPluginException {
      return;
    }
  }
}

final Provider<ScreenWakeService> screenWakeServiceProvider =
    Provider<ScreenWakeService>((Ref ref) {
  return const MethodChannelScreenWakeService();
});

// Reference-counts keep-awake holders so the single window-level flag is only
// cleared once the LAST active holder releases it. Without this, overlapping or
// replacing console scopes (e.g. a capture->live pushReplacement) would let a
// disposing scope turn the screen off while another scope still needs it on.
final class KeepScreenOnCoordinator {
  KeepScreenOnCoordinator(this._service);

  final ScreenWakeService _service;
  int _holders = 0;

  void acquire() {
    _holders += 1;
    if (_holders == 1) {
      unawaited(_service.setKeepScreenOn(true));
    }
  }

  void release() {
    if (_holders == 0) {
      return;
    }
    _holders -= 1;
    if (_holders == 0) {
      unawaited(_service.setKeepScreenOn(false));
    }
  }
}

final Provider<KeepScreenOnCoordinator> keepScreenOnCoordinatorProvider =
    Provider<KeepScreenOnCoordinator>((Ref ref) {
  return KeepScreenOnCoordinator(ref.watch(screenWakeServiceProvider));
});
