import 'package:flutter/material.dart';

/// Presents only recovery actions and generic state, never transport details.
final class LiveReconnectBanner extends StatelessWidget {
  const LiveReconnectBanner({
    required this.onReconnect,
    required this.onBackToWorkspace,
    this.isPending = false,
    super.key,
  });

  final VoidCallback onReconnect;
  final VoidCallback onBackToWorkspace;
  final bool isPending;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;

    return Semantics(
      container: true,
      label: 'Terminal reconnect controls',
      child: ColoredBox(
        color: colors.errorContainer,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                isPending ? 'Reconnecting terminal' : 'Terminal unavailable',
                style: TextStyle(color: colors.onErrorContainer),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  FilledButton(
                    key: const ValueKey<String>('live-reconnect-button'),
                    onPressed: isPending ? null : onReconnect,
                    child: const Text('Reconnect'),
                  ),
                  TextButton(
                    key: const ValueKey<String>('live-back-to-workspace'),
                    onPressed: onBackToWorkspace,
                    child: const Text('Back to Workspace'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
