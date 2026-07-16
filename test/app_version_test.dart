import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:telemux/app_version.dart';

void main() {
  test('appVersion stays in sync with the pubspec version', () {
    final String pubspec = File('pubspec.yaml').readAsStringSync();
    final RegExpMatch? match = RegExp(
      r'^version:\s*(\S+)\s*$',
      multiLine: true,
    ).firstMatch(pubspec);

    expect(match, isNotNull, reason: 'pubspec.yaml must declare a version');
    expect(
      appVersion,
      match!.group(1),
      reason: 'Bump appVersion in lib/app_version.dart together with '
          'pubspec.yaml',
    );
  });
}
