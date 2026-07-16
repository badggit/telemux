import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/providers/app_lock_provider.dart';
import 'package:telemux/providers/sensitive_value_store_provider.dart';

final class AppPrivacyGate extends ConsumerStatefulWidget {
  const AppPrivacyGate({required this.child, this.onExit, super.key});

  final Widget child;
  final Future<void> Function()? onExit;

  @override
  ConsumerState<AppPrivacyGate> createState() => _AppPrivacyGateState();
}

final class _AppPrivacyGateState extends ConsumerState<AppPrivacyGate>
    with WidgetsBindingObserver {
  late final ProviderSubscription<AppLockState> _lockSubscription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _lockSubscription = ref.listenManual<AppLockState>(appLockProvider, (
      AppLockState? previous,
      AppLockState next,
    ) {
      if (!next.isUnlocked) {
        FocusManager.instance.primaryFocus?.unfocus();
        // The unwrapped DEK must not outlive the app-lock, so drop it on relock.
        ref.read(biometricDekManagerProvider).clearCache();
      }
    });
    FocusManager.instance.primaryFocus?.unfocus();
    unawaited(ref.read(appLockProvider.notifier).initialize());
  }

  @override
  void dispose() {
    _lockSubscription.close();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    ref.read(appLockProvider.notifier).handleLifecycle(state);
  }

  @override
  Widget build(BuildContext context) {
    final AppLockState lockState = ref.watch(appLockProvider);
    final bool isUnlocked = lockState.isUnlocked;

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        FocusScope(
          canRequestFocus: isUnlocked,
          descendantsAreFocusable: isUnlocked,
          child: IgnorePointer(
            ignoring: !isUnlocked,
            child: ExcludeSemantics(
              excluding: !isUnlocked,
              child: widget.child,
            ),
          ),
        ),
        if (!isUnlocked)
          _PrivacyOverlay(
            status: lockState.status,
            onRetry: () {
              unawaited(ref.read(appLockProvider.notifier).retry());
            },
            onExit: _exit,
          ),
      ],
    );
  }

  Future<void> _exit() async {
    final Future<void> Function()? onExit = widget.onExit;
    if (onExit != null) {
      await onExit();
      return;
    }
    await SystemNavigator.pop();
  }
}

final class _PrivacyOverlay extends StatelessWidget {
  const _PrivacyOverlay({
    required this.status,
    required this.onRetry,
    required this.onExit,
  });

  final AppLockStatus status;
  final VoidCallback onRetry;
  final Future<void> Function() onExit;

  @override
  Widget build(BuildContext context) {
    final bool isAuthenticating =
        status == AppLockStatus.initializing ||
        status == AppLockStatus.authenticating;
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;

    return Semantics(
      container: true,
      label: 'TeleMux is locked',
      child: ColoredBox(
        color: colorScheme.surface,
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(32),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 340),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Center(
                    child: Container(
                      width: 72,
                      height: 72,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: colorScheme.secondaryContainer,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.lock_outline,
                        size: 34,
                        color: colorScheme.onSecondaryContainer,
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text(
                    'TeleMux is locked',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 28),
                  if (isAuthenticating)
                    const Center(child: CircularProgressIndicator())
                  else ...<Widget>[
                    Text(
                      'Authentication is required to continue.',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 24),
                    FilledButton(
                      onPressed: onRetry,
                      child: const Text('Retry'),
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      onPressed: () {
                        unawaited(onExit());
                      },
                      child: const Text('Exit'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
