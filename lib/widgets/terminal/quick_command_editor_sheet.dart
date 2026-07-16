import 'package:flutter/material.dart';
import 'package:telemux/models/quick_command.dart';

/// Opens the quick-command editor as a modal bottom sheet. The edited command
/// is handed only to [onSave] (which persists it to secure storage); its text
/// is never logged here. Saving with an emptied text field clears the slot. The
/// returned future resolves when the sheet is dismissed.
Future<void> showQuickCommandEditorSheet({
  required BuildContext context,
  required QuickCommand command,
  required Future<void> Function(QuickCommand updated) onSave,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (BuildContext sheetContext) {
      return _QuickCommandEditorSheet(command: command, onSave: onSave);
    },
  );
}

class _QuickCommandEditorSheet extends StatefulWidget {
  const _QuickCommandEditorSheet({required this.command, required this.onSave});

  final QuickCommand command;
  final Future<void> Function(QuickCommand updated) onSave;

  @override
  State<_QuickCommandEditorSheet> createState() =>
      _QuickCommandEditorSheetState();
}

class _QuickCommandEditorSheetState extends State<_QuickCommandEditorSheet> {
  late final TextEditingController _textController =
      TextEditingController(text: widget.command.text);
  late final TextEditingController _labelController =
      TextEditingController(text: widget.command.label);
  late bool _sendEnterAfter = widget.command.sendEnterAfter;
  bool _saving = false;

  @override
  void dispose() {
    _textController.dispose();
    _labelController.dispose();
    super.dispose();
  }

  Future<void> _persist(QuickCommand updated) async {
    if (_saving) {
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.onSave(updated);
    } on Object {
      // Keep the sheet open on a save failure so the edit is not lost and can
      // be retried; the failure kind (never the text) surfaces via the caller.
      if (mounted) {
        setState(() => _saving = false);
      }
      return;
    }
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _handleSave() {
    return _persist(
      widget.command.copyWith(
        text: _textController.text,
        label: _labelController.text,
        sendEnterAfter: _sendEnterAfter,
      ),
    );
  }

  Future<void> _handleClear() {
    // Clearing empties the text/label but preserves the existing Enter toggle.
    return _persist(widget.command.copyWith(text: '', label: ''));
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      // Lift the whole sheet above the soft keyboard.
      key: const ValueKey<String>('quick-command-inset-padding'),
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text('Quick command', style: theme.textTheme.titleMedium),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 200),
                child: TextField(
                  key: const ValueKey<String>('quick-command-text-field'),
                  controller: _textController,
                  autofocus: true,
                  minLines: 3,
                  maxLines: null,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  style: const TextStyle(fontFamily: 'monospace'),
                  decoration: InputDecoration(
                    hintText: 'Command text',
                    hintStyle: const TextStyle(fontFamily: 'monospace'),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey<String>('quick-command-label-field'),
                controller: _labelController,
                maxLines: 1,
                decoration: InputDecoration(
                  hintText: 'Label (optional)',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              SwitchListTile(
                key: const ValueKey<String>('quick-command-enter-toggle'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Send Enter after'),
                value: _sendEnterAfter,
                onChanged: _saving
                    ? null
                    : (bool value) => setState(() => _sendEnterAfter = value),
              ),
              const SizedBox(height: 8),
              FilledButton(
                key: const ValueKey<String>('quick-command-save'),
                onPressed: _saving ? null : _handleSave,
                child: _saving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Save'),
              ),
              TextButton(
                key: const ValueKey<String>('quick-command-clear'),
                onPressed: _saving ? null : _handleClear,
                child: const Text('Clear slot'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
