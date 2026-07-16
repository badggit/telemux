import 'package:flutter/material.dart';
import 'package:telemux/providers/active_connection_provider.dart';

class HostKeyApprovalSheet extends StatelessWidget {
  const HostKeyApprovalSheet({
    required this.request,
    required this.onApprove,
    required this.onReject,
    super.key,
  });

  final HostKeyApprovalRequest request;
  final VoidCallback onApprove;
  final VoidCallback onReject;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'Host key approval required',
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(
              request.profileLabel,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 16),
            _HostKeyField(
              label: 'Key type',
              value: request.keyType,
            ),
            const SizedBox(height: 12),
            _HostKeyField(
              label: 'Fingerprint',
              value: request.fingerprint,
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                OutlinedButton(
                  onPressed: onReject,
                  child: const Text('Reject'),
                ),
                const SizedBox(width: 12),
                FilledButton.icon(
                  onPressed: onApprove,
                  icon: const Icon(Icons.verified_user_outlined),
                  label: const Text('Trust host key'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _HostKeyField extends StatelessWidget {
  const _HostKeyField({
    required this.label,
    required this.value,
  });

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: theme.textTheme.labelMedium,
        ),
        const SizedBox(height: 4),
        SelectableText(
          value,
          style: theme.textTheme.bodyMedium,
        ),
      ],
    );
  }
}
