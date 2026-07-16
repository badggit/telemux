import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/services/tmux/tmux_commands.dart';

void main() {
  group('TmuxCommands', () {
    test('uses the expected delimiter in list commands', () {
      // A TAB is safe only because no requested field can carry one; the old
      // '|||' could be forged by any session or window name.
      expect(TmuxCommands.listAllPanes(), contains('\t'));
      expect(TmuxCommands.listAllPanes(), isNot(contains('|||')));
    });

    test('requests exactly the twelve allowed workspace fields in order', () {
      expect(_workspaceFormatFields(), <String>[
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
      ]);
    });

    test('never requests a field whose value can carry a raw newline', () {
      // A field that is not requested cannot be sent, so dropping the two
      // newline carriers closes row forgery on every tmux version.
      expect(_workspaceFormatFields(), isNot(contains('#{pane_current_path}')));
      expect(
        _workspaceFormatFields(),
        isNot(contains('#{pane_current_command}')),
      );
    });

    test('never requests the dropped fields nothing downstream reads', () {
      final List<String> fields = _workspaceFormatFields();

      expect(fields, isNot(contains('#{pane_title}')));
      expect(fields, isNot(contains('#{cursor_x}')));
      expect(fields, isNot(contains('#{cursor_y}')));
      expect(fields, isNot(contains('#{pane_left}')));
      expect(fields, isNot(contains('#{pane_top}')));
      expect(fields, isNot(contains('#{window_flags}')));
    });

    test('escapes single quotes in shell arguments', () {
      final String command = TmuxCommands.selectPane("work'space");

      expect(command, contains("'work'\"'\"'space'"));
    });

    test('sends literal keys with -l', () {
      final String command = TmuxCommands.sendKeys(
        '%1',
        "echo 'safe'",
        literal: true,
      );

      expect(command, contains('send-keys'));
      expect(command, contains(' -l '));
      expect(command, contains("'echo '\"'\"'safe'\"'\"''"));
    });

    test('sends enter as a tmux key name', () {
      expect(TmuxCommands.sendEnter('%1'), "tmux send-keys -t '%1' Enter");
    });

    test('escapes a trailing semicolon so tmux keeps it in the argv', () {
      final String command = TmuxCommands.sendKeys('%1', 'abc;');

      expect(command, r"tmux send-keys -t '%1' 'abc\;'");
    });

    test('leaves an interior semicolon untouched', () {
      final String command = TmuxCommands.sendKeys('%1', 'a;b');

      expect(command, "tmux send-keys -t '%1' 'a;b'");
    });

    test('escapes a lone semicolon argument', () {
      final String command = TmuxCommands.sendKeys('%1', ';');

      expect(command, r"tmux send-keys -t '%1' '\;'");
    });

    test('keeps the trailing escape reversible for already-escaped input', () {
      // Payload `x\;` becomes argv `x\\;`, which tmux hands back as `x\;`.
      final String command = TmuxCommands.sendKeys('%1', r'x\;');

      expect(command, r"tmux send-keys -t '%1' 'x\\;'");
    });

    test('does not change keys without a trailing semicolon', () {
      expect(TmuxCommands.sendKeys('%1', 'abc'), "tmux send-keys -t '%1' 'abc'");
      expect(TmuxCommands.sendKeys('%1', ''), "tmux send-keys -t '%1' ''");
    });

    test('escapes the trailing semicolon in literal mode too', () {
      final String command = TmuxCommands.sendKeys('%1', 'abc;', literal: true);

      expect(command, r"tmux send-keys -t '%1' -l 'abc\;'");
    });

    test('applies the tmux escape before shell quoting', () {
      // With the order swapped the helper would see the closing quote as the
      // last character and silently skip the escape, leaving `abc;'` in the
      // command.
      final String command = TmuxCommands.sendKeys('%1', 'abc;');

      expect(command, isNot(contains("abc;'")));
    });

    test('builds a fail-fast fitted full-layout attach with stable tmux ids',
        () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
      );

      expect(command, contains("expected_session_id='\$0'"));
      expect(
        command,
        contains(r'window_id=$(tmux display-message -p -t "$pane_id"'),
      );
      expect(
        command,
        contains(
            r'#{pane_id}|#{session_id}|#{window_id}|#{window_zoomed_flag}'),
      );
      expect(command, contains('fit_to_viewport=1'));
      expect(command, contains('original_session_window='));
      expect(command, contains('original_active_pane='));
      expect(command, contains('original_dimensions='));
      expect(command, contains('original_panes='));
      expect(command, contains('original_window_size_is_local=0'));
      expect(command, contains('restore_active_pane()'));
      expect(command, contains('@telemux_focus_owner'));
      expect(
        command,
        contains(r'set-option -w -t $window_id window-size latest'),
      );
      expect(command, contains(r'select-window -t'));
      expect(command, contains(r'select-pane -Z -t'));
      expect(
          command,
          contains(
              r'tmux attach-session -t "$expected_session_id" <&3 >&4 2>&5 &'));
      expect(command, contains('attach_pid=\$!'));
      expect(command, contains(r'wait "$attach_pid"'));
      expect(command, contains('final_target_is_current()'));
      expect(command,
          contains('if final_target_is_current && owner_is_current; then'));
      expect(command, isNot(contains('resize-pane -Z')));
      expect(command, isNot(contains('attach-session -f ignore-size')));
      expect(command, isNot(contains('exec tmux attach-session')));
      expect(command, isNot(contains('wait-for')));
      expect(command, isNot(contains('active-pane')));
      expect(command, contains('select-layout'));
    });

    test('focused attach orders owner claim, traps, zoom, and restoration', () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
        focus: true,
      );
      final int snapshotIndex = command.indexOf('original_session_window=');
      final int trapIndex = command.indexOf("trap 'restore' EXIT");
      final int identityIndex = command.indexOf('target_matches_snapshot ||');
      final int ownerIndex = command.indexOf(
        r'tmux set-option -w -t "$window_id" @telemux_focus_owner',
      );
      final int zoomIndex = command.indexOf('resize-pane -Z -t', ownerIndex);
      final int finalIdentityIndex = command.lastIndexOf(
        'if final_target_is_current && owner_is_current; then',
      );
      final int attachIndex = command.indexOf(
        'start_attach',
        finalIdentityIndex,
      );
      final int restoreIndex = command.indexOf('restore() {');

      expect(snapshotIndex, greaterThan(0));
      expect(trapIndex, greaterThan(snapshotIndex));
      expect(identityIndex, greaterThan(trapIndex));
      expect(ownerIndex, greaterThan(identityIndex));
      expect(zoomIndex, greaterThan(ownerIndex));
      expect(finalIdentityIndex, greaterThan(zoomIndex));
      expect(attachIndex, greaterThan(finalIdentityIndex));
      expect(restoreIndex, greaterThan(0));
      expect(command, isNot(contains('exec tmux')));
      expect(command, isNot(contains('window_visible_layout')));
    });

    test(
        'focused attach gives the final identity success branch sole attach ownership',
        () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
        focus: true,
      );
      final int finalIdentityIndex = command.lastIndexOf(
        'if final_target_is_current && owner_is_current; then',
      );
      final int attachIndex = command.indexOf(
        'start_attach',
        finalIdentityIndex,
      );

      expect(finalIdentityIndex, greaterThan(0));
      expect(attachIndex, greaterThan(finalIdentityIndex));
      expect(command.substring(0, finalIdentityIndex),
          isNot(contains('start_attach\n')));
      expect(_countOccurrences(command, 'attach-session'), 1);
      expect(command, contains('final_target_is_current()'));
      expect(
        command,
        contains('if final_target_is_current && owner_is_current; then'),
      );
      expect(
        command,
        contains(r'"$pane_id|$expected_session_id|$window_id|$final_zoomed"'),
      );
    });

    test(
        'full-layout attach gives the final success branch sole attach ownership',
        () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
      );
      final int finalIdentityIndex = command.indexOf(
        'if final_target_is_current && owner_is_current; then',
      );
      final int attachIndex = command.indexOf(
        'start_attach',
        finalIdentityIndex,
      );

      expect(finalIdentityIndex, greaterThan(0));
      expect(attachIndex, greaterThan(finalIdentityIndex));
      expect(
        command.substring(0, finalIdentityIndex),
        isNot(contains('start_attach\n')),
      );
      expect(_countOccurrences(command, 'attach-session'), 1);
    });

    test('focusless attach assigns final_zoomed after reading original_zoomed',
        () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
      );
      final int snapshotIndex = command.indexOf(
        r'original_zoomed=$(tmux display-message',
      );
      final int assignmentIndex = command.indexOf('final_zoomed=');

      expect(snapshotIndex, greaterThan(0));
      expect(assignmentIndex, greaterThan(snapshotIndex));
      expect(command, contains(r'final_zoomed=$original_zoomed'));
    });

    test('focusless attach assigns final_zoomed after original_zoomed passes '
        'validation', () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
      );
      final int validationIndex = command.indexOf(
        r'case "$original_zoomed" in 0|1)',
      );
      final int assignmentIndex = command.indexOf('final_zoomed=');

      expect(validationIndex, greaterThan(0));
      expect(assignmentIndex, greaterThan(validationIndex));
    });

    test('focused attach derives final_zoomed from the live pane count', () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
        focus: true,
      );
      final int panesIndex = command.indexOf('original_panes=');
      final int caseIndex = command.indexOf(r'case "$original_panes" in');

      // tmux cannot zoom a single-pane window, so a focused attach must expect
      // final_zoomed=1 only when the window holds more than one pane and 0
      // otherwise; the branch keys on the captured pane list, so it has to come
      // after that list is read.
      expect(panesIndex, greaterThan(0));
      expect(caseIndex, greaterThan(panesIndex));
      expect(command, contains('final_zoomed=1'));
      expect(command, contains('final_zoomed=0'));
    });

    test('focusless attach assigns final_zoomed exactly once', () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
      );

      expect(_countOccurrences(command, 'final_zoomed='), 1);
      expect(command, contains(r'final_zoomed=$original_zoomed'));
    });

    test('live attach reads final_zoomed in the unchanged final comparison',
        () {
      for (final bool focus in <bool>[false, true]) {
        final String command = TmuxCommands.attachPane(
          sessionId: r'$0',
          paneId: '%3',
          focus: focus,
        );

        expect(
          command,
          contains(r'[ "$target_state" = '
              r'"$pane_id|$expected_session_id|$window_id|$final_zoomed" ]'),
          reason: 'focus: $focus',
        );
      }
    });

    test('full-layout attach claims ownership but never creates a zoom', () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
      );

      expect(command, contains('@telemux_focus_owner'));
      expect(command, contains('owner_is_current'));
      expect(
        command,
        contains(r'set-option -w -t $window_id window-size latest'),
      );
      expect(command, contains("trap 'restore' EXIT"));
      expect(command, isNot(contains('resize-pane -Z')));
      expect(command, contains('select-layout'));
    });

    test('non-fitted live attach keeps tmux geometry untouched', () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
        fitToViewport: false,
      );

      expect(command, contains('fit_to_viewport=0'));
      expect(command, contains('tmux attach-session -f ignore-size -t'));
      expect(command, contains(r'[ "$fit_to_viewport" = 1 ] || return 0'));
      expect(command, isNot(contains('resize-pane -Z')));
      expect(
        command,
        isNot(contains(
            r'''original_layout=$(tmux display-message -p -t "$window_id"''')),
      );
      expect(command, isNot(contains('select-layout -t')));
    });

    test(
      'live attach leases server extended keys before fitted and non-fitted attach',
      () {
        final List<String> commands = <String>[
          TmuxCommands.attachPane(sessionId: r'$0', paneId: '%3'),
          TmuxCommands.attachPane(
            sessionId: r'$0',
            paneId: '%3',
            fitToViewport: false,
          ),
        ];

        for (final String command in commands) {
          final int leaseClaimIndex = command.indexOf(
            'claim_extended_keys_lease || exit 1',
          );
          final int ownerCheckIndex = command.indexOf(
            'extended_keys_owner_is_current || exit 1',
            leaseClaimIndex,
          );
          final int attachIndex = command.indexOf(
            'start_attach',
            command.lastIndexOf(
              'if final_target_is_current && owner_is_current; then',
            ),
          );

          expect(command, contains('@telemux_extended_keys_owner'));
          expect(command, contains('@telemux_extended_keys_previous'));
          expect(command, contains('set-option -s extended-keys always'));
          expect(
            command.substring(0, leaseClaimIndex),
            isNot(contains('show-options -sv extended-keys')),
          );
          expect(ownerCheckIndex, greaterThan(leaseClaimIndex));
          expect(attachIndex, greaterThan(ownerCheckIndex));
          expect(command, contains('target_matches_snapshot || exit 1'));
          expect(command, contains('final_target_is_current()'));
        }
      },
    );

    test(
      'live extended-key acquisition atomically retains the first snapshot',
      () {
        final String command = TmuxCommands.attachPane(
          sessionId: r'$0',
          paneId: '%3',
        );
        final int acquisitionStart =
            command.indexOf('claim_extended_keys_lease() {');
        final int acquisitionEnd = command.indexOf(
          '}\nrelease_extended_keys_lease()',
          acquisitionStart,
        );
        final String acquisition = command.substring(
          acquisitionStart,
          acquisitionEnd,
        );

        expect(acquisitionStart, greaterThan(0));
        expect(acquisitionEnd, greaterThan(acquisitionStart));
        expect(_countOccurrences(acquisition, 'tmux if-shell -F'), 1);
        expect(
          acquisition,
          contains(
            r'''"set-option -s @telemux_extended_keys_owner $extended_keys_owner; set-option -sF @telemux_extended_keys_previous '#{extended-keys}'; set-option -s extended-keys always"''',
          ),
        );
        expect(
          acquisition,
          contains(
            r'''"set-option -s @telemux_extended_keys_owner $extended_keys_owner; set-option -s extended-keys always"''',
          ),
        );
        expect(
          _countOccurrences(
            acquisition,
            '@telemux_extended_keys_previous',
          ),
          1,
        );
      },
    );

    test(
      'live extended-key lease preserves the first snapshot across a real tmux handoff',
      () async {
        final Directory tmuxTempDirectory = await Directory.systemTemp
            .createTemp('telemux-lease-');
        final String socketName = _isolatedTmuxSocketName();
        bool serverStarted = false;
        addTearDown(() async {
          try {
            if (serverStarted) {
              final ProcessResult cleanup = await _runIsolatedTmux(
                tmuxTempDirectory,
                socketName,
                <String>['kill-server'],
              );
              _expectProcessSucceeded(cleanup);
            }
          } finally {
            try {
              await _removeIsolatedTmuxSocketArtifacts(tmuxTempDirectory);
              expect(
                await _isolatedTmuxSocketArtifacts(tmuxTempDirectory),
                isEmpty,
                reason: 'The isolated tmux server left a Unix socket artifact.',
              );
            } finally {
              await tmuxTempDirectory.delete(recursive: true);
              expect(
                await tmuxTempDirectory.exists(),
                isFalse,
                reason: 'The private tmux socket directory was not removed.',
              );
            }
          }
        });

        final ProcessResult start = await _runIsolatedTmux(
          tmuxTempDirectory,
          socketName,
          <String>['new-session', '-d', '-s', 'telemux-lease-test'],
        );
        _expectProcessSucceeded(start);
        serverStarted = true;
        expect(
          (await _isolatedTmuxSocketArtifacts(
            tmuxTempDirectory,
          )).single.path.endsWith('${Platform.pathSeparator}$socketName'),
          isTrue,
        );

        final ProcessResult initialize = await _runIsolatedTmux(
          tmuxTempDirectory,
          socketName,
          <String>['set-option', '-s', 'extended-keys', 'on'],
        );
        _expectProcessSucceeded(initialize);

        final String first = TmuxCommands.attachPane(
          sessionId: r'$0',
          paneId: '%0',
        );
        final String second = TmuxCommands.attachPane(
          sessionId: r'$0',
          paneId: '%0',
        );
        final String firstOwner = _extractExtendedKeysOwner(first);
        final String secondOwner = _extractExtendedKeysOwner(second);

        expect(firstOwner, isNot(secondOwner));

        _expectProcessSucceeded(
          await _runExtendedKeysLeaseProtocol(
            tmuxTempDirectory: tmuxTempDirectory,
            socketName: socketName,
            owner: firstOwner,
            protocol: _extractExtendedKeysLeaseProtocol(first),
            invocations: const <String>[
              'claim_extended_keys_lease',
              'extended_keys_owner_is_current',
            ],
          ),
        );
        expect(
          await _readIsolatedServerOption(
            tmuxTempDirectory,
            socketName,
            'extended-keys',
          ),
          'always',
        );
        expect(
          await _readIsolatedServerOption(
            tmuxTempDirectory,
            socketName,
            '@telemux_extended_keys_owner',
          ),
          firstOwner,
        );
        expect(
          await _readIsolatedServerOption(
            tmuxTempDirectory,
            socketName,
            '@telemux_extended_keys_previous',
          ),
          'on',
        );

        _expectProcessSucceeded(
          await _runExtendedKeysLeaseProtocol(
            tmuxTempDirectory: tmuxTempDirectory,
            socketName: socketName,
            owner: secondOwner,
            protocol: _extractExtendedKeysLeaseProtocol(second),
            invocations: const <String>[
              'claim_extended_keys_lease',
              'extended_keys_owner_is_current',
            ],
          ),
        );
        expect(
          await _readIsolatedServerOption(
            tmuxTempDirectory,
            socketName,
            'extended-keys',
          ),
          'always',
        );
        expect(
          await _readIsolatedServerOption(
            tmuxTempDirectory,
            socketName,
            '@telemux_extended_keys_owner',
          ),
          secondOwner,
        );
        expect(
          await _readIsolatedServerOption(
            tmuxTempDirectory,
            socketName,
            '@telemux_extended_keys_previous',
          ),
          'on',
        );

        _expectProcessSucceeded(
          await _runExtendedKeysLeaseProtocol(
            tmuxTempDirectory: tmuxTempDirectory,
            socketName: socketName,
            owner: firstOwner,
            protocol: _extractExtendedKeysLeaseProtocol(first),
            invocations: const <String>['release_extended_keys_lease'],
          ),
        );
        expect(
          await _readIsolatedServerOption(
            tmuxTempDirectory,
            socketName,
            'extended-keys',
          ),
          'always',
        );
        expect(
          await _readIsolatedServerOption(
            tmuxTempDirectory,
            socketName,
            '@telemux_extended_keys_owner',
          ),
          secondOwner,
        );
        expect(
          await _readIsolatedServerOption(
            tmuxTempDirectory,
            socketName,
            '@telemux_extended_keys_previous',
          ),
          'on',
        );

        _expectProcessSucceeded(
          await _runExtendedKeysLeaseProtocol(
            tmuxTempDirectory: tmuxTempDirectory,
            socketName: socketName,
            owner: secondOwner,
            protocol: _extractExtendedKeysLeaseProtocol(second),
            invocations: const <String>['release_extended_keys_lease'],
          ),
        );
        expect(
          await _readIsolatedServerOption(
            tmuxTempDirectory,
            socketName,
            'extended-keys',
          ),
          'on',
        );
        expect(
          await _readIsolatedServerOption(
            tmuxTempDirectory,
            socketName,
            '@telemux_extended_keys_owner',
          ),
          isEmpty,
        );
        expect(
          await _readIsolatedServerOption(
            tmuxTempDirectory,
            socketName,
            '@telemux_extended_keys_previous',
          ),
          isEmpty,
        );
      },
    );

    test(
      'live extended-key lease retires stale cleanup with one server transaction',
      () {
        final String first = TmuxCommands.attachPane(
          sessionId: r'$0',
          paneId: '%3',
        );
        final String second = TmuxCommands.attachPane(
          sessionId: r'$0',
          paneId: '%3',
        );
        final RegExp ownerPattern =
            RegExp(r"extended_keys_owner='([0-9a-f]{32})'");
        final String firstOwner = ownerPattern.firstMatch(first)!.group(1)!;
        final String secondOwner = ownerPattern.firstMatch(second)!.group(1)!;
        final int releaseStart = first.indexOf('release_extended_keys_lease() {');
        final int releaseEnd = first.indexOf('}\nrestore_window_size()', releaseStart);
        final String release = first.substring(releaseStart, releaseEnd);

        expect(firstOwner, isNot(secondOwner));
        expect(first, contains('claim_extended_keys_lease()'));
        expect(
          first,
          contains(
            r'#{==:#{@telemux_extended_keys_owner},$extended_keys_owner}',
          ),
        );
        expect(
          release,
          contains(r'set-option -s extended-keys $previous_extended_keys'),
        );
        expect(
          release,
          contains(
            r'''"set-option -s extended-keys $previous_extended_keys; set-option -s -u @telemux_extended_keys_owner; set-option -s -u @telemux_extended_keys_previous"''',
          ),
        );
        expect(
          release,
          contains(r'set-option -s -u @telemux_extended_keys_owner'),
        );
        expect(
          release,
          contains(r'set-option -s -u @telemux_extended_keys_previous'),
        );
        expect(
          _countOccurrences(release, 'tmux if-shell -F'),
          1,
        );
        expect(release, isNot(contains('extended_keys_owner_is_current ||')));
      },
    );

    test(
      'live lease releases before guarded window cleanup on all exit paths',
      () {
        final String command = TmuxCommands.attachPane(
          sessionId: r'$0',
          paneId: '%3',
          focus: true,
        );
        final int restoreStart = command.indexOf('restore() {');
        final int releaseIndex = command.indexOf(
          'release_extended_keys_lease',
          restoreStart,
        );
        final int ownerGuardIndex = command.indexOf(
          'owner_is_current || return 0',
          restoreStart,
        );
        final int membersGuardIndex = command.indexOf(
          'members_are_current || { clear_owner; return 0; }',
          restoreStart,
        );
        final int signalStart = command.indexOf('handle_signal() {');
        final int terminateIndex = command.indexOf('terminate_child', signalStart);
        final int signalRestoreIndex = command.indexOf('restore', terminateIndex);
        final int finalBranch = command.lastIndexOf(
          'if final_target_is_current && owner_is_current; then',
        );

        expect(releaseIndex, greaterThan(restoreStart));
        expect(releaseIndex, lessThan(ownerGuardIndex));
        expect(releaseIndex, lessThan(membersGuardIndex));
        expect(command, contains("trap 'handle_signal HUP 129' HUP"));
        expect(command, contains("trap 'handle_signal TERM 143' TERM"));
        expect(terminateIndex, greaterThan(signalStart));
        expect(signalRestoreIndex, greaterThan(terminateIndex));
        expect(command, contains('claim_extended_keys_lease || exit 1'));
        expect(command, contains('extended_keys_owner_is_current || exit 1'));
        expect(
          command.substring(0, finalBranch),
          isNot(contains('start_attach\n')),
        );
        expect(
          () => TmuxCommands.attachPane(sessionId: 'main', paneId: '%3'),
          throwsArgumentError,
        );
      },
    );

    test('live attach keeps its background child on the original SSH stdio',
        () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
      );
      final int startAttach = command.indexOf('start_attach() {');
      final int signalHandler = command.indexOf('handle_signal()', startAttach);
      final String attachFunction = command.substring(
        startAttach,
        signalHandler,
      );

      expect(startAttach, greaterThan(0));
      expect(signalHandler, greaterThan(startAttach));
      expect(
        attachFunction,
        contains('prepare_attach_fds || return 1'),
      );
      expect(
        attachFunction,
        contains(
          r'tmux attach-session -t "$expected_session_id" <&3 >&4 2>&5 &',
        ),
      );
      expect(attachFunction, contains(r'attach_pid=$!'));
      expect(attachFunction, contains(r'wait "$attach_pid"'));
      expect(attachFunction, contains('close_attach_fds'));
      expect(command, contains('if ! ( : <&0 >&1 2>&2 ); then'));
      expect(command, contains('exec 3<&0 4>&1 5>&2'));
      expect(command, contains('attach_fds_open=1'));
      expect(command, contains('exec 3<&- 4>&- 5>&-'));
      expect(command, contains('close_attach_fds\n}\nstart_attach()'));
      expect(command, contains('terminate_child\n  restore'));
      expect(command, isNot(contains('/dev/tty')));
    });

    test('fitted attach distinguishes inherited window-size from a local value',
        () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
      );

      expect(
        command,
        contains(
          r'original_window_size=$(tmux show-options -wqv -t "$window_id" window-size 2>/dev/null)',
        ),
      );
      expect(command, contains(r'if [ -n "$original_window_size" ]; then'));
      expect(
        command,
        isNot(
          contains(
            r'if tmux show-options -wq -t "$window_id" window-size '
            r'>/dev/null 2>&1; then',
          ),
        ),
      );
      expect(command, contains('original_window_size_is_local=1'));
      expect(
        command,
        contains(
            r'set-option -w -t $window_id window-size $original_window_size'),
      );
      expect(
        command,
        contains(r'set-option -w -u -t $window_id window-size'),
      );
      expect(
        command,
        contains(
            r'resize-window -t $window_id -x $original_width -y $original_height'),
      );
      expect(
        command,
        contains(
          r'''original_layout=$(tmux display-message -p -t "$window_id" '#{window_layout}') || exit $?''',
        ),
      );
      expect(
        command,
        contains(r'''case "$original_layout" in ''|*\'*) exit 1 ;; esac'''),
      );
    });

    test(
        'fitted cleanup restores exact layout after geometry before size policy',
        () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
      );
      final int restoreStart = command.indexOf('restore_window_size()');
      final int resizeIndex = command.indexOf('resize-window -t', restoreStart);
      final int layoutIndex =
          command.indexOf('restore_window_layout', resizeIndex);
      final int localPolicyIndex = command.indexOf(
        r'set-option -w -t $window_id window-size $original_window_size',
        restoreStart,
      );
      final int inheritedPolicyIndex = command.indexOf(
        r'set-option -w -u -t $window_id window-size',
        restoreStart,
      );

      expect(resizeIndex, greaterThan(restoreStart));
      expect(layoutIndex, greaterThan(resizeIndex));
      expect(localPolicyIndex, greaterThan(resizeIndex));
      expect(inheritedPolicyIndex, greaterThan(resizeIndex));
      expect(layoutIndex, lessThan(localPolicyIndex));
      expect(layoutIndex, lessThan(inheritedPolicyIndex));
    });

    test(
        'fitted Full and Focused cleanup replay layout only with safe ownership',
        () {
      final String full = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
      );
      final String focused = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
        focus: true,
      );
      final int snapshotIndex = full.indexOf(r'original_layout=$(tmux');
      final int ownerIndex = full.indexOf(
        r'tmux set-option -w -t "$window_id" @telemux_focus_owner',
      );
      final int layoutStart = full.indexOf('restore_window_layout() {');
      final int layoutEnd = full.indexOf('restore_window_size()', layoutStart);
      final String layoutRestore = full.substring(layoutStart, layoutEnd);

      expect(full, contains('original_layout='));
      expect(focused, contains('original_layout='));
      expect(snapshotIndex, greaterThan(0));
      expect(snapshotIndex, lessThan(ownerIndex));
      expect(layoutStart, greaterThan(0));
      expect(layoutEnd, greaterThan(layoutStart));
      expect(layoutRestore, contains('owner_is_current || return 0'));
      expect(layoutRestore, contains('members_are_current || return 0'));
      expect(
        layoutRestore,
        contains(
            r'''run_if_owner "select-layout -t $window_id '$original_layout'" || :'''),
      );
    });

    test('full cleanup preserves a borrowed zoom while restoring active pane',
        () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
      );
      final int restoreStart = command.indexOf('restore_active_pane()');
      final int restoreEnd = command.indexOf('}\n', restoreStart);
      final String activePaneRestore = command.substring(
        restoreStart,
        restoreEnd,
      );

      expect(activePaneRestore, contains(r'if [ "$original_zoomed" = 1 ]'));
      expect(
        activePaneRestore,
        contains(r'select-pane -Z -t $original_active_pane'),
      );
      expect(
        activePaneRestore,
        contains(r'select-pane -t $original_active_pane'),
      );
      expect(command, isNot(contains('resize-pane -Z')));
    });

    test('all live wrappers use a new opaque owner to retire stale cleanup',
        () {
      final String focused = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
        focus: true,
      );
      final String full = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
      );
      final RegExp ownerPattern = RegExp(r"owner='([0-9a-f]{32})'");
      final String focusedOwner = ownerPattern.firstMatch(focused)!.group(1)!;
      final String fullOwner = ownerPattern.firstMatch(full)!.group(1)!;

      expect(focusedOwner, isNot(fullOwner));
      expect(full, contains('owner_is_current()'));
      expect(full, contains('run_if_owner()'));
      expect(full, contains('clear_owner()'));
    });

    test(
        'cleanup restores its fit geometry only while pane membership is stable',
        () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
        focus: true,
      );
      final int paneSnapshot = command.indexOf('original_panes=');
      final int ownerIndex = command.indexOf(r'set-option -w -t');
      final int memberGuard = command.indexOf(
        'members_are_current || { clear_owner; return 0; }',
      );
      final int restoreGeometry = command.indexOf(
        'restore_window_size\n',
        memberGuard,
      );

      expect(paneSnapshot, greaterThan(0));
      expect(paneSnapshot, lessThan(ownerIndex));
      expect(command, contains("'#{window_width}x#{window_height}'"));
      expect(
        command,
        contains(r'''tmux list-panes -t "$window_id" -F '#{pane_id}'''),
      );
      expect(command, contains(r'[ "$current_panes" = "$original_panes" ]'));
      expect(memberGuard, greaterThan(0));
      expect(restoreGeometry, greaterThan(memberGuard));
      expect(
        command,
        contains(
            r'resize-window -t $window_id -x $original_width -y $original_height'),
      );
      expect(
        command,
        contains(r'set-option -w -u -t $window_id window-size'),
      );
      expect(
        command,
        contains(
            r'set-option -w -t $window_id window-size $original_window_size'),
      );
      expect(command, isNot(contains('window_visible_layout')));
      expect(command, contains('select-layout'));
    });

    test('focused attach uses a fresh opaque owner for every wrapper', () {
      final String first = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
        focus: true,
      );
      final String second = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
        focus: true,
      );
      final RegExp ownerPattern = RegExp(r"owner='([0-9a-f]{32})'");
      final String firstOwner = ownerPattern.firstMatch(first)!.group(1)!;
      final String secondOwner = ownerPattern.firstMatch(second)!.group(1)!;

      expect(firstOwner, isNot(secondOwner));
      expect(first, contains('@telemux_focus_owner'));
      expect(first, isNot(contains('@telemux_zoom_count')));
      expect(first, isNot(contains('@telemux_zoom_epoch')));
    });

    test('focused cleanup is idempotent, signal-safe, and owner guarded', () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
        focus: true,
      );

      expect(command, contains('released=0'));
      expect(command, contains(r'[ "$released" -eq 0 ] || return 0'));
      expect(command, contains('owner_is_current()'));
      expect(
        command,
        contains(
          r'show-options -wqv -t "$window_id" @telemux_focus_owner',
        ),
      );
      expect(command, contains(r'[ "$current_owner" = "$owner" ]'));
      expect(command, contains("trap 'restore' EXIT"));
      expect(command, contains("trap 'handle_signal HUP 129' HUP"));
      expect(command, contains("trap 'handle_signal INT 130' INT"));
      expect(command, contains("trap 'handle_signal TERM 143' TERM"));
      final int childTerminate = command.indexOf(r'kill -TERM "$attach_pid"');
      final int childWait = command.indexOf(r'wait "$attach_pid" 2>/dev/null');
      final int restore =
          command.indexOf('restore', command.indexOf('handle_signal()'));

      expect(command, contains('trap - HUP INT TERM'));
      expect(childTerminate, greaterThan(0));
      expect(childWait, greaterThan(childTerminate));
      expect(restore, greaterThan(childWait));
      expect(command, contains(r'kill -s "$signal" "$$"'));
    });

    test('focused cleanup borrows pre-existing zoom and never unzooms it', () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
        focus: true,
      );
      final int borrowedIndex = command.lastIndexOf(
        r'if [ "$window_state" = "1|$pane_id" ] && owner_is_current; then',
      );
      final int restoreEnd = command.indexOf('}\nrestore() {', borrowedIndex);
      final String borrowedRestore = command.substring(
        borrowedIndex,
        restoreEnd,
      );

      expect(borrowedIndex, greaterThan(0));
      expect(borrowedRestore, contains('select-pane -Z'));
      expect(borrowedRestore, isNot(contains(r'resize-pane -Z -t $pane_id')));
      expect(
        command,
        contains(r'[ "$window_state" = "1|$pane_id" ]'),
      );
    });

    test('focused cleanup gates deleted or replaced tmux targets', () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
        focus: true,
      );

      expect(
        command,
        contains(
          r'tmux display-message -p -t "$window_id" '
          r"'#{window_zoomed_flag}|#{pane_id}'",
        ),
      );
      expect(
        command,
        contains(
          r'tmux display-message -p -t "$original_active_pane" '
          r"'#{window_id}'",
        ),
      );
      expect(
        command,
        contains(
          r'tmux display-message -p -t '
          r'"$expected_session_id:$original_session_window" '
          r"'#{window_id}'",
        ),
      );
      expect(command, contains('>/dev/null 2>&1'));
      expect(command, contains('|| :'));
      expect(command, isNot(contains('select-pane -t +')));
      expect(command, isNot(contains('select-window -t +')));
    });

    test('preserves any existing zoom while selecting before attach', () {
      final String command = TmuxCommands.attachPane(
        sessionId: r'$0',
        paneId: '%3',
        focus: true,
      );
      final int identityIndex = command.indexOf('target_matches_snapshot ||');
      final int windowIndex =
          command.indexOf('select-window -t', identityIndex);
      final int selectIndex = command.indexOf('select-pane -Z -t', windowIndex);
      final int attachIndex = command.indexOf(
        'start_attach',
        selectIndex,
      );

      expect(windowIndex, greaterThan(0));
      expect(selectIndex, greaterThan(windowIndex));
      expect(attachIndex, greaterThan(selectIndex));
      expect(
          command.substring(selectIndex, attachIndex),
          isNot(contains(
            'resize-pane -Z',
          )));
    });

    test('rejects non-canonical tmux ids before building shell commands', () {
      expect(
        () => TmuxCommands.attachPane(sessionId: 'main', paneId: '%3'),
        throwsArgumentError,
      );
      expect(
        () => TmuxCommands.attachPane(sessionId: r'$0', paneId: '3'),
        throwsArgumentError,
      );
      expect(
        () => TmuxCommands.attachPane(sessionId: r'$-1', paneId: '%3'),
        throwsArgumentError,
      );
    });

    test(
      'builds a guarded capture viewport lease with a fixed ready protocol',
      () {
        final String command = TmuxCommands.captureViewportLease(
          sessionId: r'$0',
          paneId: '%3',
          cols: 120,
          rows: 42,
        );
        final int snapshotIndex = command.indexOf('original_session_window=');
        final int ownerIndex = command.indexOf('claim_owner || fail');
        final int selectIndex = command.indexOf('select-window -t', ownerIndex);
        final int zoomIndex = command.indexOf('resize-pane -Z -t', selectIndex);
        final int fitIndex = command.indexOf('resize-window -t', zoomIndex);
        final int readyIndex = command.lastIndexOf("printf '%s\\n'");

        expect(snapshotIndex, greaterThan(0));
        expect(ownerIndex, greaterThan(snapshotIndex));
        expect(selectIndex, greaterThan(ownerIndex));
        expect(zoomIndex, greaterThan(selectIndex));
        expect(fitIndex, greaterThan(zoomIndex));
        expect(readyIndex, greaterThan(fitIndex));
        expect(command, contains(TmuxCommands.captureViewportLeaseReadyMarker));
        expect(command, contains('stty -echo'));
        expect(
          command,
          contains('while IFS=\' \' read -r grid_cols grid_rows extra'),
        );
        expect(command, contains(r'''case "$1" in ''|*[!0-9]*)'''));
        expect(command, contains(r'''case "$2" in ''|*[!0-9]*)'''));
        expect(command, contains(r'grid_is_valid "$grid_cols" "$grid_rows"'));
        expect(command, contains("trap 'restore' EXIT"));
        expect(command, contains("trap 'handle_signal HUP 129' HUP"));
        expect(command, contains("trap 'handle_signal INT 130' INT"));
        expect(command, contains("trap 'handle_signal TERM 143' TERM"));
        expect(command, isNot(contains('attach-session')));
        expect(command, isNot(contains('wait-for')));
        expect(command, isNot(contains('capture-pane')));
      },
    );

    test(
      'capture viewport lease preserves borrowed zoom and restores safely',
      () {
        final String command = TmuxCommands.captureViewportLease(
          sessionId: r'$0',
          paneId: '%3',
          cols: 80,
          rows: 24,
        );
        final int restoreStart = command.indexOf('restore_window_size()');
        final int resizeIndex = command.indexOf(
          'resize-window -t',
          restoreStart,
        );
        final int layoutIndex = command.indexOf(
          'restore_window_layout',
          resizeIndex,
        );
        final int policyIndex = command.indexOf(
          r'set-option -w -t $window_id window-size $original_window_size',
          restoreStart,
        );

        expect(command, contains('original_window_size_is_local=0'));
        expect(command, contains('original_layout='));
        expect(
          command,
          contains('members_are_current || { clear_owner; return 0; }'),
        );
        expect(command, contains('owner_is_current || return 0'));
        expect(command, contains(r'if [ "$original_zoomed" = 0 ]; then'));
        expect(resizeIndex, greaterThan(restoreStart));
        expect(layoutIndex, greaterThan(resizeIndex));
        expect(policyIndex, greaterThan(layoutIndex));
        expect(
          command,
          contains(r'set-option -w -u -t $window_id window-size'),
        );
        expect(command, contains(r'current_owner" = "$owner'));
      },
    );

    test(
      'capture viewport lease derives final_zoomed from the live pane count',
      () {
        final String command = TmuxCommands.captureViewportLease(
          sessionId: r'$0',
          paneId: '%3',
          cols: 80,
          rows: 24,
        );
        final int panesIndex = command.indexOf('original_panes=');
        final int caseIndex = command.indexOf(r'case "$original_panes" in');

        // tmux cannot zoom a single-pane window, so the lease's steady-state
        // check must expect window_zoomed_flag=1 only when the window holds
        // more than one pane and 0 otherwise; the branch keys on the captured
        // pane list, so it has to come after that list is read.
        expect(panesIndex, greaterThan(0));
        expect(caseIndex, greaterThan(panesIndex));
        expect(command, contains('final_zoomed=1'));
        expect(command, contains('final_zoomed=0'));
        expect(
          command,
          contains(
            r'"$pane_id|$expected_session_id|$window_id|$final_zoomed"',
          ),
        );
        expect(
          command,
          isNot(contains(r'"$pane_id|$expected_session_id|$window_id|1"')),
        );
      },
    );

    test(
      'capture viewport lease atomically rejects an active owner and signals itself',
      () {
        final String command = TmuxCommands.captureViewportLease(
          sessionId: r'$0',
          paneId: '%3',
          cols: 80,
          rows: 24,
        );
        final int claimFunction = command.indexOf('claim_owner() {');
        final int firstMutation = command.indexOf(
          r'run_if_owner "select-window -t $pane_id"',
        );
        final int claimInvocation = command.indexOf('claim_owner || fail');

        expect(claimFunction, greaterThan(0));
        expect(claimInvocation, greaterThan(claimFunction));
        expect(firstMutation, greaterThan(claimInvocation));
        expect(
          command,
          contains(
            r'tmux if-shell -t "$window_id" -F "#{==:#{@telemux_focus_owner},}"',
          ),
        );
        expect(command, contains(r'kill -s "$signal" "$$"'));
        expect(command, isNot(contains(r'kill -s "$signal" "$"')));
      },
    );

    test(
      'capture viewport lease rejects invalid canonical targets and grids',
      () {
        expect(
          () => TmuxCommands.captureViewportLease(
            sessionId: 'main',
            paneId: '%3',
            cols: 80,
            rows: 24,
          ),
          throwsArgumentError,
        );
        expect(
          () => TmuxCommands.captureViewportLease(
            sessionId: r'$0',
            paneId: '%3',
            cols: 0,
            rows: 24,
          ),
          throwsArgumentError,
        );
        expect(
          () => TmuxCommands.captureViewportLease(
            sessionId: r'$0',
            paneId: '%3',
            cols: TmuxCommands.maxViewportColumns + 1,
            rows: 24,
          ),
          throwsArgumentError,
        );
      },
    );

    test('captures panes with escape sequences by default', () {
      expect(TmuxCommands.capturePane('%1'), contains(' -e'));
      expect(
        TmuxCommands.capturePane('%1', escapeSequences: false),
        isNot(contains(' -e')),
      );
    });

    test('limits pane capture to the configured line window', () {
      expect(TmuxCommands.panePreviewLineLimit, 100);
      expect(TmuxCommands.paneConsoleLineLimit, 1000);
      expect(
        TmuxCommands.paneCaptureLineLimit,
        TmuxCommands.panePreviewLineLimit,
      );
      expect(TmuxCommands.capturePane('%1'), contains(' -S -100 '));
      expect(
        TmuxCommands.capturePane('%1', visibleLineCount: 32),
        contains(' -S -68 '),
      );
      expect(
        TmuxCommands.capturePane(
          '%1',
          visibleLineCount: 32,
          lineLimit: TmuxCommands.paneConsoleLineLimit,
        ),
        contains(' -S -968 '),
      );
      expect(
        TmuxCommands.capturePane('%1', visibleLineCount: 120),
        contains(' -S 0 '),
      );
      expect(
        TmuxCommands.capturePane('%1', lineLimit: -1),
        contains(' -S 0 '),
      );
    });

    test('builds stdin paste request without embedding payload in command', () {
      const String text = "echo 'safe'; rm -rf \$HOME\nпривет\n日本語";
      final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
        '%1',
        text,
      );
      final String encoded = base64.encode(utf8.encode(text));

      expect(request.command, contains('tmux load-buffer -b '));
      expect(request.command, contains(" - && tmux paste-buffer -d -p -b "));
      expect(request.command, contains(" -t '%1'"));
      expect(request.command, isNot(contains(text)));
      expect(request.command, isNot(contains(encoded)));
      expect(request.command, isNot(contains('rm -rf')));
      expect(request.command, isNot(contains(r'$HOME')));
      expect(request.command, isNot(contains('привет')));
      expect(request.stdinBytes, utf8.encode(text));
      expect(request.bufferName, startsWith('telemux-'));
      expect(request.target, '%1');
      expect(request.bracketedPaste, isTrue);
      expect(request.sensitive, isTrue);
    });

    test('stdin paste request supports empty payloads', () {
      final TmuxPasteRequest request = TmuxCommands.buildPasteRequest('%1', '');

      expect(request.command, contains('tmux load-buffer'));
      expect(request.stdinBytes, isEmpty);
    });

    test('stdin paste request can omit bracketed paste for old tmux', () {
      final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
        '%1',
        'x',
        bracketedPaste: false,
      );

      expect(request.command, contains('paste-buffer -d -b'));
      expect(request.command, isNot(contains('paste-buffer -d -p -b')));
      expect(request.bracketedPaste, isFalse);
    });

    test('stdin paste request escapes target and keeps buffer names distinct',
        () {
      final TmuxPasteRequest first = TmuxCommands.buildPasteRequest(
        'my pane',
        'a',
      );
      final TmuxPasteRequest second = TmuxCommands.buildPasteRequest(
        'my pane',
        'b',
      );

      expect(first.command, contains(" -t 'my pane'"));
      expect(first.bufferName, startsWith('telemux-'));
      expect(first.command, contains("buffer='${first.bufferName}'; "));
      expect(first.command, contains('tmux load-buffer -b "\$buffer" -'));
      expect(
        first.command,
        contains('tmux paste-buffer -d -p -b "\$buffer"'),
      );
      expect(_countOccurrences(first.command, first.bufferName), 1);
      expect(second.bufferName, startsWith('telemux-'));
      expect(first.bufferName, isNot(second.bufferName));
    });

    test('stdin paste request defensively exposes immutable bytes', () {
      final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
        '%1',
        'immutable',
      );

      expect(() => request.stdinBytes.add(0), throwsUnsupportedError);
    });

    test('stdin paste request deletes the buffer through an exit trap', () {
      final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
        '%1',
        'secret',
      );

      // The whole handler must sit inside single quotes, with the
      // "unknown buffer" noise of the success path suppressed so the trap
      // never masks the paste exit status.
      expect(
        request.command,
        contains("trap 'tmux delete-buffer -b \"\$buffer\" 2>/dev/null || :'"),
      );
      // The deletion is compensation, not a success-chain step: it must be
      // armed before load-buffer and never appear after a `&&`.
      expect(_countOccurrences(request.command, 'delete-buffer'), 1);
      expect(
        request.command.indexOf('delete-buffer'),
        lessThan(request.command.indexOf('load-buffer')),
      );
    });

    test('stdin paste request arms the trap for exit and teardown signals',
        () {
      final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
        '%1',
        'secret',
      );

      expect(request.command, contains("' EXIT HUP INT TERM; "));
    });

    test('stdin paste request routes one buffer name through a shell variable',
        () {
      final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
        '%1',
        'secret',
      );

      expect(request.command, startsWith("buffer='${request.bufferName}'; "));
      expect(_countOccurrences(request.command, request.bufferName), 1);
      expect(request.command, contains('tmux load-buffer -b "\$buffer" -'));
      expect(
        request.command,
        contains('tmux paste-buffer -d -p -b "\$buffer" -t'),
      );
      expect(request.command, contains('tmux delete-buffer -b "\$buffer"'));
    });

    test('stdin paste request keeps the trap without bracketed paste', () {
      final TmuxPasteRequest request = TmuxCommands.buildPasteRequest(
        '%1',
        'secret',
        bracketedPaste: false,
      );

      expect(
        request.command,
        contains('tmux paste-buffer -d -b "\$buffer" -t'),
      );
      expect(request.command, isNot(contains('-d -p')));
      expect(request.command, contains("trap 'tmux delete-buffer"));
      expect(request.command, contains(' EXIT HUP INT TERM; '));
    });
  });
}
// Extracts the requested format tokens without reading the delimiter, so the
// allowlist stays valid whatever separator joins the fields.
List<String> _workspaceFormatFields() {
  return RegExp(r'#\{[a-z_]+\}')
      .allMatches(TmuxCommands.listAllPanes())
      .map((RegExpMatch match) => match.group(0)!)
      .toList();
}

int _countOccurrences(String value, String pattern) {
  return RegExp(RegExp.escape(pattern)).allMatches(value).length;
}

String _isolatedTmuxSocketName() {
  return 'telemux-lease-$pid-${DateTime.now().microsecondsSinceEpoch}';
}

String _extractExtendedKeysOwner(String command) {
  final RegExpMatch? match =
      RegExp(r"extended_keys_owner='([0-9a-f]{32})'").firstMatch(command);

  if (match == null) {
    throw StateError('The live wrapper did not include an extended-keys owner.');
  }

  return match.group(1)!;
}

String _extractExtendedKeysLeaseProtocol(String command) {
  const String startMarker = 'extended_keys_owner_is_current() {';
  const String endMarker = 'target_matches_snapshot() {';
  final int start = command.indexOf(startMarker);
  final int end = command.indexOf(endMarker, start);

  if (start == -1 || end <= start) {
    throw StateError('The live wrapper did not include the lease protocol.');
  }

  return command.substring(start, end);
}

Future<ProcessResult> _runIsolatedTmux(
  Directory tmuxTempDirectory,
  String socketName,
  List<String> arguments,
) {
  return Process.run(
    'tmux',
    <String>['-f', '/dev/null', '-L', socketName, ...arguments],
    environment: _isolatedTmuxEnvironment(tmuxTempDirectory),
    includeParentEnvironment: false,
  );
}

Future<ProcessResult> _runExtendedKeysLeaseProtocol({
  required Directory tmuxTempDirectory,
  required String socketName,
  required String owner,
  required String protocol,
  required List<String> invocations,
}) {
  final String script =
      '''
tmux() {
  command tmux -f /dev/null -L "\$TMUX_SOCKET_NAME" "\$@"
}
extended_keys_owner='$owner'
$protocol
${invocations.join('\n')}
''';

  return Process.run(
    '/bin/sh',
    <String>['-eu', '-c', script],
    environment: <String, String>{
      ..._isolatedTmuxEnvironment(tmuxTempDirectory),
      'TMUX_SOCKET_NAME': socketName,
    },
    includeParentEnvironment: false,
  );
}

Map<String, String> _isolatedTmuxEnvironment(Directory tmuxTempDirectory) {
  return <String, String>{
    'HOME': tmuxTempDirectory.path,
    'PATH': Platform.environment['PATH'] ?? '/usr/local/bin:/usr/bin:/bin',
    'TMUX_TMPDIR': tmuxTempDirectory.path,
  };
}

Future<List<FileSystemEntity>> _isolatedTmuxSocketArtifacts(
  Directory tmuxTempDirectory,
) async {
  final List<FileSystemEntity> entities = await tmuxTempDirectory
      .list(recursive: true, followLinks: false)
      .toList();
  final List<FileSystemEntity> socketArtifacts = <FileSystemEntity>[];

  for (final FileSystemEntity entity in entities) {
    if (await FileSystemEntity.type(entity.path, followLinks: false) ==
        FileSystemEntityType.unixDomainSock) {
      socketArtifacts.add(entity);
    }
  }

  return socketArtifacts;
}

Future<void> _removeIsolatedTmuxSocketArtifacts(
  Directory tmuxTempDirectory,
) async {
  for (final FileSystemEntity socketArtifact
      in await _isolatedTmuxSocketArtifacts(tmuxTempDirectory)) {
    await socketArtifact.delete();
  }
}

Future<String> _readIsolatedServerOption(
  Directory tmuxTempDirectory,
  String socketName,
  String option,
) async {
  final ProcessResult result = await _runIsolatedTmux(
    tmuxTempDirectory,
    socketName,
    <String>['show-options', '-sqv', option],
  );
  _expectProcessSucceeded(result);

  return _processOutput(result.stdout).trim();
}

void _expectProcessSucceeded(ProcessResult result) {
  expect(result.exitCode, 0, reason: _processOutput(result.stderr));
}

String _processOutput(Object? output) {
  if (output is String) {
    return output;
  }

  if (output is List<int>) {
    return utf8.decode(output);
  }

  return '';
}
