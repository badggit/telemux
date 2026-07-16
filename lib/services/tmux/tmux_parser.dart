import 'package:telemux/services/tmux/tmux_commands.dart';

class TmuxSession {
  const TmuxSession({
    required this.name,
    required this.id,
    required this.created,
    required this.attached,
    required this.windowCount,
    this.windows = const <TmuxWindow>[],
  });

  final String name;
  final String id;
  final int created;
  final bool attached;
  final int windowCount;
  final List<TmuxWindow> windows;
}

class TmuxWindow {
  const TmuxWindow({
    required this.index,
    required this.id,
    required this.name,
    required this.active,
    required this.paneCount,
    this.panes = const <TmuxPane>[],
  });

  final int index;
  final String id;
  final String name;
  final bool active;
  final int paneCount;
  final List<TmuxPane> panes;
}

class TmuxPane {
  const TmuxPane({
    required this.index,
    required this.id,
    required this.active,
    required this.width,
    required this.height,
  });

  final int index;
  final String id;
  final bool active;
  final int width;
  final int height;
}

class TmuxPaneContent {
  const TmuxPaneContent({
    required this.rawText,
    required this.plainText,
    required this.lines,
    required this.hasAnsiCodes,
  });

  final String rawText;
  final String plainText;
  final List<String> lines;
  final bool hasAnsiCodes;
}

class TmuxParser {
  static const String delimiter = TmuxCommands.delimiter;

  static final RegExp _ansiPattern = RegExp(r'\x1B\[[0-?]*[ -/]*[@-~]');

  static List<TmuxSession> parseFullTree(String output) {
    final Map<String, _SessionBuilder> sessions = <String, _SessionBuilder>{};

    for (final String line in _lines(output)) {
      final _FullPaneRow? row = _parseFullPaneRow(line);
      if (row == null) {
        continue;
      }

      final _SessionBuilder session = sessions.putIfAbsent(
        row.sessionId,
        () => _SessionBuilder(name: row.sessionName, id: row.sessionId),
      );
      final _WindowBuilder window = session.windows.putIfAbsent(
        row.windowIndex,
        () => _WindowBuilder(
          index: row.windowIndex,
          id: row.windowId,
          name: row.windowName,
          active: row.windowActive,
          paneCount: row.windowPaneCount,
        ),
      );
      window.panes.add(row.pane);
    }

    return sessions.values.map((session) => session.toSession()).toList();
  }

  static String stripAnsiCodes(String text) {
    return text.replaceAll(_ansiPattern, '');
  }

  static TmuxPaneContent parsePaneContent(
    String output, {
    int maxLines = 0,
  }) {
    final String boundedOutput = _tailLines(output, maxLines);
    final String plainText = stripAnsiCodes(boundedOutput);
    final List<String> lines = plainText.split('\n').toList();

    while (lines.isNotEmpty && lines.last.isEmpty) {
      lines.removeLast();
    }

    return TmuxPaneContent(
      rawText: boundedOutput,
      plainText: plainText,
      lines: lines,
      hasAnsiCodes: plainText != boundedOutput,
    );
  }

  static String _tailLines(String output, int maxLines) {
    if (maxLines <= 0 || output.isEmpty) {
      return output;
    }

    final bool hasTrailingNewline = output.endsWith('\n');
    final List<String> lines = output.split('\n');
    if (hasTrailingNewline && lines.isNotEmpty && lines.last.isEmpty) {
      lines.removeLast();
    }

    if (lines.length <= maxLines) {
      return output;
    }

    final String boundedOutput = lines.skip(lines.length - maxLines).join('\n');
    if (hasTrailingNewline) {
      return '$boundedOutput\n';
    }

    return boundedOutput;
  }

  static Iterable<String> _lines(String output) {
    return output.split('\n').map((String line) => line.trim()).where(
          (String line) => line.isNotEmpty,
        );
  }

  static _FullPaneRow? _parseFullPaneRow(String row) {
    final List<String> parts = row.split(delimiter);
    if (parts.length != 12 ||
        parts[0].isEmpty ||
        parts[1].isEmpty ||
        parts[3].isEmpty ||
        parts[8].isEmpty) {
      return null;
    }

    final int? windowIndex = int.tryParse(parts[2]);
    final int? windowPaneCount = int.tryParse(parts[6]);
    final int? paneIndex = int.tryParse(parts[7]);
    final int? paneWidth = int.tryParse(parts[10]);
    final int? paneHeight = int.tryParse(parts[11]);
    if (windowIndex == null ||
        windowPaneCount == null ||
        paneIndex == null ||
        paneWidth == null ||
        paneHeight == null) {
      return null;
    }

    return _FullPaneRow(
      sessionName: parts[0],
      sessionId: parts[1],
      windowIndex: windowIndex,
      windowId: parts[3],
      windowName: parts[4],
      windowActive: parts[5] == '1',
      windowPaneCount: windowPaneCount,
      pane: TmuxPane(
        index: paneIndex,
        id: parts[8],
        active: parts[9] == '1',
        width: paneWidth,
        height: paneHeight,
      ),
    );
  }
}

class _SessionBuilder {
  _SessionBuilder({
    required this.name,
    required this.id,
  });

  final String name;
  final String id;
  final Map<int, _WindowBuilder> windows = <int, _WindowBuilder>{};

  TmuxSession toSession() {
    final List<TmuxWindow> builtWindows =
        windows.values.map((window) => window.toWindow()).toList()
          ..sort((TmuxWindow first, TmuxWindow second) {
            return first.index.compareTo(second.index);
          });

    bool hasActiveWindow = false;
    for (final TmuxWindow window in builtWindows) {
      if (window.active) {
        hasActiveWindow = true;
        break;
      }
    }

    return TmuxSession(
      name: name,
      id: id,
      created: 0,
      attached: hasActiveWindow,
      windowCount: builtWindows.length,
      windows: builtWindows,
    );
  }
}

class _WindowBuilder {
  _WindowBuilder({
    required this.index,
    required this.id,
    required this.name,
    required this.active,
    required this.paneCount,
  });

  final int index;
  final String id;
  final String name;
  final bool active;
  final int paneCount;
  final List<TmuxPane> panes = <TmuxPane>[];

  TmuxWindow toWindow() {
    final List<TmuxPane> builtPanes = List<TmuxPane>.of(panes)
      ..sort((TmuxPane first, TmuxPane second) {
        return first.index.compareTo(second.index);
      });

    return TmuxWindow(
      index: index,
      id: id,
      name: name,
      active: active,
      paneCount: paneCount,
      panes: builtPanes,
    );
  }
}

class _FullPaneRow {
  const _FullPaneRow({
    required this.sessionName,
    required this.sessionId,
    required this.windowIndex,
    required this.windowId,
    required this.windowName,
    required this.windowActive,
    required this.windowPaneCount,
    required this.pane,
  });

  final String sessionName;
  final String sessionId;
  final int windowIndex;
  final String windowId;
  final String windowName;
  final bool windowActive;
  final int windowPaneCount;
  final TmuxPane pane;
}
