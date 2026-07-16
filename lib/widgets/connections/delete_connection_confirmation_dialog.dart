import 'package:flutter/material.dart';

// Destructive confirmation for removing a saved connection. The confirm action
// stays disabled until the user manually types the keyword, guarding against
// accidental deletion of a profile and its stored credentials. Returns `true`
// only when the user typed the keyword and confirmed.
class DeleteConnectionConfirmationDialog extends StatefulWidget {
  const DeleteConnectionConfirmationDialog({
    required this.connectionName,
    super.key,
  });

  final String connectionName;

  static const String confirmationKeyword = 'delete';
  static const Key fieldKey = Key('delete-connection-confirm-field');
  static const Key confirmButtonKey = Key('delete-connection-confirm-button');

  static Future<bool> show(
    BuildContext context, {
    required String connectionName,
  }) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) {
        return DeleteConnectionConfirmationDialog(
          connectionName: connectionName,
        );
      },
    );
    return confirmed ?? false;
  }

  @override
  State<DeleteConnectionConfirmationDialog> createState() {
    return _DeleteConnectionConfirmationDialogState();
  }
}

class _DeleteConnectionConfirmationDialogState
    extends State<DeleteConnectionConfirmationDialog> {
  final TextEditingController _controller = TextEditingController();
  bool _canDelete = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_handleChanged);
  }

  @override
  void dispose() {
    _controller.removeListener(_handleChanged);
    _controller.dispose();
    super.dispose();
  }

  void _handleChanged() {
    final bool canDelete = _controller.text.trim().toLowerCase() ==
        DeleteConnectionConfirmationDialog.confirmationKeyword;
    if (canDelete != _canDelete) {
      setState(() {
        _canDelete = canDelete;
      });
    }
  }

  void _confirm() {
    if (_canDelete) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colorScheme = theme.colorScheme;

    return AlertDialog(
      title: const Text('Delete connection'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text.rich(
            TextSpan(
              children: <InlineSpan>[
                const TextSpan(text: 'This permanently removes '),
                TextSpan(
                  text: widget.connectionName,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const TextSpan(
                  text: ' and its stored credentials. This cannot be undone.',
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          Text.rich(
            TextSpan(
              style: theme.textTheme.bodyMedium,
              children: const <InlineSpan>[
                TextSpan(text: 'Type '),
                TextSpan(
                  text: 'delete',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                TextSpan(text: ' to confirm.'),
              ],
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            key: DeleteConnectionConfirmationDialog.fieldKey,
            controller: _controller,
            autofocus: true,
            autocorrect: false,
            enableSuggestions: false,
            textCapitalization: TextCapitalization.none,
            textInputAction: TextInputAction.done,
            onSubmitted: (String _) {
              _confirm();
            },
            decoration: const InputDecoration(
              hintText: 'delete',
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () {
            Navigator.of(context).pop(false);
          },
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: DeleteConnectionConfirmationDialog.confirmButtonKey,
          onPressed: _canDelete ? _confirm : null,
          style: FilledButton.styleFrom(
            backgroundColor: colorScheme.error,
            foregroundColor: colorScheme.onError,
          ),
          child: const Text('Delete'),
        ),
      ],
    );
  }
}
