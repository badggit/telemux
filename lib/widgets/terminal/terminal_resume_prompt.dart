import 'package:flutter/material.dart';

/// Generic post-authentication confirmation for a protected Live resume hint.
/// The descriptor itself intentionally never reaches this widget.
final class TerminalResumePrompt extends StatelessWidget {
  const TerminalResumePrompt({
    required this.onResume,
    required this.onDecline,
    this.isPending = false,
    super.key,
  });

  final VoidCallback onResume;
  final VoidCallback onDecline;
  final bool isPending;

  @override
  Widget build(BuildContext context) {
    final Color surfaceColor = Theme.of(context).colorScheme.surface;

    return BlockSemantics(
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          ModalBarrier(
            dismissible: false,
            color: surfaceColor,
          ),
          Center(
            child: Semantics(
              container: true,
              label: 'Resume terminal confirmation',
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Card(
                  key: const ValueKey<String>('terminal-resume-prompt'),
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        const Text(
                          'Resume terminal?',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'Reconnect to the previous terminal after confirmation.',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 20),
                        FilledButton(
                          key: const ValueKey<String>(
                            'terminal-resume-confirm',
                          ),
                          onPressed: isPending ? null : onResume,
                          child: isPending
                              ? const SizedBox.square(
                                  dimension: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Text('Resume'),
                        ),
                        const SizedBox(height: 8),
                        TextButton(
                          key: const ValueKey<String>(
                            'terminal-resume-decline',
                          ),
                          onPressed: isPending ? null : onDecline,
                          child: const Text('Decline'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
