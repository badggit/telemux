import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/models/connection_profile.dart';
import 'package:telemux/models/terminal_resume_descriptor.dart';
import 'package:telemux/providers/active_connection_provider.dart';
import 'package:telemux/providers/app_lock_provider.dart';
import 'package:telemux/providers/active_terminal_supervisor_provider.dart';
import 'package:telemux/providers/connection_profiles_provider.dart';
import 'package:telemux/providers/terminal_resume_provider.dart';
import 'package:telemux/screens/connections/connection_profiles_screen.dart';
import 'package:telemux/screens/terminal/pane_console_launch_target.dart';
import 'package:telemux/screens/terminal/streaming_console_screen.dart';
import 'package:telemux/widgets/terminal/terminal_resume_prompt.dart';

/// Coordinates only the post-unlock resume offer. It neither loads the hint nor
/// starts a connection until the privacy gate reports a successful unlock.
final class AuthenticatedAppEntry extends ConsumerStatefulWidget {
  const AuthenticatedAppEntry({this.child, super.key});

  final Widget? child;

  @override
  ConsumerState<AuthenticatedAppEntry> createState() {
    return _AuthenticatedAppEntryState();
  }
}

final class _AuthenticatedAppEntryState
    extends ConsumerState<AuthenticatedAppEntry> {
  TerminalResumeDescriptor? _offeredDescriptor;
  TerminalResumeDescriptor? _pendingConnectionDescriptor;
  Future<void>? _resumeAction;
  int _unlockGeneration = 0;
  bool _resumeNavigationStarted = false;

  @override
  void initState() {
    super.initState();
    ref.listenManual<AppLockState>(
      appLockProvider,
      _handleLockChanged,
      fireImmediately: true,
    );
    ref.listenManual<ActiveConnectionState>(
      activeConnectionProvider,
      _handleResumeConnectionChanged,
    );
  }

  void _handleLockChanged(AppLockState? previous, AppLockState next) {
    if (!next.isUnlocked) {
      _unlockGeneration += 1;
      _resumeNavigationStarted = false;
      return;
    }
    if (previous?.isUnlocked == true) {
      return;
    }
    if (_hasSupervisedLiveTerminal()) {
      _resumeNavigationStarted = true;
      if (_offeredDescriptor != null) {
        setState(() {
          _offeredDescriptor = null;
        });
      }
      return;
    }
    final int generation = _unlockGeneration += 1;
    unawaited(_loadResumeOffer(generation));
  }

  bool _hasSupervisedLiveTerminal() {
    final ActiveTerminalSupervisorController supervisor = ref.read(
      activeTerminalSupervisorProvider.notifier,
    );
    final ActiveTerminalSupervisorState state = ref.read(
      activeTerminalSupervisorProvider,
    );
    return supervisor.currentIntent != null ||
        state.status != ActiveTerminalSupervisorStatus.idle;
  }

  void _handleResumeConnectionChanged(
    ActiveConnectionState? _,
    ActiveConnectionState next,
  ) {
    final TerminalResumeDescriptor? descriptor = _pendingConnectionDescriptor;
    if (descriptor == null ||
        next.selectedProfileId != descriptor.profileReference) {
      return;
    }
    if (next.status == ActiveConnectionStatus.failed) {
      _pendingConnectionDescriptor = null;
      if (mounted) {
        setState(() {});
      }
    }
  }

  Future<void> _loadResumeOffer(int generation) async {
    final TerminalResumeDescriptor? descriptor;
    try {
      descriptor = await ref.read(terminalResumeRepositoryProvider).load();
    } on Object {
      return;
    }
    if (!mounted || generation != _unlockGeneration) {
      return;
    }
    setState(() {
      _offeredDescriptor = descriptor;
    });
  }

  Future<void> _declineResume() async {
    if (_resumeAction != null) {
      return;
    }
    await _trackResumeAction(_clearOffer());
  }

  Future<void> _acceptResume() async {
    final TerminalResumeDescriptor? descriptor = _offeredDescriptor;
    if (descriptor == null || _resumeAction != null) {
      return;
    }
    _pendingConnectionDescriptor = descriptor;
    setState(() {
      _offeredDescriptor = null;
    });
    await _trackResumeAction(_connectResumedTerminal(descriptor));
  }

  Future<void> _connectResumedTerminal(
    TerminalResumeDescriptor descriptor,
  ) async {
    final List<ConnectionProfile> profiles;
    try {
      profiles = await ref.read(connectionProfilesProvider.future);
    } on Object {
      if (_pendingConnectionDescriptor == descriptor && mounted) {
        _pendingConnectionDescriptor = null;
        setState(() {
          _offeredDescriptor = descriptor;
        });
      }
      return;
    }
    final ConnectionProfile? profile = _findProfile(
      profiles,
      descriptor.profileReference,
    );
    if (profile == null) {
      await _clearOffer();
      return;
    }
    try {
      await ref.read(activeConnectionProvider.notifier).connectProfile(profile);
    } on Object {
      _pendingConnectionDescriptor = null;
      if (mounted) {
        setState(() {});
      }
      return;
    }
    if (!mounted || _resumeNavigationStarted) {
      return;
    }
    final ActiveConnectionState connection = ref.read(activeConnectionProvider);
    if (connection.status == ActiveConnectionStatus.connected ||
        connection.status == ActiveConnectionStatus.connecting ||
        connection.status == ActiveConnectionStatus.hostKeyNeedsApproval) {
      return;
    }
    if (connection.status == ActiveConnectionStatus.failed) {
      _pendingConnectionDescriptor = null;
      if (mounted) {
        setState(() {});
      }
    }
  }

  ConnectionProfile? _findProfile(
    List<ConnectionProfile> profiles,
    String reference,
  ) {
    for (final ConnectionProfile profile in profiles) {
      if (profile.id == reference) {
        return profile;
      }
    }
    return null;
  }

  Future<bool> _handleConnectionReady(
    BuildContext context,
    WidgetRef ref,
    ActiveConnectionState connection,
  ) async {
    final TerminalResumeDescriptor? descriptor = _pendingConnectionDescriptor;
    if (descriptor == null ||
        connection.selectedProfileId != descriptor.profileReference) {
      return false;
    }
    // This callback owns successful resume navigation. The profiles screen
    // awaits its `true` result, preventing its normal workspace route from
    // being pushed above the resumed Live route.
    await _openResumedTerminal(context, connection);
    return true;
  }

  Future<void> _openResumedTerminal(
    BuildContext navigationContext,
    ActiveConnectionState connection,
  ) async {
    final TerminalResumeDescriptor? descriptor = _pendingConnectionDescriptor;
    if (descriptor == null || _resumeNavigationStarted || !mounted) {
      return;
    }
    if (connection.selectedProfileId != descriptor.profileReference) {
      return;
    }
    _resumeNavigationStarted = true;
    _pendingConnectionDescriptor = null;
    setState(() {
      _offeredDescriptor = null;
    });
    await Navigator.of(navigationContext).push<void>(
      MaterialPageRoute<void>(
        builder: (BuildContext context) {
          return StreamingConsoleScreen(
            title: 'Live terminal',
            openMode: StreamingConsoleOpenMode.tmuxAttach,
            paneTarget: PaneConsoleLaunchTarget.fromResumeDescriptor(
              descriptor,
            ),
          );
        },
      ),
    );
  }

  Future<void> _clearOffer() async {
    _pendingConnectionDescriptor = null;
    try {
      await ref.read(terminalResumeRepositoryProvider).clear();
    } on Object {
      // A failed clear remains a harmless opt-in offer after the next unlock.
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _offeredDescriptor = null;
    });
  }

  Future<void> _trackResumeAction(Future<void> action) {
    final Future<void>? pending = _resumeAction;
    if (pending != null) {
      return pending;
    }
    late final Future<void> tracked;
    tracked = action.whenComplete(() {
      if (identical(_resumeAction, tracked)) {
        _resumeAction = null;
      }
    });
    _resumeAction = tracked;
    return tracked;
  }

  @override
  Widget build(BuildContext context) {
    final Widget child =
        widget.child ??
        ConnectionProfilesScreen(onConnected: _handleConnectionReady);
    final bool actionPending = _resumeAction != null;

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        child,
        if (_offeredDescriptor != null)
          TerminalResumePrompt(
            isPending: actionPending,
            onResume: () {
              unawaited(_acceptResume());
            },
            onDecline: () {
              unawaited(_declineResume());
            },
          ),
      ],
    );
  }
}
