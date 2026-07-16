import 'dart:convert';
import 'dart:math';

final class TmuxStdinCommand {
  TmuxStdinCommand({
    required this.command,
    required List<int> stdinBytes,
    this.sensitive = true,
  }) : stdinBytes = List<int>.unmodifiable(stdinBytes);

  final String command;
  final List<int> stdinBytes;
  final bool sensitive;
}
final class TmuxPasteRequest extends TmuxStdinCommand {
  TmuxPasteRequest({
    required super.command,
    required super.stdinBytes,
    required this.bufferName,
    required this.target,
    required this.bracketedPaste,
    super.sensitive = true,
  });

  final String bufferName;
  final String target;
  final bool bracketedPaste;
}

class TmuxCommands {
  // A TAB is safe only because no requested field can carry one: the format
  // asks for ids, counts, flags and the two names tmux escapes control
  // characters in. Punctuation is not escaped, so a printable delimiter could
  // be forged by a session or window name and silently drop the row.
  static const String delimiter = '\t';
  static const int panePreviewLineLimit = 100;
  static const int paneConsoleLineLimit = 1000;
  static const int paneCaptureLineLimit = panePreviewLineLimit;
  static const int minViewportColumns = 1;
  static const int maxViewportColumns = 500;
  static const int minViewportRows = 1;
  static const int maxViewportRows = 500;
  static const String captureViewportLeaseReadyMarker =
      '__TELEMUX_CAPTURE_VIEWPORT_READY__';
  static const String captureViewportLeaseFailureMarker =
      '__TELEMUX_CAPTURE_VIEWPORT_FAILURE__';
  static const String _bufferPrefix = 'telemux-';
  static int _bufferCounter = 0;
  static final Random _secureRandom = Random.secure();

  static String listAllPanes() {
    return 'tmux list-panes -a -F ${_shellQuote([
      '#{session_name}',
      '#{session_id}',
      '#{window_index}',
      '#{window_id}',
      '#{window_name}',
      '#{window_active}',
      '#{window_panes}',
      '#{pane_index}',
      '#{pane_id}',
      '#{pane_active}',
      '#{pane_width}',
      '#{pane_height}',
    ].join(delimiter))}';
  }

  static String selectPane(String paneId) {
    return 'tmux select-pane -t ${_shellQuote(paneId)}';
  }

  // Resolves stable tmux identities before attaching so a stale pane can never
  // fall through to the session's unrelated active pane.
  static String attachPane({
    required String sessionId,
    required String paneId,
    bool focus = false,
    bool fitToViewport = true,
  }) {
    _requireTmuxId(sessionId, prefix: r'$');
    _requireTmuxId(paneId, prefix: '%');

    return _liveAttach(
      pane: _shellQuote(paneId),
      session: _shellQuote(sessionId),
      focus: focus,
      fitToViewport: fitToViewport,
    );
  }

  /// Builds a PTY wrapper that owns temporary Capture geometry until its
  /// channel closes. The protocol on stdin/stdout is restricted to grid sizes
  /// and fixed markers so terminal data cannot cross this boundary.
  static String captureViewportLease({
    required String sessionId,
    required String paneId,
    required int cols,
    required int rows,
  }) {
    _requireTmuxId(sessionId, prefix: r'$');
    _requireTmuxId(paneId, prefix: '%');
    _requireViewportGrid(cols, rows);

    return _captureViewportLease(
      session: _shellQuote(sessionId),
      pane: _shellQuote(paneId),
      cols: cols,
      rows: rows,
    );
  }

  static bool isViewportGridValid(int cols, int rows) {
    return cols >= minViewportColumns &&
        cols <= maxViewportColumns &&
        rows >= minViewportRows &&
        rows <= maxViewportRows;
  }

  static String _liveAttach({
    required String pane,
    required String session,
    required bool focus,
    required bool fitToViewport,
  }) {
    final String owner = _shellQuote(_newFocusOwner());
    final String extendedKeysOwner = _shellQuote(_newFocusOwner());
    final String attachFlags = fitToViewport ? '' : ' -f ignore-size';
    // The attach only proceeds once the target pane reaches its intended final
    // zoom flag, so that flag must be the one actually achievable at runtime.
    // tmux cannot zoom a window that holds a single pane, so a focus attach ends
    // zoomed (1) only when the window has more than one pane and stays unzoomed
    // (0) otherwise; a focusless attach keeps whatever flag it started with,
    // because `select-pane -Z` preserves an existing zoom. Both forms are
    // computed after `original_panes` is captured, never in the prolog: an
    // unassigned variable expands to nothing and final_target_is_current() could
    // then never match the 0|1 flag.
    final String finalZoomedSetup = focus
        ? r'''
telemux_nl='
'
case "$original_panes" in
  *"$telemux_nl"*) final_zoomed=1 ;;
  *) final_zoomed=0 ;;
esac
'''
        : 'final_zoomed=\$original_zoomed\n';
    final String focusSetup = focus
        ? r'''
if [ "$original_zoomed" = 0 ]; then
  owner_is_current || exit 1
  run_if_owner "resize-pane -Z -t $pane_id" || exit $?
  owner_is_current || exit 1
fi
'''
        : '';
    final String focusRestore = focus
        ? r'''
restore_active_pane() {
  window_state=$(tmux display-message -p -t "$window_id" '#{window_zoomed_flag}|#{pane_id}' 2>/dev/null) || return 0
  original_active_window=$(tmux display-message -p -t "$original_active_pane" '#{window_id}' 2>/dev/null) || return 0
  [ "$original_active_window" = "$window_id" ] || return 0
  if [ "$original_zoomed" = 0 ]; then
    if [ "$window_state" = "1|$pane_id" ] && owner_is_current; then
      run_if_owner "resize-pane -Z -t $pane_id" || :
    fi
    window_state=$(tmux display-message -p -t "$window_id" '#{window_zoomed_flag}|#{pane_id}' 2>/dev/null) || return 0
    [ "$window_state" = "0|$pane_id" ] || return 0
    owner_is_current || return 0
    run_if_owner "select-pane -t $original_active_pane" || :
    return 0
  fi
  if [ "$window_state" = "1|$pane_id" ] && owner_is_current; then
    run_if_owner "select-pane -Z -t $original_active_pane" || :
  fi
}
'''
        : r'''
restore_active_pane() {
  current_active_pane=$(tmux display-message -p -t "$window_id" '#{pane_id}' 2>/dev/null) || return 0
  original_active_window=$(tmux display-message -p -t "$original_active_pane" '#{window_id}' 2>/dev/null) || return 0
  [ "$current_active_pane" = "$pane_id" ] || return 0
  [ "$original_active_window" = "$window_id" ] || return 0
  owner_is_current || return 0
  if [ "$original_zoomed" = 1 ]; then
    run_if_owner "select-pane -Z -t $original_active_pane" || :
  else
    run_if_owner "select-pane -t $original_active_pane" || :
  fi
}
''';
    const String focusRestoreCall = '  restore_active_pane\n';
    final String layoutSnapshot = fitToViewport
        ? r'''
original_layout=$(tmux display-message -p -t "$window_id" '#{window_layout}') || exit $?
case "$original_layout" in ''|*\'*) exit 1 ;; esac
'''
        : '';
    final String layoutRestore = fitToViewport
        ? r'''
restore_window_layout() {
  [ -n "$original_layout" ] || return 0
  owner_is_current || return 0
  members_are_current || return 0
  run_if_owner "select-layout -t $window_id '$original_layout'" || :
}
'''
        : '';
    final String layoutRestoreCall = fitToViewport
        ? '  restore_window_layout\n  owner_is_current || return 0\n'
        : '';

    return <String>[
      'expected_session_id=$session; pane_id=$pane; owner=$owner; extended_keys_owner=$extendedKeysOwner; fit_to_viewport=${fitToViewport ? 1 : 0}; ',
      r'''
window_id=$(tmux display-message -p -t "$pane_id" '#{window_id}') || exit $?
''',
      '${_validateShellId(r'$window_id', prefix: '@')}; ',
      r'''
original_session_window=$(tmux display-message -p -t "$expected_session_id" '#{window_id}') || exit $?
''',
      '${_validateShellId(r'$original_session_window', prefix: '@')}; ',
      r'''
original_active_pane=$(tmux display-message -p -t "$window_id" '#{pane_id}') || exit $?
''',
      '${_validateShellId(r'$original_active_pane', prefix: '%')}; ',
      r'''
original_zoomed=$(tmux display-message -p -t "$window_id" '#{window_zoomed_flag}') || exit $?
case "$original_zoomed" in 0|1) ;; *) exit 1 ;; esac
''',
      r'''
original_dimensions=$(tmux display-message -p -t "$window_id" '#{window_width}x#{window_height}') || exit $?
case "$original_dimensions" in
  *x*) original_width=${original_dimensions%x*}; original_height=${original_dimensions#*x} ;;
  *) exit 1 ;;
esac
case "$original_width" in ''|*[!0-9]*) exit 1 ;; esac
case "$original_height" in ''|*[!0-9]*) exit 1 ;; esac
original_panes=$(tmux list-panes -t "$window_id" -F '#{pane_id}') || exit $?
''',
      finalZoomedSetup,
      layoutSnapshot,
      r'''
original_window_size_is_local=0
original_window_size=$(tmux show-options -wqv -t "$window_id" window-size 2>/dev/null)
if [ -n "$original_window_size" ]; then
  original_window_size_is_local=1
  case "$original_window_size" in latest|largest|smallest|manual) ;; *) exit 1 ;; esac
fi
owner_is_current() {
  current_owner=$(tmux show-options -wqv -t "$window_id" @telemux_focus_owner 2>/dev/null) || return 1
  [ "$current_owner" = "$owner" ]
}
members_are_current() {
  current_panes=$(tmux list-panes -t "$window_id" -F '#{pane_id}' 2>/dev/null) || return 1
  [ "$current_panes" = "$original_panes" ]
}
run_if_owner() {
  action=$1
  tmux if-shell -t "$window_id" -F "#{==:#{@telemux_focus_owner},$owner}" "$action" '' >/dev/null 2>&1
}
clear_owner() {
  run_if_owner "set-option -w -u -t $window_id @telemux_focus_owner" || :
}
extended_keys_owner_is_current() {
  current_extended_keys_owner=$(tmux show-options -sqv @telemux_extended_keys_owner 2>/dev/null) || return 1
  [ "$current_extended_keys_owner" = "$extended_keys_owner" ]
}
claim_extended_keys_lease() {
  tmux if-shell -F "#{==:#{@telemux_extended_keys_owner},}" "set-option -s @telemux_extended_keys_owner $extended_keys_owner; set-option -sF @telemux_extended_keys_previous '#{extended-keys}'; set-option -s extended-keys always" "set-option -s @telemux_extended_keys_owner $extended_keys_owner; set-option -s extended-keys always" >/dev/null 2>&1
}
release_extended_keys_lease() {
  previous_extended_keys=$(tmux show-options -sqv @telemux_extended_keys_previous 2>/dev/null) || return 0
  case "$previous_extended_keys" in off|on|always) ;; *) return 0 ;; esac
  tmux if-shell -F "#{==:#{@telemux_extended_keys_owner},$extended_keys_owner}" "set-option -s extended-keys $previous_extended_keys; set-option -s -u @telemux_extended_keys_owner; set-option -s -u @telemux_extended_keys_previous" '' >/dev/null 2>&1 || :
}
target_matches_snapshot() {
  target_state=$(tmux display-message -p -t "$pane_id" '#{pane_id}|#{session_id}|#{window_id}|#{window_zoomed_flag}' 2>/dev/null) || return 1
  [ "$target_state" = "$pane_id|$expected_session_id|$window_id|$original_zoomed" ] &&
      members_are_current
}
final_target_is_current() {
  target_state=$(tmux display-message -p -t "$pane_id" '#{pane_id}|#{session_id}|#{window_id}|#{window_zoomed_flag}' 2>/dev/null) || return 1
  final_active_pane=$(tmux display-message -p -t "$window_id" '#{pane_id}' 2>/dev/null) || return 1
  [ "$target_state" = "$pane_id|$expected_session_id|$window_id|$final_zoomed" ] &&
      [ "$final_active_pane" = "$pane_id" ] &&
      members_are_current
}
''',
      layoutRestore,
      r'''
restore_window_size() {
  [ "$fit_to_viewport" = 1 ] || return 0
  owner_is_current || return 0
  run_if_owner "resize-window -t $window_id -x $original_width -y $original_height" || :
  owner_is_current || return 0
''',
      layoutRestoreCall,
      r'''
  if [ "$original_window_size_is_local" = 1 ]; then
    run_if_owner "set-option -w -t $window_id window-size $original_window_size" || :
  else
    run_if_owner "set-option -w -u -t $window_id window-size" || :
  fi
}
restore_session_window() {
  current_session_window=$(tmux display-message -p -t "$expected_session_id" '#{window_id}' 2>/dev/null) || return 0
  original_session_window_check=$(tmux display-message -p -t "$expected_session_id:$original_session_window" '#{window_id}' 2>/dev/null) || return 0
  if [ "$current_session_window" = "$window_id" ] &&
     [ "$original_session_window_check" = "$original_session_window" ] &&
     owner_is_current; then
    run_if_owner "select-window -t $expected_session_id:$original_session_window" || :
  fi
}
''',
      focusRestore,
      r'''
restore() {
  [ "$released" -eq 0 ] || return 0
  released=1
  release_extended_keys_lease
  owner_is_current || return 0
  members_are_current || { clear_owner; return 0; }
''',
      focusRestoreCall,
      r'''
  restore_session_window
  restore_window_size
  clear_owner
}
attach_pid=
attach_fds_open=0
close_attach_fds() {
  [ "$attach_fds_open" = 1 ] || return 0
  exec 3<&- 4>&- 5>&-
  attach_fds_open=0
}
prepare_attach_fds() {
  if ! ( : <&0 >&1 2>&2 ); then
    return 1
  fi
  exec 3<&0 4>&1 5>&2
  attach_fds_open=1
}
terminate_child() {
  if [ -n "$attach_pid" ]; then
    kill -TERM "$attach_pid" 2>/dev/null || :
    wait "$attach_pid" 2>/dev/null || :
    attach_pid=
  fi
  close_attach_fds
}
start_attach() {
  prepare_attach_fds || return 1
  tmux attach-session''',
      attachFlags,
      r''' -t "$expected_session_id" <&3 >&4 2>&5 &
  attach_pid=$!
  wait "$attach_pid"
  attach_status=$?
  attach_pid=
  close_attach_fds
  return "$attach_status"
}
handle_signal() {
  signal=$1
  status=$2
  trap - HUP INT TERM
  terminate_child
  restore
  trap - EXIT
  trap - "$signal"
  kill -s "$signal" "$$" 2>/dev/null || exit "$status"
}
released=0
trap 'restore' EXIT
trap 'handle_signal HUP 129' HUP
trap 'handle_signal INT 130' INT
trap 'handle_signal TERM 143' TERM
target_matches_snapshot || exit 1
claim_extended_keys_lease || exit 1
extended_keys_owner_is_current || exit 1
tmux set-option -w -t "$window_id" @telemux_focus_owner "$owner" || exit $?
target_matches_snapshot && owner_is_current || exit 1
if [ "$fit_to_viewport" = 1 ]; then
  run_if_owner "set-option -w -t $window_id window-size latest" || exit $?
  owner_is_current || exit 1
fi
''',
      focusSetup,
      r'''
owner_is_current || exit 1
run_if_owner "select-window -t $pane_id" || exit $?
owner_is_current || exit 1
run_if_owner "select-pane -Z -t $pane_id" || exit $?
if final_target_is_current && owner_is_current; then
  start_attach
  status=$?
  exit "$status"
fi
exit 1
''',
    ].join();
  }

  static String _captureViewportLease({
    required String session,
    required String pane,
    required int cols,
    required int rows,
  }) {
    final String owner = _shellQuote(_newFocusOwner());
    final String readyMarker = _shellQuote(captureViewportLeaseReadyMarker);
    final String failureMarker = _shellQuote(captureViewportLeaseFailureMarker);

    return <String>[
      'expected_session_id=$session; pane_id=$pane; owner=$owner; requested_cols=$cols; requested_rows=$rows; ready_marker=$readyMarker; failure_marker=$failureMarker; ',
      r'''
exec 2>/dev/null
fail() {
  printf '%s\n' "$failure_marker"
  exit 1
}
stty -echo -onlcr || fail
window_id=$(tmux display-message -p -t "$pane_id" '#{window_id}') || fail
''',
      '${_validateShellId(r'$window_id', prefix: '@')}; ',
      r'''
original_session_window=$(tmux display-message -p -t "$expected_session_id" '#{window_id}') || fail
''',
      '${_validateShellId(r'$original_session_window', prefix: '@')}; ',
      r'''
original_active_pane=$(tmux display-message -p -t "$window_id" '#{pane_id}') || fail
''',
      '${_validateShellId(r'$original_active_pane', prefix: '%')}; ',
      r'''
original_zoomed=$(tmux display-message -p -t "$window_id" '#{window_zoomed_flag}') || fail
case "$original_zoomed" in 0|1) ;; *) fail ;; esac
original_dimensions=$(tmux display-message -p -t "$window_id" '#{window_width}x#{window_height}') || fail
case "$original_dimensions" in
  *x*) original_width=${original_dimensions%x*}; original_height=${original_dimensions#*x} ;;
  *) fail ;;
esac
case "$original_width" in ''|*[!0-9]*) fail ;; esac
case "$original_height" in ''|*[!0-9]*) fail ;; esac
original_panes=$(tmux list-panes -t "$window_id" -F '#{pane_id}') || fail
''',
      // tmux cannot zoom a window that holds a single pane, so the steady-state
      // zoom flag the lease verifies must be the one actually achievable at
      // runtime: 1 only when the captured pane list holds more than one pane,
      // 0 otherwise (same derivation as the focused live attach).
      r'''
telemux_nl='
'
case "$original_panes" in
  *"$telemux_nl"*) final_zoomed=1 ;;
  *) final_zoomed=0 ;;
esac
original_layout=$(tmux display-message -p -t "$window_id" '#{window_layout}') || fail
case "$original_layout" in ''|*\'*) fail ;; esac
original_window_size_is_local=0
original_window_size=$(tmux show-options -wqv -t "$window_id" window-size 2>/dev/null)
if [ -n "$original_window_size" ]; then
  original_window_size_is_local=1
  case "$original_window_size" in latest|largest|smallest|manual) ;; *) fail ;; esac
fi
owner_is_current() {
  current_owner=$(tmux show-options -wqv -t "$window_id" @telemux_focus_owner 2>/dev/null) || return 1
  [ "$current_owner" = "$owner" ]
}
members_are_current() {
  current_panes=$(tmux list-panes -t "$window_id" -F '#{pane_id}' 2>/dev/null) || return 1
  [ "$current_panes" = "$original_panes" ]
}
run_if_owner() {
  action=$1
  tmux if-shell -t "$window_id" -F "#{==:#{@telemux_focus_owner},$owner}" "$action" '' >/dev/null 2>&1
}
clear_owner() {
  run_if_owner "set-option -w -u -t $window_id @telemux_focus_owner" || :
}
target_matches_snapshot() {
  target_state=$(tmux display-message -p -t "$pane_id" '#{pane_id}|#{session_id}|#{window_id}|#{window_zoomed_flag}' 2>/dev/null) || return 1
  [ "$target_state" = "$pane_id|$expected_session_id|$window_id|$original_zoomed" ] && members_are_current
}
target_is_current() {
  target_state=$(tmux display-message -p -t "$pane_id" '#{pane_id}|#{session_id}|#{window_id}|#{window_zoomed_flag}' 2>/dev/null) || return 1
  current_active_pane=$(tmux display-message -p -t "$window_id" '#{pane_id}' 2>/dev/null) || return 1
  [ "$target_state" = "$pane_id|$expected_session_id|$window_id|$final_zoomed" ] &&
      [ "$current_active_pane" = "$pane_id" ] && members_are_current
}
claim_owner() {
  tmux if-shell -t "$window_id" -F "#{==:#{@telemux_focus_owner},}" "set-option -w -t $window_id @telemux_focus_owner $owner" "false" >/dev/null 2>&1
}
grid_is_valid() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  case "$2" in ''|*[!0-9]*) return 1 ;; esac
  [ "$1" -ge 1 ] && [ "$1" -le 500 ] && [ "$2" -ge 1 ] && [ "$2" -le 500 ]
}
restore_active_pane() {
  window_state=$(tmux display-message -p -t "$window_id" '#{window_zoomed_flag}|#{pane_id}' 2>/dev/null) || return 0
  original_active_window=$(tmux display-message -p -t "$original_active_pane" '#{window_id}' 2>/dev/null) || return 0
  [ "$original_active_window" = "$window_id" ] || return 0
  if [ "$original_zoomed" = 0 ]; then
    if [ "$window_state" = "1|$pane_id" ] && owner_is_current; then
      run_if_owner "resize-pane -Z -t $pane_id" || :
    fi
    window_state=$(tmux display-message -p -t "$window_id" '#{window_zoomed_flag}|#{pane_id}' 2>/dev/null) || return 0
    [ "$window_state" = "0|$pane_id" ] || return 0
    owner_is_current || return 0
    run_if_owner "select-pane -t $original_active_pane" || :
    return 0
  fi
  if [ "$window_state" = "1|$pane_id" ] && owner_is_current; then
    run_if_owner "select-pane -Z -t $original_active_pane" || :
  fi
}
restore_window_layout() {
  owner_is_current || return 0
  members_are_current || return 0
  run_if_owner "select-layout -t $window_id '$original_layout'" || :
}
restore_window_size() {
  owner_is_current || return 0
  run_if_owner "resize-window -t $window_id -x $original_width -y $original_height" || :
  owner_is_current || return 0
  restore_window_layout
  owner_is_current || return 0
  if [ "$original_window_size_is_local" = 1 ]; then
    run_if_owner "set-option -w -t $window_id window-size $original_window_size" || :
  else
    run_if_owner "set-option -w -u -t $window_id window-size" || :
  fi
}
restore_session_window() {
  current_session_window=$(tmux display-message -p -t "$expected_session_id" '#{window_id}' 2>/dev/null) || return 0
  original_session_window_check=$(tmux display-message -p -t "$expected_session_id:$original_session_window" '#{window_id}' 2>/dev/null) || return 0
  if [ "$current_session_window" = "$window_id" ] &&
     [ "$original_session_window_check" = "$original_session_window" ] &&
     owner_is_current; then
    run_if_owner "select-window -t $expected_session_id:$original_session_window" || :
  fi
}
restore() {
  [ "$released" -eq 0 ] || return 0
  released=1
  owner_is_current || return 0
  members_are_current || { clear_owner; return 0; }
  restore_active_pane
  restore_session_window
  restore_window_size
  clear_owner
}
handle_signal() {
  signal=$1
  status=$2
  trap - HUP INT TERM
  restore
  trap - EXIT
  trap - "$signal"
  kill -s "$signal" "$$" 2>/dev/null || exit "$status"
}
released=0
trap 'restore' EXIT
trap 'handle_signal HUP 129' HUP
trap 'handle_signal INT 130' INT
trap 'handle_signal TERM 143' TERM
target_matches_snapshot || fail
claim_owner || fail
target_matches_snapshot && owner_is_current || fail
run_if_owner "select-window -t $pane_id" || fail
owner_is_current || fail
run_if_owner "select-pane -Z -t $pane_id" || fail
owner_is_current || fail
if [ "$original_zoomed" = 0 ]; then
  run_if_owner "resize-pane -Z -t $pane_id" || fail
  owner_is_current || fail
fi
target_is_current || fail
run_if_owner "set-option -w -t $window_id window-size latest" || fail
owner_is_current || fail
apply_grid() {
  grid_is_valid "$1" "$2" || return 1
  owner_is_current || return 1
  target_is_current || return 1
  run_if_owner "resize-window -t $window_id -x $1 -y $2" || return 1
  owner_is_current && target_is_current
}
apply_grid "$requested_cols" "$requested_rows" || fail
printf '%s\n' "$ready_marker"
while IFS=' ' read -r grid_cols grid_rows extra; do
  [ -z "$extra" ] || continue
  grid_is_valid "$grid_cols" "$grid_rows" || continue
  apply_grid "$grid_cols" "$grid_rows" || exit 1
done
''',
    ].join();
  }

  static String _validateShellId(String variable, {required String prefix}) {
    return 'case "$variable" in $prefix*[!0-9]*|$prefix) exit 1 ;; '
        '$prefix*) ;; *) exit 1 ;; esac';
  }

  static String _newFocusOwner() {
    final List<int> bytes = List<int>.generate(
      16,
      (int index) => _secureRandom.nextInt(256),
      growable: false,
    );

    return bytes
        .map((int byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  static String capturePane(
    String paneId, {
    bool escapeSequences = true,
    int visibleLineCount = 0,
    int lineLimit = panePreviewLineLimit,
  }) {
    final List<String> parts = <String>[
      'tmux',
      'capture-pane',
      '-p',
      '-t',
      _shellQuote(paneId),
      '-S',
      _captureStartLine(visibleLineCount, lineLimit),
      '-E',
      '-',
    ];

    if (escapeSequences) {
      parts.add('-e');
    }

    return parts.join(' ');
  }

  static String _captureStartLine(int visibleLineCount, int lineLimit) {
    final int boundedVisibleLineCount =
        visibleLineCount < 0 ? 0 : visibleLineCount;
    final int boundedLineLimit = lineLimit < 0 ? 0 : lineLimit;
    final int historyLineCount = boundedLineLimit - boundedVisibleLineCount;
    if (historyLineCount <= 0) {
      return '0';
    }

    return '-$historyLineCount';
  }

  static String sendKeys(
    String paneId,
    String keys, {
    bool literal = false,
  }) {
    final List<String> parts = <String>[
      'tmux',
      'send-keys',
      '-t',
      _shellQuote(paneId),
    ];

    if (literal) {
      parts.add('-l');
    }

    parts.add(_shellQuote(_escapeTrailingTmuxSeparator(keys)));
    return parts.join(' ');
  }

  static String sendEnter(String paneId) {
    return 'tmux send-keys -t ${_shellQuote(paneId)} Enter';
  }

  static TmuxPasteRequest buildPasteRequest(
    String target,
    String text, {
    bool bracketedPaste = true,
  }) {
    final String bufferName = _bufferName();
    final String pasteFlags = bracketedPaste ? '-d -p' : '-d';
    // `paste-buffer -d` deletes the buffer only when the paste succeeds; a
    // failed paste (dead pane, torn-down SSH channel) would leave the secret
    // readable via `tmux list-buffers`. The trap deletes it unconditionally
    // on exit and on teardown signals. On the success path the buffer is
    // already gone, so the "unknown buffer" complaint is suppressed without
    // masking the command's exit status.
    final String command = 'buffer=${_shellQuote(bufferName)}; '
        'trap \'tmux delete-buffer -b "\$buffer" 2>/dev/null || :\''
        ' EXIT HUP INT TERM; '
        'tmux load-buffer -b "\$buffer" -'
        ' && tmux paste-buffer $pasteFlags -b "\$buffer"'
        ' -t ${_shellQuote(target)}';

    return TmuxPasteRequest(
      command: command,
      stdinBytes: utf8.encode(text),
      bufferName: bufferName,
      target: target,
      bracketedPaste: bracketedPaste,
    );
  }

  static String _bufferName() {
    _bufferCounter += 1;
    final int timestamp = DateTime.now().microsecondsSinceEpoch;

    return '$_bufferPrefix$timestamp-$_bufferCounter';
  }

  static void _requireTmuxId(String value, {required String prefix}) {
    final bool valid = value.length > 1 &&
        value.startsWith(prefix) &&
        value.codeUnits.skip(1).every(
              (int codeUnit) => codeUnit >= 48 && codeUnit <= 57,
            );
    if (!valid) {
      throw ArgumentError.value(value, 'value', 'Invalid tmux id');
    }
  }

  static void _requireViewportGrid(int cols, int rows) {
    if (!isViewportGridValid(cols, rows)) {
      throw ArgumentError.value(
        '$cols x $rows',
        'viewport',
        'Invalid viewport grid',
      );
    }
  }

  // tmux re-parses its own argv after the shell: an argument whose last
  // character is `;` is treated as a command separator and the `;` is lost
  // unless a backslash precedes it. Interior semicolons are fine with shell
  // quotes alone, so only the last character is escaped, and only when it is
  // `;` (tmux(1), COMMAND PARSING). Must run BEFORE _shellQuote: inside the
  // single quotes it adds, the backslash reaches tmux untouched.
  static String _escapeTrailingTmuxSeparator(String value) {
    if (!value.endsWith(';')) {
      return value;
    }

    return '${value.substring(0, value.length - 1)}\\;';
  }

  static String _shellQuote(String value) {
    if (value.isEmpty) {
      return "''";
    }

    return "'${value.replaceAll("'", "'\"'\"'")}'";
  }
}
