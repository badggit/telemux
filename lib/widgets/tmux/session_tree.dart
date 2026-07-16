import 'package:flutter/material.dart';
import 'package:telemux/services/tmux/tmux_parser.dart';

class SessionTree extends StatelessWidget {
  const SessionTree({
    required this.sessions,
    required this.selectedSessionId,
    required this.selectedWindowId,
    required this.selectedPaneId,
    required this.onSessionSelected,
    required this.onWindowSelected,
    required this.onPaneSelected,
    this.onPaneConsoleOpened,
    super.key,
  });

  final List<TmuxSession> sessions;
  final String? selectedSessionId;
  final String? selectedWindowId;
  final String? selectedPaneId;
  final ValueChanged<String> onSessionSelected;
  final ValueChanged<String> onWindowSelected;
  final ValueChanged<String> onPaneSelected;
  final ValueChanged<String>? onPaneConsoleOpened;

  @override
  Widget build(BuildContext context) {
    if (sessions.isEmpty) {
      return const Center(child: Text('No tmux sessions'));
    }

    // Nested ExpansionTiles paint default top/bottom divider borders when
    // expanded; overriding both shapes with an all-`none` Border removes the
    // doubled guide lines that otherwise stack at the last child.
    return ExpansionTileTheme(
      data: const ExpansionTileThemeData(
        shape: Border(),
        collapsedShape: Border(),
      ),
      child: ListView.builder(
        padding: const EdgeInsets.all(8),
        itemCount: sessions.length,
        itemBuilder: (BuildContext context, int index) {
          final TmuxSession session = sessions[index];

          return _SessionTile(
            session: session,
            selectedSessionId: selectedSessionId,
            selectedWindowId: selectedWindowId,
            selectedPaneId: selectedPaneId,
            onSessionSelected: onSessionSelected,
            onWindowSelected: onWindowSelected,
            onPaneSelected: onPaneSelected,
            onPaneConsoleOpened: onPaneConsoleOpened,
          );
        },
      ),
    );
  }
}

// tmux session ids look like "$0"; the label shows the bare number in parens.
String _sessionNumber(String sessionId) {
  return sessionId.startsWith(r'$') ? sessionId.substring(1) : sessionId;
}

class _SessionTile extends StatelessWidget {
  const _SessionTile({
    required this.session,
    required this.selectedSessionId,
    required this.selectedWindowId,
    required this.selectedPaneId,
    required this.onSessionSelected,
    required this.onWindowSelected,
    required this.onPaneSelected,
    required this.onPaneConsoleOpened,
  });

  final TmuxSession session;
  final String? selectedSessionId;
  final String? selectedWindowId;
  final String? selectedPaneId;
  final ValueChanged<String> onSessionSelected;
  final ValueChanged<String> onWindowSelected;
  final ValueChanged<String> onPaneSelected;
  final ValueChanged<String>? onPaneConsoleOpened;

  @override
  Widget build(BuildContext context) {
    final bool selected = session.id == selectedSessionId;

    return ExpansionTile(
      key: ValueKey<String>('session-${session.id}-$selected'),
      initiallyExpanded: selected,
      leading: Icon(
        selected ? Icons.account_tree : Icons.account_tree_outlined,
      ),
      title: Text('${session.name} (${_sessionNumber(session.id)})'),
      subtitle: Text('${session.windowCount} windows'),
      onExpansionChanged: (bool expanded) {
        if (expanded) {
          onSessionSelected(session.id);
        }
      },
      children: session.windows.map((TmuxWindow window) {
        return _WindowTile(
          window: window,
          selectedWindowId: selectedWindowId,
          selectedPaneId: selectedPaneId,
          onWindowSelected: onWindowSelected,
          onPaneSelected: onPaneSelected,
          onPaneConsoleOpened: onPaneConsoleOpened,
        );
      }).toList(growable: false),
    );
  }
}

class _WindowTile extends StatelessWidget {
  const _WindowTile({
    required this.window,
    required this.selectedWindowId,
    required this.selectedPaneId,
    required this.onWindowSelected,
    required this.onPaneSelected,
    required this.onPaneConsoleOpened,
  });

  final TmuxWindow window;
  final String? selectedWindowId;
  final String? selectedPaneId;
  final ValueChanged<String> onWindowSelected;
  final ValueChanged<String> onPaneSelected;
  final ValueChanged<String>? onPaneConsoleOpened;

  @override
  Widget build(BuildContext context) {
    final bool selected = window.id == selectedWindowId;

    return Padding(
      padding: const EdgeInsets.only(left: 16),
      child: ExpansionTile(
        key: ValueKey<String>('window-${window.id}-$selected'),
        initiallyExpanded: selected,
        leading: Icon(
          selected ? Icons.web_asset : Icons.web_asset_outlined,
        ),
        title: Text('${window.index}: ${window.name}'),
        subtitle: Text('${window.paneCount} panes'),
        onExpansionChanged: (bool expanded) {
          if (expanded) {
            onWindowSelected(window.id);
          }
        },
        children: window.panes.map((TmuxPane pane) {
          return _PaneTile(
            pane: pane,
            selected: pane.id == selectedPaneId,
            onPaneSelected: onPaneSelected,
            onPaneConsoleOpened: onPaneConsoleOpened,
          );
        }).toList(growable: false),
      ),
    );
  }
}

class _PaneTile extends StatelessWidget {
  const _PaneTile({
    required this.pane,
    required this.selected,
    required this.onPaneSelected,
    required this.onPaneConsoleOpened,
  });

  final TmuxPane pane;
  final bool selected;
  final ValueChanged<String> onPaneSelected;
  final ValueChanged<String>? onPaneConsoleOpened;

  @override
  Widget build(BuildContext context) {
    final ValueChanged<String>? openConsole = onPaneConsoleOpened;

    return Padding(
      padding: const EdgeInsets.only(left: 32),
      child: ListTile(
        selected: selected,
        leading: Icon(
          selected ? Icons.terminal : Icons.terminal_outlined,
        ),
        title: Text('Pane ${pane.index}'),
        subtitle: Text('${pane.width}x${pane.height}'),
        trailing: IconButton(
          onPressed: openConsole == null
              ? null
              : () {
                  openConsole(pane.id);
                },
          icon: const Icon(Icons.open_in_new_outlined),
          tooltip: 'Open pane console',
        ),
        onTap: () {
          onPaneSelected(pane.id);
        },
      ),
    );
  }
}
