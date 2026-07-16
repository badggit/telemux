import 'package:flutter/material.dart';
import 'package:telemux/services/terminal/tmux_pane_content_text_span.dart';
import 'package:telemux/services/tmux/tmux_parser.dart';

class PaneCaptureView extends StatefulWidget {
  const PaneCaptureView({
    required this.content,
    required this.hasSelectedPane,
    required this.isCapturing,
    required this.hasFailure,
    required this.onCapture,
    super.key,
  });

  final TmuxPaneContent? content;
  final bool hasSelectedPane;
  final bool isCapturing;
  final bool hasFailure;
  final VoidCallback? onCapture;

  @override
  State<PaneCaptureView> createState() => _PaneCaptureViewState();
}

class _PaneCaptureViewState extends State<PaneCaptureView> {
  final ScrollController _scrollController = ScrollController();
  bool _pendingScrollToBottom = false;

  @override
  void didUpdateWidget(PaneCaptureView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _scheduleScrollToBottom();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  'Pane preview',
                  style: theme.textTheme.titleSmall,
                ),
              ),
              IconButton(
                onPressed: widget.hasSelectedPane && !widget.isCapturing
                    ? widget.onCapture
                    : null,
                icon: const Icon(Icons.refresh_outlined),
                tooltip: 'Refresh pane preview',
                iconSize: 20,
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(
                  minWidth: 36,
                  minHeight: 36,
                ),
              ),
            ],
          ),
        ),
        if (widget.isCapturing) const LinearProgressIndicator(),
        Expanded(child: _buildBody(context)),
      ],
    );
  }

  Widget _buildBody(BuildContext context) {
    if (!widget.hasSelectedPane) {
      return const Center(child: Text('Select a pane'));
    }

    if (widget.hasFailure) {
      return const Center(child: Text('Pane capture unavailable'));
    }

    final TmuxPaneContent? currentContent = widget.content;
    if (currentContent == null || currentContent.lines.isEmpty) {
      return const Center(child: Text('No captured content'));
    }

    final TextStyle? textStyle = Theme.of(context)
        .textTheme
        .bodySmall
        ?.copyWith(fontFamily: 'monospace', height: 1.2, fontSize: 11.5);

    _scheduleScrollToBottom();

    return Scrollbar(
      controller: _scrollController,
      child: SingleChildScrollView(
        controller: _scrollController,
        padding: const EdgeInsets.all(16),
        child: _buildCaptureText(currentContent, textStyle),
      ),
    );
  }

  Widget _buildCaptureText(
    TmuxPaneContent currentContent,
    TextStyle? textStyle,
  ) {
    if (!currentContent.hasAnsiCodes) {
      return SelectableText(
        currentContent.lines.join('\n'),
        style: textStyle,
      );
    }

    return SelectableText.rich(
      const TmuxPaneContentTextSpanBuilder().build(
        currentContent,
        style: textStyle,
      ),
    );
  }

  bool get _shouldShowCapture {
    final TmuxPaneContent? currentContent = widget.content;
    return widget.hasSelectedPane &&
        !widget.hasFailure &&
        currentContent != null &&
        currentContent.lines.isNotEmpty;
  }

  void _scheduleScrollToBottom() {
    if (!_shouldShowCapture || _pendingScrollToBottom) {
      return;
    }

    _pendingScrollToBottom = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingScrollToBottom = false;
      if (!mounted || !_shouldShowCapture || !_scrollController.hasClients) {
        return;
      }

      final ScrollPosition position = _scrollController.position;
      if (position.maxScrollExtent <= 0) {
        return;
      }

      position.jumpTo(position.maxScrollExtent);
    });
  }
}
