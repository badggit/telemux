import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:telemux/services/terminal/terminal_scroll_anchor.dart';
import 'package:telemux/services/terminal/tmux_pane_content_text_span.dart';
import 'package:telemux/services/tmux/tmux_parser.dart';
import 'package:telemux/widgets/terminal/terminal_follow_controller.dart';
import 'package:telemux/widgets/terminal/terminal_jump_to_bottom_button.dart';

class PaneTerminalView extends StatefulWidget {
  const PaneTerminalView({
    required this.content,
    this.isLoading = false,
    this.hasFailure = false,
    this.emptyMessage = 'No terminal output',
    this.failureMessage = 'Terminal output unavailable',
    this.loadingMessage = 'Loading terminal',
    this.maxLineCount = 1000,
    this.fontScale = 1.0,
    this.followController,
    this.onViewportChanged,
    this.viewportRequestGeneration = 0,
    super.key,
  });

  final TmuxPaneContent? content;
  final bool isLoading;
  final bool hasFailure;
  final String emptyMessage;
  final String failureMessage;
  final String loadingMessage;
  final int maxLineCount;

  /// Multiplier applied to the terminal render's base font size only (never the
  /// surrounding chrome or keys bar), driven by the font-size setting.
  final double fontScale;

  /// Optional externally-owned follow/paused state. When null the view creates
  /// and owns a private controller so standalone usages keep working; when
  /// provided, the caller (the console screen) owns and disposes it so any input
  /// source can call [TerminalFollowController.requestResume].
  final TerminalFollowController? followController;

  /// Reports the usable monospace grid after this view's parent has applied
  /// safe areas, terminal chrome, keys, and keyboard insets.
  final void Function(int cols, int rows)? onViewportChanged;

  /// Lets a parent request the same measured grid again after a fresh lease is
  /// required, without recreating this view or disturbing local scroll state.
  final int viewportRequestGeneration;

  @override
  State<PaneTerminalView> createState() => _PaneTerminalViewState();
}

class _PaneTerminalViewState extends State<PaneTerminalView> {
  static const Color _surfaceColor = Color(0xFF05070A);
  static const Color _borderColor = Color(0xFF26313F);
  static const Color _textColor = Color(0xFFE6EDF3);
  static const Color _mutedTextColor = Color(0xFF8B949E);
  static const double _horizontalPadding = 28;

  final ScrollController _scrollController = ScrollController();
  final TerminalScrollAnchor _scrollAnchor = const TerminalScrollAnchor();
  late TerminalFollowController _controller;
  bool _ownsController = false;
  bool _pendingScrollToBottom = false;
  bool _hasNewOutputWhilePaused = false;
  bool _userScrollInProgress = false;
  double _contentWidth = 0;
  ({int cols, int rows})? _lastViewportGrid;

  int? _lastRenderedCacheKey;
  Widget? _lastRenderedTerminalText;

  @override
  void initState() {
    super.initState();
    _resolveController();
  }

  @override
  void didUpdateWidget(PaneTerminalView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.followController != oldWidget.followController) {
      _controller.removeListener(_handleFollowChanged);
      if (_ownsController) {
        _controller.dispose();
      }
      _resolveController();
    }
    if (widget.viewportRequestGeneration !=
            oldWidget.viewportRequestGeneration ||
        (oldWidget.onViewportChanged == null &&
            widget.onViewportChanged != null)) {
      _lastViewportGrid = null;
    }

    _updateNewOutputFlag(oldWidget);
    _scheduleScrollToBottom();
    if (!_controller.following) {
      _handlePausedContentUpdate(oldWidget);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_handleFollowChanged);
    if (_ownsController) {
      _controller.dispose();
    }
    _scrollController.dispose();
    super.dispose();
  }

  void _resolveController() {
    final TerminalFollowController? provided = widget.followController;
    if (provided != null) {
      _controller = provided;
      _ownsController = false;
    } else {
      _controller = TerminalFollowController();
      _ownsController = true;
    }
    _controller.addListener(_handleFollowChanged);
  }

  @override
  Widget build(BuildContext context) {
    _scheduleScrollToBottom();

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        _reportViewport(context, constraints);
        return DecoratedBox(
          key: const ValueKey<String>('pane-terminal-view-surface'),
          decoration: BoxDecoration(
            color: _surfaceColor,
            border: Border.all(color: _borderColor),
          ),
          child: ClipRect(
            child: Stack(
              children: <Widget>[
                Positioned.fill(child: _buildBody(context)),
                if (widget.isLoading)
                  const Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    child: LinearProgressIndicator(minHeight: 2),
                  ),
                if (_shouldShowContent && !_controller.following)
                  Positioned(
                    right: 16,
                    bottom: 16,
                    child: TerminalJumpToBottomButton(
                      onPressed: _controller.requestResume,
                      hasNewOutput: _hasNewOutputWhilePaused,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _reportViewport(BuildContext context, BoxConstraints constraints) {
    final void Function(int cols, int rows)? callback =
        widget.onViewportChanged;
    if (callback == null ||
        !constraints.hasBoundedWidth ||
        !constraints.hasBoundedHeight ||
        !constraints.maxWidth.isFinite ||
        !constraints.maxHeight.isFinite) {
      return;
    }

    final TextStyle textStyle = _terminalTextStyle(context);
    final TextPainter painter = TextPainter(
      text: TextSpan(text: 'W', style: textStyle),
      textDirection: TextDirection.ltr,
    )..layout();
    final double cellWidth = painter.width;
    painter.dispose();
    final double lineHeight =
        (textStyle.fontSize ?? 12) * (textStyle.height ?? 1.25);
    final double contentWidth = constraints.maxWidth - _horizontalPadding - 2;
    // The scroll content reserves 14px above and 18px below its text. Keeping
    // that exact padding in the grid calculation prevents an optimistic fit.
    final double contentHeight = constraints.maxHeight - 34;
    if (cellWidth <= 0 ||
        lineHeight <= 0 ||
        contentWidth <= 0 ||
        contentHeight <= 0) {
      return;
    }

    final ({int cols, int rows}) grid = (
      cols: (contentWidth / cellWidth).floor(),
      rows: (contentHeight / lineHeight).floor(),
    );
    if (grid.cols <= 0 || grid.rows <= 0 || grid == _lastViewportGrid) {
      return;
    }

    _lastViewportGrid = grid;
    final int requestGeneration = widget.viewportRequestGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          requestGeneration != widget.viewportRequestGeneration ||
          grid != _lastViewportGrid) {
        return;
      }
      callback(grid.cols, grid.rows);
    });
  }

  Widget _buildBody(BuildContext context) {
    if (widget.hasFailure) {
      return _TerminalStateMessage(
        icon: Icons.error_outline,
        message: widget.failureMessage,
      );
    }

    final TmuxPaneContent? content = widget.content;
    if (content == null || content.lines.isEmpty) {
      return _TerminalStateMessage(
        icon: widget.isLoading
            ? Icons.hourglass_empty_outlined
            : Icons.terminal_outlined,
        message: widget.isLoading ? widget.loadingMessage : widget.emptyMessage,
      );
    }

    final TmuxPaneContent boundedContent = _boundedContent(content);
    final TextStyle textStyle = _terminalTextStyle(context);

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double available = constraints.maxWidth - _horizontalPadding;
        _contentWidth = available > 0 ? available : constraints.maxWidth;
        return NotificationListener<ScrollNotification>(
          onNotification: _handleScrollNotification,
          child: Scrollbar(
            controller: _scrollController,
            thumbVisibility: true,
            child: SingleChildScrollView(
              key: const ValueKey<String>('pane-terminal-view-scroll'),
              controller: _scrollController,
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 18),
              child: _buildTerminalText(boundedContent, textStyle),
            ),
          ),
        );
      },
    );
  }

  // Reuses the cached rendered text when the bounded content, cap, and font are
  // unchanged, so an identical poll neither rebuilds the ANSI spans nor drops
  // an in-progress text selection.
  Widget _buildTerminalText(
    TmuxPaneContent boundedContent,
    TextStyle textStyle,
  ) {
    final int cacheKey = Object.hash(
      boundedContent.rawText,
      widget.maxLineCount,
      textStyle.fontSize,
    );
    final Widget? cached = _lastRenderedTerminalText;
    if (cached != null && _lastRenderedCacheKey == cacheKey) {
      return cached;
    }

    final Widget built = _TerminalText(
      content: boundedContent,
      textStyle: textStyle,
    );
    _lastRenderedCacheKey = cacheKey;
    _lastRenderedTerminalText = built;
    return built;
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _userScrollInProgress = true;
      _noteUserScrollPosition(notification.metrics);
      return false;
    }
    if (notification is ScrollUpdateNotification &&
        notification.dragDetails != null) {
      _userScrollInProgress = true;
      _noteUserScrollPosition(notification.metrics);
      return false;
    }
    if (notification is UserScrollNotification &&
        notification.direction != ScrollDirection.idle) {
      _userScrollInProgress = true;
      _noteUserScrollPosition(notification.metrics);
      return false;
    }
    if (_userScrollInProgress &&
        (notification is ScrollEndNotification ||
            (notification is UserScrollNotification &&
                notification.direction == ScrollDirection.idle))) {
      _userScrollInProgress = false;
      _noteUserScrollPosition(notification.metrics);
    }
    return false;
  }

  void _noteUserScrollPosition(ScrollMetrics metrics) {
    final TextStyle textStyle = _terminalTextStyle(context);
    final double lineHeight =
        (textStyle.fontSize ?? 12) * (textStyle.height ?? 1.25);
    final double threshold = lineHeight * 1.5;
    final bool atBottom = metrics.pixels >= metrics.maxScrollExtent - threshold;
    _controller.noteUserPosition(atBottom: atBottom);
  }

  void _handleFollowChanged() {
    if (!mounted) {
      return;
    }
    final bool following = _controller.following;
    setState(() {
      if (following) {
        _hasNewOutputWhilePaused = false;
      }
    });
    if (following) {
      _scheduleScrollToBottom();
    }
  }

  void _updateNewOutputFlag(PaneTerminalView oldWidget) {
    if (_controller.following) {
      return;
    }
    final int oldCount = oldWidget.content?.lines.length ?? 0;
    final int newCount = widget.content?.lines.length ?? 0;
    if (oldCount != newCount) {
      _hasNewOutputWhilePaused = true;
    }
  }

  TextStyle _terminalTextStyle(BuildContext context) {
    final TextStyle? base = Theme.of(context).textTheme.bodySmall;
    final double scaledSize = (base?.fontSize ?? 12) * widget.fontScale;
    return base?.copyWith(
          color: _textColor,
          fontFamily: 'monospace',
          height: 1.25,
          fontSize: scaledSize,
        ) ??
        TextStyle(
          color: _textColor,
          fontFamily: 'monospace',
          height: 1.25,
          fontSize: scaledSize,
        );
  }

  TmuxPaneContent _boundedContent(TmuxPaneContent content) {
    return _boundedContentFor(content, widget.maxLineCount);
  }

  TmuxPaneContent _boundedContentFor(
    TmuxPaneContent content,
    int maxLineCount,
  ) {
    if (maxLineCount <= 0 || content.lines.length <= maxLineCount) {
      return content;
    }

    return TmuxParser.parsePaneContent(content.rawText, maxLines: maxLineCount);
  }

  bool get _shouldShowContent {
    final TmuxPaneContent? content = widget.content;
    return !widget.hasFailure && content != null && content.lines.isNotEmpty;
  }

  void _scheduleScrollToBottom() {
    if (!_controller.following ||
        !_shouldShowContent ||
        _pendingScrollToBottom) {
      return;
    }

    _pendingScrollToBottom = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pendingScrollToBottom = false;
      if (!mounted ||
          !_controller.following ||
          !_shouldShowContent ||
          !_scrollController.hasClients) {
        return;
      }

      final ScrollPosition position = _scrollController.position;
      if (position.maxScrollExtent <= 0) {
        return;
      }

      position.jumpTo(position.maxScrollExtent);
    });
  }

  // While Paused, best-effort keeps the reader's content stable as the sliding
  // window trims lines off the top: compensate the offset by the trimmed
  // prefix's rendered height, or hold the current offset when the shift is
  // ambiguous. Never jumps to the bottom.
  void _handlePausedContentUpdate(PaneTerminalView oldWidget) {
    final TmuxPaneContent? oldContent = oldWidget.content;
    final TmuxPaneContent? newContent = widget.content;
    if (oldContent == null || newContent == null) {
      _scheduleHoldOffset();
      return;
    }

    final List<String> oldLines = _boundedContentFor(
      oldContent,
      oldWidget.maxLineCount,
    ).lines;
    final List<String> newLines = _boundedContentFor(
      newContent,
      widget.maxLineCount,
    ).lines;
    if (listEquals(oldLines, newLines)) {
      return;
    }

    final int? dropped = _scrollAnchor.droppedPrefixLineCount(
      oldLines: oldLines,
      newLines: newLines,
    );
    if (dropped == null || dropped == 0) {
      _scheduleHoldOffset();
      return;
    }

    final String droppedText = '${oldLines.sublist(0, dropped).join('\n')}\n';
    _scheduleDriftCompensation(droppedText, _terminalTextStyle(context));
  }

  void _scheduleDriftCompensation(String droppedText, TextStyle textStyle) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _controller.following || !_scrollController.hasClients) {
        return;
      }

      final double width = _contentWidth;
      final TextPainter painter = TextPainter(
        text: TextSpan(text: droppedText, style: textStyle),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: width > 0 ? width : double.infinity);
      final ScrollPosition position = _scrollController.position;
      final double target = (position.pixels - painter.height).clamp(
        0.0,
        position.maxScrollExtent,
      );
      painter.dispose();
      position.jumpTo(target);
    });
  }

  void _scheduleHoldOffset() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _controller.following || !_scrollController.hasClients) {
        return;
      }

      final ScrollPosition position = _scrollController.position;
      if (position.pixels > position.maxScrollExtent) {
        position.jumpTo(position.maxScrollExtent);
      }
    });
  }
}

class _TerminalText extends StatelessWidget {
  const _TerminalText({required this.content, required this.textStyle});

  final TmuxPaneContent content;
  final TextStyle textStyle;

  @override
  Widget build(BuildContext context) {
    if (!content.hasAnsiCodes) {
      return SelectableText(content.lines.join('\n'), style: textStyle);
    }

    return SelectableText.rich(
      const TmuxPaneContentTextSpanBuilder().build(content, style: textStyle),
    );
  }
}

class _TerminalStateMessage extends StatelessWidget {
  const _TerminalStateMessage({required this.icon, required this.message});

  final IconData icon;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, color: _PaneTerminalColors.muted),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: _PaneTerminalColors.muted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

abstract final class _PaneTerminalColors {
  static const Color muted = _PaneTerminalViewState._mutedTextColor;
}
