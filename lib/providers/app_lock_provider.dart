import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/models/app_authentication_settings.dart';
import 'package:telemux/providers/app_authentication_provider.dart';

enum AppLockStatus { initializing, locked, authenticating, unlocked, failed }

final class AppLockState {
  const AppLockState({required this.status, this.lastAuthenticationResult});

  const AppLockState.initializing() : this(status: AppLockStatus.initializing);

  final AppLockStatus status;
  final DeviceAuthenticationResult? lastAuthenticationResult;

  bool get isUnlocked => status == AppLockStatus.unlocked;

  @override
  bool operator ==(Object other) {
    return other is AppLockState &&
        other.status == status &&
        other.lastAuthenticationResult == lastAuthenticationResult;
  }

  @override
  int get hashCode => Object.hash(status, lastAuthenticationResult);
}

final NotifierProvider<AppLockController, AppLockState> appLockProvider =
    NotifierProvider<AppLockController, AppLockState>(AppLockController.new);

final class AppLockController extends Notifier<AppLockState> {
  static const String _authenticationReason = 'Authenticate to unlock TeleMux.';

  Future<void>? _inFlightAuthentication;
  _AuthenticationAttempt? _activeAttempt;
  bool _hasInitialized = false;
  bool _isInBackground = false;
  bool _restartAfterForeground = false;
  int _lifecycleGeneration = 0;

  @override
  AppLockState build() {
    return const AppLockState.initializing();
  }

  Future<void> initialize() {
    if (_hasInitialized) {
      return _inFlightAuthentication ?? Future<void>.value();
    }
    _hasInitialized = true;
    return _beginAuthentication(refreshEnrollment: false);
  }

  void handleLifecycle(AppLifecycleState lifecycleState) {
    if (lifecycleState == AppLifecycleState.hidden ||
        lifecycleState == AppLifecycleState.paused ||
        lifecycleState == AppLifecycleState.detached) {
      if (!_isInBackground) {
        _lifecycleGeneration += 1;
      }
      _isInBackground = true;
      if (_hasInitialized) {
        state = const AppLockState(status: AppLockStatus.locked);
      }
      final _AuthenticationAttempt? activeAttempt = _activeAttempt;
      if (activeAttempt != null && !activeAttempt.platformPromptStarted) {
        _restartAfterForeground = true;
      }
      return;
    }
    if (lifecycleState != AppLifecycleState.resumed || !_isInBackground) {
      return;
    }

    _isInBackground = false;
    if (!_hasInitialized) {
      return;
    }
    if (_inFlightAuthentication != null) {
      if (!(_activeAttempt?.platformPromptStarted ?? false)) {
        _restartAfterForeground = true;
      }
      return;
    }

    state = const AppLockState(status: AppLockStatus.locked);
    _restartAfterForeground = false;
    unawaited(_beginAuthentication(refreshEnrollment: true));
  }

  Future<void> retry() {
    if (state.status != AppLockStatus.authenticating) {
      state = const AppLockState(status: AppLockStatus.locked);
    }
    return _beginAuthentication(refreshEnrollment: true);
  }

  Future<void> _beginAuthentication({required bool refreshEnrollment}) {
    final Future<void>? activeAuthentication = _inFlightAuthentication;
    if (activeAuthentication != null) {
      return activeAuthentication;
    }
    if (_isInBackground) {
      _restartAfterForeground = true;
      return Future<void>.value();
    }

    final _AuthenticationAttempt attempt = _AuthenticationAttempt(
      lifecycleGeneration: _lifecycleGeneration,
    );
    _activeAttempt = attempt;
    late final Future<void> startedAuthentication;
    startedAuthentication =
        _authenticate(
          attempt,
          refreshEnrollment: refreshEnrollment,
        ).whenComplete(() {
          if (identical(_inFlightAuthentication, startedAuthentication)) {
            _inFlightAuthentication = null;
          }
          if (identical(_activeAttempt, attempt)) {
            _activeAttempt = null;
          }
          _restartIfNeededAfterCompletion();
        });
    _inFlightAuthentication = startedAuthentication;
    return startedAuthentication;
  }

  Future<void> _authenticate(
    _AuthenticationAttempt attempt, {
    required bool refreshEnrollment,
  }) async {
    final AppAuthenticationSettings settings;
    try {
      if (refreshEnrollment) {
        final DeviceAuthenticationResult enrollment = await ref
            .read(appAuthenticationProvider.notifier)
            .revalidateEnrollment();
        if (!_canStartPlatformPrompt(attempt)) {
          _restartAfterForeground = true;
          return;
        }
        if (enrollment != DeviceAuthenticationResult.authenticated) {
          _fail(attempt, enrollment);
          return;
        }
      }
      settings = await ref.read(appAuthenticationProvider.future);
    } on Object {
      _fail(attempt, DeviceAuthenticationResult.platformFailure);
      return;
    }

    if (!_canStartPlatformPrompt(attempt)) {
      _restartAfterForeground = true;
      return;
    }

    if (settings.status != AppAuthenticationStatus.ready ||
        !settings.hasEnrolledFingerprint) {
      _fail(attempt, DeviceAuthenticationResult.unavailable);
      return;
    }

    if (!_canStartPlatformPrompt(attempt)) {
      _restartAfterForeground = true;
      return;
    }
    state = const AppLockState(status: AppLockStatus.authenticating);
    attempt.platformPromptStarted = true;
    final DeviceAuthenticationResult result;
    try {
      result = await ref
          .read(deviceAuthenticationProvider)
          .authenticate(reason: _authenticationReason);
    } on Object {
      _fail(attempt, DeviceAuthenticationResult.platformFailure);
      return;
    }

    if (!_isActiveAttempt(attempt)) {
      return;
    }

    if (result == DeviceAuthenticationResult.authenticated) {
      if (_isInBackground) {
        _restartAfterForeground = true;
        return;
      }
      state = const AppLockState(status: AppLockStatus.unlocked);
      return;
    }

    _fail(attempt, result);
  }

  bool _isActiveAttempt(_AuthenticationAttempt attempt) {
    return ref.mounted && identical(_activeAttempt, attempt);
  }

  bool _canStartPlatformPrompt(_AuthenticationAttempt attempt) {
    return _isActiveAttempt(attempt) &&
        !_isInBackground &&
        attempt.lifecycleGeneration == _lifecycleGeneration;
  }

  void _restartIfNeededAfterCompletion() {
    if (!_restartAfterForeground ||
        _isInBackground ||
        !_hasInitialized ||
        !ref.mounted ||
        _inFlightAuthentication != null) {
      return;
    }
    _restartAfterForeground = false;
    state = const AppLockState(status: AppLockStatus.locked);
    unawaited(_beginAuthentication(refreshEnrollment: true));
  }

  void _fail(
    _AuthenticationAttempt attempt,
    DeviceAuthenticationResult result,
  ) {
    if (!_isActiveAttempt(attempt) || _isInBackground) {
      return;
    }
    state = AppLockState(
      status: AppLockStatus.failed,
      lastAuthenticationResult: result,
    );
  }
}

final class _AuthenticationAttempt {
  _AuthenticationAttempt({required this.lifecycleGeneration});

  final int lifecycleGeneration;
  bool platformPromptStarted = false;
}
