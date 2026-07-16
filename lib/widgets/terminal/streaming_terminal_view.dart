import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

/// Thin wrapper around xterm's [TerminalView] that owns the font scaling and the
/// one-shot first-layout resize. Keeping this separate lets the streaming
/// console layer its chrome (keys bar, compose, quick commands) around a stable
/// terminal surface without re-deriving the terminal styling each time.
class StreamingTerminalView extends StatefulWidget {
  const StreamingTerminalView({
    required this.terminal,
    required this.controller,
    required this.scrollController,
    this.fontScale = 1.0,
    this.onInitialViewportResize,
    this.onAlternateBufferScroll,
    super.key,
  });

  // Base cell font size in logical pixels before the settings scale multiplier
  // is applied. It matches the classic console's readable phone default.
  static const double baseFontSize = 14.0;

  // Line height as a multiple of the font size, matching TerminalStyle's
  // default height for the initial viewport row estimate.
  static const double lineHeightFactor = 1.2;

  final Terminal terminal;
  final TerminalController controller;
  final ScrollController scrollController;
  final double fontScale;

  // Invoked exactly once after the first real layout with an estimated column /
  // row count so the holder can push a single explicit SIGWINCH. That guarantees
  // a redraw even when the measured geometry equals the PTY's 80x24 default,
  // where the engine's own resize notification would otherwise be a no-op.
  final void Function(int cols, int rows)? onInitialViewportResize;

  final void Function(double deltaPixels)? onAlternateBufferScroll;

  @override
  State<StreamingTerminalView> createState() => _StreamingTerminalViewState();
}

class _StreamingTerminalViewState extends State<StreamingTerminalView> {
  bool _initialResizeSent = false;
  bool _usingAlternateBuffer = false;
  int _terminalGeneration = 0;

  @override
  void initState() {
    super.initState();
    _usingAlternateBuffer = widget.terminal.isUsingAltBuffer;
    widget.terminal.addListener(_handleTerminalStateChanged);
  }

  @override
  void didUpdateWidget(StreamingTerminalView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.terminal, widget.terminal)) {
      oldWidget.terminal.removeListener(_handleTerminalStateChanged);
      widget.terminal.addListener(_handleTerminalStateChanged);
      _terminalGeneration += 1;
      _initialResizeSent = false;
      _usingAlternateBuffer = widget.terminal.isUsingAltBuffer;
      widget.controller.clearSelection();
    }
  }

  @override
  void dispose() {
    widget.terminal.removeListener(_handleTerminalStateChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final double fontSize =
        StreamingTerminalView.baseFontSize * widget.fontScale;

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        _scheduleInitialResize(constraints, fontSize);
        Widget terminalView = TerminalView(
          widget.terminal,
          controller: widget.controller,
          scrollController: widget.scrollController,
          autoResize: true,
          textStyle: TerminalStyle(fontSize: fontSize),
          keyboardType: TextInputType.text,
          simulateScroll: widget.onAlternateBufferScroll == null,
        );
        if (!_usingAlternateBuffer) {
          terminalView = GestureDetector(
            key: const ValueKey<String>('streaming-terminal-touch-scroll'),
            behavior: HitTestBehavior.translucent,
            onVerticalDragUpdate: _handleTouchScroll,
            child: terminalView,
          );
        } else if (widget.onAlternateBufferScroll != null) {
          terminalView = Listener(
            key: const ValueKey<String>(
              'streaming-terminal-alternate-touch-scroll',
            ),
            behavior: HitTestBehavior.translucent,
            onPointerMove: _handleAlternateBufferPointerMove,
            child: terminalView,
          );
        }
        return terminalView;
      },
    );
  }

  // xterm's normal scrollback view can lose the touch drag arena to its text
  // selection handler. Only the normal buffer ever owns local scrolling.
  void _handleTouchScroll(DragUpdateDetails details) {
    if (!widget.scrollController.hasClients) {
      return;
    }
    final ScrollPosition position = widget.scrollController.position;
    if (position.maxScrollExtent <= position.minScrollExtent) {
      return;
    }
    final double target = (position.pixels - details.delta.dy)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    if (target != position.pixels) {
      position.jumpTo(target);
    }
  }

  void _handleAlternateBufferPointerMove(PointerMoveEvent event) {
    if (event.delta.dy != 0) {
      widget.onAlternateBufferScroll?.call(event.delta.dy);
    }
  }

  void _handleTerminalStateChanged() {
    final bool usingAlternateBuffer = widget.terminal.isUsingAltBuffer;
    if (_usingAlternateBuffer == usingAlternateBuffer) {
      return;
    }
    setState(() {
      _usingAlternateBuffer = usingAlternateBuffer;
    });
  }

  // Estimates cols/rows from the viewport and the font metrics (monospace
  // advance ~0.6em, line height 1.2em to match TerminalStyle's default height)
  // and fires the one-shot resize after the frame. The engine's own autoResize
  // still reports the exact geometry afterwards; this only forces the initial
  // redraw.
  void _scheduleInitialResize(BoxConstraints constraints, double fontSize) {
    if (_initialResizeSent) {
      return;
    }
    if (!constraints.hasBoundedWidth || !constraints.hasBoundedHeight) {
      return;
    }
    if (constraints.maxWidth <= 0 || constraints.maxHeight <= 0) {
      return;
    }

    _initialResizeSent = true;
    final int terminalGeneration = _terminalGeneration;
    final Terminal terminal = widget.terminal;
    final double cellWidth = fontSize * 0.6;
    final double cellHeight = fontSize * StreamingTerminalView.lineHeightFactor;
    final int cols = math.max(1, (constraints.maxWidth / cellWidth).floor());
    final int rows = math.max(1, (constraints.maxHeight / cellHeight).floor());

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          terminalGeneration != _terminalGeneration ||
          !identical(terminal, widget.terminal)) {
        return;
      }
      widget.onInitialViewportResize?.call(cols, rows);
    });
  }
}
