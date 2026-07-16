import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/models/app_theme_variant.dart';
import 'package:telemux/models/terminal_engine.dart';
import 'package:telemux/models/terminal_font_size.dart';
import 'package:telemux/models/terminal_refresh_rate.dart';
import 'package:telemux/models/terminal_settings.dart';
import 'package:telemux/providers/app_theme_provider.dart';
import 'package:telemux/providers/terminal_settings_provider.dart';

class TerminalSettingsScreen extends ConsumerStatefulWidget {
  const TerminalSettingsScreen({super.key});

  @override
  ConsumerState<TerminalSettingsScreen> createState() {
    return _TerminalSettingsScreenState();
  }
}

class _TerminalSettingsScreenState
    extends ConsumerState<TerminalSettingsScreen> {
  // A single in-flight guard disables every control while any save is pending,
  // so a second tap can never race a partially-applied settings write.
  bool _saving = false;

  @override
  Widget build(BuildContext context) {
    final AsyncValue<TerminalSettings> settings = ref.watch(
      terminalSettingsProvider,
    );
    final AppThemeVariant themeVariant =
        ref.watch(appThemeProvider).value ?? AppThemeVariant.defaultVariant;

    return PopScope(
      // Block leaving the screen while a save is in flight so a console that
      // reopens on return always reads the freshly persisted engine, instead of
      // racing a still-pending write (keeps "switching applies on return" from
      // dropping the switch on a fast back). Storage writes are non-cancellable,
      // so the guard remains until the real write succeeds or fails.
      canPop: !_saving,
      onPopInvokedWithResult: _onPopInvoked,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Terminal settings'),
        ),
        body: SafeArea(
          child: settings.when(
            data: (TerminalSettings settingsValue) {
              return _buildBody(context, settingsValue, themeVariant);
            },
            error: (Object error, StackTrace stackTrace) {
              return const Center(child: Text('Terminal settings unavailable'));
            },
            loading: () {
              return const Center(child: CircularProgressIndicator());
            },
          ),
        ),
      ),
    );
  }

  Widget _buildBody(
    BuildContext context,
    TerminalSettings settings,
    AppThemeVariant themeVariant,
  ) {
    final bool enabled = !_saving;
    // Capture lines and refresh rate only govern the polled classic renderer,
    // so they are hidden while the live stream engine is selected.
    final bool isClassicEngine =
        settings.engine == TerminalEngine.classicCapture;
    final bool isLiveEngine = settings.engine == TerminalEngine.liveStream;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: <Widget>[
        _SettingsSection(
          title: 'Theme',
          description: 'The color theme used across the whole app.',
          child: SegmentedButton<AppThemeVariant>(
            showSelectedIcon: false,
            segments: <ButtonSegment<AppThemeVariant>>[
              for (final AppThemeVariant variant in AppThemeVariant.values)
                ButtonSegment<AppThemeVariant>(
                  value: variant,
                  label: Text(variant.label),
                ),
            ],
            selected: <AppThemeVariant>{themeVariant},
            onSelectionChanged: enabled
                ? (Set<AppThemeVariant> selection) =>
                    _saveThemeVariant(selection.first)
                : null,
          ),
        ),
        const SizedBox(height: 24),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Keep screen on'),
          subtitle: const Text(
            'Prevents the screen from sleeping while a terminal is open. Other '
            'screens sleep normally.',
          ),
          value: settings.keepScreenOn,
          onChanged: enabled ? _saveKeepScreenOn : null,
        ),
        const SizedBox(height: 24),
        _SettingsSection(
          title: 'Pane view mode',
          description:
              'How opening a pane shows it. Live pane attaches over SSH to the '
              'tmux session that owns the pane — a real, interactive terminal. '
              'Focused Live temporarily shows the selected pane in the shared '
              'tmux window; without focus, Live shows the full tmux layout. '
              'Capture (adaptive) polls the pane and renders periodic snapshots.',
          child: SegmentedButton<TerminalEngine>(
            showSelectedIcon: false,
            segments: <ButtonSegment<TerminalEngine>>[
              for (final TerminalEngine engine in TerminalEngine.values)
                ButtonSegment<TerminalEngine>(
                  value: engine,
                  label: Text(engine.label),
                ),
            ],
            selected: <TerminalEngine>{settings.engine},
            onSelectionChanged: enabled
                ? (Set<TerminalEngine> selection) =>
                    _saveEngine(selection.first)
                : null,
          ),
        ),
        const SizedBox(height: 24),
        if (isLiveEngine) ...<Widget>[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Focus live pane'),
            subtitle: const Text(
              'Temporarily changes the shared tmux window and restores it when '
              'you leave Live. Applies after reopening Live.',
            ),
            value: settings.livePaneFocus,
            onChanged: enabled ? _saveLivePaneFocus : null,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Fit Live window to screen'),
            subtitle: const Text(
              'Applies after reopening Live. Temporarily resizes the shared '
              'tmux window to fit this screen and restores it when you leave.',
            ),
            value: settings.livePaneFit,
            onChanged: enabled ? _saveLivePaneFit : null,
          ),
          const SizedBox(height: 24),
        ],
        if (isClassicEngine) ...<Widget>[
          _SettingsSection(
            title: 'Capture lines',
            description:
                'How much scrollback each refresh pulls. More lines show more '
                'history but cost more battery and data per refresh.',
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: <ButtonSegment<int>>[
                for (final int choice in TerminalSettings.captureLinesChoices)
                  ButtonSegment<int>(
                    value: choice,
                    label: Text(_captureLinesLabel(choice)),
                  ),
              ],
              selected: <int>{settings.captureLines},
              onSelectionChanged: enabled
                  ? (Set<int> selection) => _saveCaptureLines(selection.first)
                  : null,
            ),
          ),
          const SizedBox(height: 24),
          _SettingsSection(
            title: 'Refresh rate',
            description:
                'How often the console polls the pane for new output. Faster '
                'feels more live; power saver is easier on the battery.',
            child: SegmentedButton<TerminalRefreshRatePreset>(
              showSelectedIcon: false,
              segments: <ButtonSegment<TerminalRefreshRatePreset>>[
                for (final TerminalRefreshRatePreset preset
                    in TerminalRefreshRatePreset.values)
                  ButtonSegment<TerminalRefreshRatePreset>(
                    value: preset,
                    label: Text(preset.label),
                  ),
              ],
              selected: <TerminalRefreshRatePreset>{settings.refreshRate},
              onSelectionChanged: enabled
                  ? (Set<TerminalRefreshRatePreset> selection) =>
                      _saveRefreshRate(selection.first)
                  : null,
            ),
          ),
          const SizedBox(height: 24),
        ],
        _SettingsSection(
          title: 'Font size',
          description:
              'Terminal text size. Applies to the terminal output only, not '
              'the controls.',
          child: SegmentedButton<TerminalFontSizePreset>(
            showSelectedIcon: false,
            segments: <ButtonSegment<TerminalFontSizePreset>>[
              for (final TerminalFontSizePreset preset
                  in TerminalFontSizePreset.values)
                ButtonSegment<TerminalFontSizePreset>(
                  value: preset,
                  label: Text(preset.label),
                ),
            ],
            selected: <TerminalFontSizePreset>{settings.fontSize},
            onSelectionChanged: enabled
                ? (Set<TerminalFontSizePreset> selection) =>
                    _saveFontSize(selection.first)
                : null,
          ),
        ),
        if (_saving) ...<Widget>[
          const SizedBox(height: 16),
          const LinearProgressIndicator(),
        ],
      ],
    );
  }

  String _captureLinesLabel(int value) {
    return switch (value) {
      500 => '500',
      1000 => '1k',
      2000 => '2k',
      5000 => '5k',
      _ => value.toString(),
    };
  }

  // Gives feedback when a back attempt is refused because a save is still in
  // flight, so the swallowed pop does not look like a dead button.
  void _onPopInvoked(bool didPop, Object? result) {
    if (didPop || !mounted) {
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Saving…')),
    );
  }

  void _saveCaptureLines(int value) {
    unawaited(
      _runSave(() {
        return ref.read(terminalSettingsProvider.notifier).saveCaptureLines(
              value,
            );
      }),
    );
  }

  void _saveRefreshRate(TerminalRefreshRatePreset preset) {
    unawaited(
      _runSave(() {
        return ref.read(terminalSettingsProvider.notifier).saveRefreshRate(
              preset,
            );
      }),
    );
  }

  void _saveFontSize(TerminalFontSizePreset preset) {
    unawaited(
      _runSave(() {
        return ref.read(terminalSettingsProvider.notifier).saveFontSize(preset);
      }),
    );
  }

  void _saveEngine(TerminalEngine engine) {
    unawaited(
      _runSave(() {
        return ref.read(terminalSettingsProvider.notifier).saveEngine(engine);
      }),
    );
  }

  void _saveLivePaneFocus(bool enabled) {
    unawaited(
      _runSave(() {
        return ref
            .read(terminalSettingsProvider.notifier)
            .saveLivePaneFocus(enabled);
      }),
    );
  }

  void _saveLivePaneFit(bool enabled) {
    unawaited(
      _runSave(() {
        return ref
            .read(terminalSettingsProvider.notifier)
            .saveLivePaneFit(enabled);
      }),
    );
  }

  void _saveKeepScreenOn(bool enabled) {
    unawaited(
      _runSave(() {
        return ref
            .read(terminalSettingsProvider.notifier)
            .saveKeepScreenOn(enabled);
      }),
    );
  }

  void _saveThemeVariant(AppThemeVariant variant) {
    unawaited(
      _runSave(() {
        return ref.read(appThemeProvider.notifier).saveVariant(variant);
      }),
    );
  }

  // Runs a single settings save behind the shared in-flight guard, surfacing a
  // generic SnackBar on failure that never echoes the raw storage exception.
  Future<void> _runSave(Future<void> Function() save) async {
    if (_saving) {
      return;
    }

    setState(() {
      _saving = true;
    });

    try {
      await save();
    } on Object {
      if (!mounted) {
        return;
      }

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Terminal setting could not be saved')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
        });
      }
    }
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({
    required this.title,
    required this.description,
    required this.child,
  });

  final String title;
  final String description;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(title, style: theme.textTheme.titleLarge),
        const SizedBox(height: 8),
        Text(description),
        const SizedBox(height: 16),
        child,
      ],
    );
  }
}
