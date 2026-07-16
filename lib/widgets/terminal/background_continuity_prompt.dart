import 'package:flutter/material.dart';

/// Keeps notification permission consent visible and explicit before requesting it.
final class BackgroundContinuityPrompt extends StatelessWidget {
  const BackgroundContinuityPrompt({
    required this.onEnableNotifications,
    required this.onContinueWithoutBackground,
    this.isRequesting = false,
    super.key,
  });

  final VoidCallback onEnableNotifications;
  final VoidCallback onContinueWithoutBackground;
  final bool isRequesting;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Center(
        child: Semantics(
          container: true,
          label: 'Background terminal notification requirement',
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Card(
              key: const ValueKey<String>('background-continuity-prompt'),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    const Text(
                      'Keep terminal active in the background?',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Android needs a visible notification to keep an active terminal running in the background.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 20),
                    FilledButton(
                      key: const ValueKey<String>(
                        'background-continuity-enable',
                      ),
                      onPressed:
                          isRequesting ? null : onEnableNotifications,
                      child: isRequesting
                          ? const SizedBox.square(
                              dimension: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Enable notifications'),
                    ),
                    const SizedBox(height: 8),
                    TextButton(
                      key: const ValueKey<String>(
                        'background-continuity-foreground-only',
                      ),
                      onPressed: isRequesting
                          ? null
                          : onContinueWithoutBackground,
                      child: const Text('Continue while open'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
