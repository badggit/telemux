import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/app.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // Hide the status bar and navigation buttons for an immersive terminal.
  // `immersiveSticky` auto-restores the bars after a transient swipe.
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const ProviderScope(child: TeleMuxApp()));
}
