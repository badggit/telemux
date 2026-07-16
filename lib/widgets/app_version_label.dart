import 'package:flutter/material.dart';
import 'package:telemux/app_version.dart';

// Muted version caption for the bottom-left corner of the home screen, kept
// away from the floating action button on the right. Shows only the semantic
// part of the version; the build number stays internal.
class AppVersionLabel extends StatelessWidget {
  const AppVersionLabel({super.key});

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);

    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(left: 12, bottom: 4),
        child: Text(
          'v${appVersion.split('+').first}',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.outline,
          ),
        ),
      ),
    );
  }
}
