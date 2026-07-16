import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

Future<String> readAndroidMainSources() async {
  final sourceRoot = Directory('android/app/src/main');
  final sourceContents = <String>[];

  await for (final entry in sourceRoot.list(recursive: true)) {
    if (entry is File && entry.path.endsWith('.kt')) {
      sourceContents.add(await entry.readAsString());
    }
  }

  return sourceContents.join('\n');
}

void main() {
  test('Android source permits screenshots after app unlock', () async {
    final androidSources = await readAndroidMainSources();

    expect(androidSources, isNot(contains('FLAG_SECURE')));
    expect(
      androidSources,
      isNot(matches(RegExp(r'\b(?:setFlags|addFlags)\s*\([^)]*FLAG_SECURE'))),
    );
  });

  test('MainActivity retains the Flutter and foreground service bridges', () async {
    final mainActivity = File(
      'android/app/src/main/kotlin/com/badggit/telemux/MainActivity.kt',
    );
    final source = await mainActivity.readAsString();

    expect(source, contains('class MainActivity : FlutterFragmentActivity()'));
    expect(source, contains('terminalForegroundServiceChannelName'));
    expect(source, contains('terminalForegroundServiceEventsChannelName'));
    expect(source, contains('MethodChannel('));
    expect(source, contains('EventChannel('));
  });
}
