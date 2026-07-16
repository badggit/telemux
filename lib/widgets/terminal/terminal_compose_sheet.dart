import 'package:flutter/material.dart';
import 'package:telemux/services/terminal/compose_payload_filter.dart';

/// Opens the staged "Input…" compose sheet — the live-OFF affordance. A modal
/// bottom sheet hosting a multi-line monospace field and a Send button. The
/// typed text is never logged or persisted here.
///
/// The payload is filtered at submit — see [filterComposePayload] — so [onSubmit]
/// receives text that can only be read as data, never as terminal control input.
/// This is the sheet's single submit boundary, so both of its send routes inherit
/// the contract: the live/streaming route (whose bracketing depends on a remote
/// DECSET 2004 flag the app never reads) and the pane/capture route (which
/// disables bracketing outright). Filtering at either sink would leave the other
/// one raw.
///
/// The returned future resolves when the sheet is dismissed.
Future<void> showTerminalComposeSheet({
  required BuildContext context,
  required Future<void> Function(String text) onSubmit,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (BuildContext sheetContext) {
      return _TerminalComposeSheet(onSubmit: onSubmit);
    },
  );
}

class _TerminalComposeSheet extends StatefulWidget {
  const _TerminalComposeSheet({required this.onSubmit});

  final Future<void> Function(String text) onSubmit;

  @override
  State<_TerminalComposeSheet> createState() => _TerminalComposeSheetState();
}

class _TerminalComposeSheetState extends State<_TerminalComposeSheet> {
  final TextEditingController _controller = TextEditingController();
  bool _sending = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool get _canSend => !_sending && _controller.text.trim().isNotEmpty;

  Future<void> _handleSend() async {
    // Filter before the empty guard, not after: a payload that filters down to
    // nothing must be a no-op rather than an empty send. _canSend deliberately
    // stays keyed to the raw text, so an escape-only payload leaves the button
    // enabled and the send silently does nothing — the same shape as
    // whitespace-only text.
    final String text = filterComposePayload(_controller.text);
    if (_sending || text.trim().isEmpty) {
      return;
    }
    setState(() => _sending = true);
    try {
      await widget.onSubmit(text);
    } catch (_) {
      // Re-enable the button so the failed payload can be retried; surface the
      // error rather than swallow it.
      if (mounted) {
        setState(() => _sending = false);
      }
      rethrow;
    }
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      // Lift the whole sheet above the soft keyboard.
      key: const ValueKey<String>('compose-inset-padding'),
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
              Text('Input', style: theme.textTheme.titleMedium),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: TextField(
                  key: const ValueKey<String>('compose-field'),
                  controller: _controller,
                  autofocus: true,
                  minLines: 3,
                  maxLines: null,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  style: const TextStyle(fontFamily: 'monospace'),
                  onChanged: (String _) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: 'Type text to send…',
                    hintStyle: const TextStyle(fontFamily: 'monospace'),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton(
                key: const ValueKey<String>('compose-send'),
                onPressed: _canSend ? _handleSend : null,
                child: _sending
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text(
                        'Send',
                        style: TextStyle(fontFamily: 'monospace'),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
