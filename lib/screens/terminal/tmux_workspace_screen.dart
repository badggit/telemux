import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/models/terminal_engine.dart';
import 'package:telemux/models/terminal_settings.dart';
import 'package:telemux/providers/active_connection_provider.dart';
import 'package:telemux/providers/active_interactive_client_provider.dart';
import 'package:telemux/providers/terminal_settings_provider.dart';
import 'package:telemux/providers/tmux_pane_terminal_provider.dart';
import 'package:telemux/providers/tmux_workspace_provider.dart';
import 'package:telemux/screens/terminal/pane_console_launch_target.dart';
import 'package:telemux/screens/terminal/pane_console_launcher.dart';
import 'package:telemux/screens/terminal/streaming_console_screen.dart';
import 'package:telemux/services/tmux/tmux_parser.dart';
import 'package:telemux/widgets/terminal/pane_capture_view.dart';
import 'package:telemux/widgets/tmux/session_tree.dart';

typedef TmuxPaneConsoleOpener = void Function(
  BuildContext context,
  TmuxSession session,
  TmuxWindow window,
  TmuxPane pane,
);

class TmuxWorkspaceScreen extends ConsumerStatefulWidget {
  const TmuxWorkspaceScreen({
    this.onOpenPaneConsole,
    super.key,
  });

  final TmuxPaneConsoleOpener? onOpenPaneConsole;

  @override
  ConsumerState<TmuxWorkspaceScreen> createState() {
    return _TmuxWorkspaceScreenState();
  }
}

class _TmuxWorkspaceScreenState extends ConsumerState<TmuxWorkspaceScreen> {
  @override
  void initState() {
    super.initState();
    // Auto-load on first open so the workspace populates without a manual
    // Refresh. Guarding on `idle` means it only fires for a usable session that
    // has not loaded yet, so re-entering an already-ready workspace keeps its
    // sessions and selection intact.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }

      if (ref.read(tmuxWorkspaceProvider).status == TmuxWorkspaceStatus.idle) {
        unawaited(ref.read(tmuxWorkspaceProvider.notifier).refreshWorkspace());
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<TmuxWorkspaceState>(tmuxWorkspaceProvider, (
      TmuxWorkspaceState? previous,
      TmuxWorkspaceState next,
    ) {
      if (_shouldAutoPreview(next)) {
        unawaited(
          ref.read(tmuxWorkspaceProvider.notifier).captureSelectedPane(),
        );
      }
    });

    final TmuxWorkspaceState state = ref.watch(tmuxWorkspaceProvider);
    final AsyncValue<TerminalSettings> terminalSettings = ref.watch(
      terminalSettingsProvider,
    );
    final TerminalEngine? paneEngine = switch (terminalSettings) {
      AsyncData<TerminalSettings>(:final value)
          when !terminalSettings.isLoading && !terminalSettings.hasError =>
        value.engine,
      _ => null,
    };
    final String? profileReference = ref
        .watch(activeConnectionProvider)
        .selectedProfileId;
    // The plain SSH console streams over the active interactive client, which is
    // non-null only while a usable session is connected — the precondition for
    // opening a shell without picking a pane (e.g. to bootstrap tmux when no
    // sessions exist yet).
    final bool canOpenPlainConsole =
        ref.watch(activeInteractiveClientProvider) != null;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Workspace'),
        actions: <Widget>[
          IconButton(
            onPressed:
                canOpenPlainConsole ? () => _openPlainSshConsole(context) : null,
            icon: const Icon(Icons.terminal),
            tooltip: 'SSH shell',
          ),
          IconButton(
            onPressed: state.canRefresh
                ? () {
                    unawaited(
                      ref
                          .read(tmuxWorkspaceProvider.notifier)
                          .refreshWorkspace(),
                    );
                  }
                : null,
            icon: const Icon(Icons.refresh_outlined),
            tooltip: 'Refresh workspace',
          ),
        ],
      ),
      body: SafeArea(
        child: _buildBody(ref, state, paneEngine, profileReference),
      ),
    );
  }

  // Auto-populates the pane preview for a freshly selected or reloaded pane so
  // the user does not have to tap the pane label to see it. The state-machine
  // guards make this fire once per selection: capturing flips `isCapturing`,
  // then resolves to either `paneContent` or a `captureFailed` failure — each
  // of which fails this check — so it never loops on failure; a manual refresh
  // clears `paneContent` back to null and re-arms it.
  bool _shouldAutoPreview(TmuxWorkspaceState state) {
    return state.status == TmuxWorkspaceStatus.ready &&
        state.selectedPaneId != null &&
        state.paneContent == null &&
        !state.isCapturing &&
        state.failure?.kind != TmuxWorkspaceUiFailureKind.captureFailed;
  }

  // Opens a plain login shell over SSH, independent of any tmux pane. This is
  // the only entry point that does not require an existing pane, so it is the
  // way to reach a terminal when no tmux session exists yet.
  void _openPlainSshConsole(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) {
          return const StreamingConsoleScreen(
            title: 'SSH shell',
            openMode: StreamingConsoleOpenMode.plainShell,
          );
        },
      ),
    );
  }

  Widget _buildBody(
    WidgetRef ref,
    TmuxWorkspaceState state,
    TerminalEngine? paneEngine,
    String? profileReference,
  ) {
    return switch (state.status) {
      TmuxWorkspaceStatus.disconnected => const _CenteredWorkspaceState(
          icon: Icons.link_off_outlined,
          message: 'No active SSH session',
        ),
      TmuxWorkspaceStatus.idle => _CenteredWorkspaceState(
          icon: Icons.account_tree_outlined,
          message: 'Workspace not loaded',
          action: FilledButton.icon(
            onPressed: () {
              unawaited(
                ref.read(tmuxWorkspaceProvider.notifier).refreshWorkspace(),
              );
            },
            icon: const Icon(Icons.refresh_outlined),
            label: const Text('Refresh'),
          ),
        ),
      TmuxWorkspaceStatus.loading => const Center(
          child: CircularProgressIndicator(),
        ),
      TmuxWorkspaceStatus.empty => _CenteredWorkspaceState(
          icon: Icons.account_tree_outlined,
          message: 'No tmux sessions',
          action: OutlinedButton.icon(
            onPressed: () {
              unawaited(
                ref.read(tmuxWorkspaceProvider.notifier).refreshWorkspace(),
              );
            },
            icon: const Icon(Icons.refresh_outlined),
            label: const Text('Refresh'),
          ),
        ),
      TmuxWorkspaceStatus.failure => _CenteredWorkspaceState(
          icon: Icons.error_outline,
          message: 'Workspace unavailable',
          action: OutlinedButton.icon(
            onPressed: () {
              unawaited(
                ref.read(tmuxWorkspaceProvider.notifier).refreshWorkspace(),
              );
            },
            icon: const Icon(Icons.refresh_outlined),
            label: const Text('Retry'),
          ),
        ),
      TmuxWorkspaceStatus.ready => _WorkspaceContent(
          state: state,
          paneEngine: paneEngine,
          profileReference: profileReference,
          onOpenPaneConsole: widget.onOpenPaneConsole,
        ),
    };
  }
}

class _WorkspaceContent extends ConsumerStatefulWidget {
  const _WorkspaceContent({
    required this.state,
    required this.paneEngine,
    required this.profileReference,
    required this.onOpenPaneConsole,
  });

  final TmuxWorkspaceState state;
  final TerminalEngine? paneEngine;
  final String? profileReference;
  final TmuxPaneConsoleOpener? onOpenPaneConsole;

  @override
  ConsumerState<_WorkspaceContent> createState() {
    return _WorkspaceContentState();
  }
}

class _WorkspaceContentState extends ConsumerState<_WorkspaceContent> {
  // Fraction of the phone-layout height given to the pane preview panel; the
  // user drags the divider handle to rebalance it against the session tree.
  double _previewFraction = 0.5;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final TerminalEngine? engine = widget.paneEngine;
        final Widget tree = SessionTree(
          sessions: widget.state.sessions,
          selectedSessionId: widget.state.selectedSessionId,
          selectedWindowId: widget.state.selectedWindowId,
          selectedPaneId: widget.state.selectedPaneId,
          onSessionSelected: (String id) {
            ref.read(tmuxWorkspaceProvider.notifier).selectSession(id);
          },
          onWindowSelected: (String id) {
            ref.read(tmuxWorkspaceProvider.notifier).selectWindow(id);
          },
          onPaneSelected: (String id) {
            _selectPaneForPreview(ref, id);
          },
          onPaneConsoleOpened: engine == null
              ? null
              : (String id) {
                  _openPaneConsole(context, engine, id);
                },
        );
        final Widget capture = PaneCaptureView(
          content: widget.state.paneContent,
          hasSelectedPane: widget.state.selectedPane != null,
          isCapturing: widget.state.isCapturing,
          hasFailure:
              widget.state.failure?.kind ==
              TmuxWorkspaceUiFailureKind.captureFailed,
          onCapture: () {
            unawaited(
              ref.read(tmuxWorkspaceProvider.notifier).captureSelectedPane(),
            );
          },
        );
        final Widget content;

        if (constraints.maxWidth >= 720) {
          content = Row(
            children: <Widget>[
              SizedBox(width: 320, child: tree),
              const VerticalDivider(width: 1),
              Expanded(child: capture),
            ],
          );
        } else {
          final double totalHeight = constraints.maxHeight;
          const double handleHeight = 16;
          final double previewHeight =
              ((totalHeight - handleHeight) * _previewFraction).clamp(
            0.0,
            totalHeight - handleHeight,
          );
          final double treeHeight = totalHeight - handleHeight - previewHeight;

          content = Column(
            children: <Widget>[
              SizedBox(height: treeHeight, child: tree),
              _buildPreviewDragHandle(handleHeight, totalHeight),
              SizedBox(height: previewHeight, child: capture),
            ],
          );
        }

        return content;
      },
    );
  }

  // Divider handle that lets the user drag the phone-layout split. Dragging
  // down (positive dy) shrinks the preview and grows the tree.
  Widget _buildPreviewDragHandle(double handleHeight, double totalHeight) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeRow,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragUpdate: (DragUpdateDetails details) {
          setState(() {
            final double denom = totalHeight - handleHeight;
            if (denom <= 0) {
              return;
            }
            _previewFraction = (_previewFraction - details.delta.dy / denom)
                .clamp(0.15, 0.85);
          });
        },
        child: SizedBox(
          height: handleHeight,
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              const Divider(height: 1),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Only selects the pane; the workspace screen's provider listener performs the
  // preview capture, so calling it here too would double-capture.
  void _selectPaneForPreview(WidgetRef ref, String paneId) {
    ref.read(tmuxWorkspaceProvider.notifier).selectPane(paneId);
  }

  void _openPaneConsole(
    BuildContext context,
    TerminalEngine engine,
    String paneId,
  ) {
    final _PaneConsoleTarget? target = _targetForPane(widget.state, paneId);
    if (target == null) {
      return;
    }

    // The injected opener (tests) intercepts before any routing so it can assert
    // the resolved session/window/pane without pushing a real console.
    final TmuxPaneConsoleOpener? opener = widget.onOpenPaneConsole;
    if (opener != null) {
      opener(context, target.session, target.window, target.pane);
      return;
    }

    Navigator.of(context).push(
      paneConsoleRoute(
        engine,
        PaneConsoleLaunchTarget(
          paneId: target.pane.id,
          sessionId: target.session.id,
          sessionName: target.session.name,
          visibleLineCount: target.pane.height,
          display: TmuxPaneTerminalDisplay(
            sessionLabel: target.session.name,
            windowLabel: 'Window ${target.window.index}: ${target.window.name}',
            paneLabel: 'Pane ${target.pane.index}',
          ),
          profileReference: widget.profileReference,
        ),
      ),
    );
  }
}

class _CenteredWorkspaceState extends StatelessWidget {
  const _CenteredWorkspaceState({
    required this.icon,
    required this.message,
    this.action,
  });

  final IconData icon;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final Widget? stateAction = action;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 40),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            if (stateAction != null) ...<Widget>[
              const SizedBox(height: 16),
              stateAction,
            ],
          ],
        ),
      ),
    );
  }
}

final class _PaneConsoleTarget {
  const _PaneConsoleTarget({
    required this.session,
    required this.window,
    required this.pane,
  });

  final TmuxSession session;
  final TmuxWindow window;
  final TmuxPane pane;
}

_PaneConsoleTarget? _targetForPane(
  TmuxWorkspaceState state,
  String paneId,
) {
  for (final TmuxSession session in state.sessions) {
    for (final TmuxWindow window in session.windows) {
      for (final TmuxPane pane in window.panes) {
        if (pane.id == paneId) {
          return _PaneConsoleTarget(
            session: session,
            window: window,
            pane: pane,
          );
        }
      }
    }
  }

  return null;
}
