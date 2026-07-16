import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:telemux/services/platform/screen_wake_service.dart';

/// Applies the platform "keep the screen awake" flag for exactly as long as this
/// scope is mounted and [enabled]. It owns no UI; it only reflects [enabled]
/// into the platform flag on mount, on change, and releases it on unmount.
class KeepScreenOnScope extends ConsumerStatefulWidget {
  const KeepScreenOnScope({
    required this.enabled,
    required this.child,
    super.key,
  });

  final bool enabled;
  final Widget child;

  @override
  ConsumerState<KeepScreenOnScope> createState() => _KeepScreenOnScopeState();
}

class _KeepScreenOnScopeState extends ConsumerState<KeepScreenOnScope> {
  // Cached in initState because reading a provider through `ref` during dispose
  // is unsafe once the element is deactivated.
  late final KeepScreenOnCoordinator _coordinator;
  // Whether this scope currently holds a keep-awake reference, so acquire and
  // release stay balanced across enable/disable toggles and unmount.
  bool _held = false;

  @override
  void initState() {
    super.initState();
    _coordinator = ref.read(keepScreenOnCoordinatorProvider);
    _sync();
  }

  @override
  void didUpdateWidget(KeepScreenOnScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.enabled != oldWidget.enabled) {
      _sync();
    }
  }

  @override
  void dispose() {
    // Release on unmount so leaving the console drops this scope's hold; the
    // coordinator only clears the window flag once the last holder is gone.
    if (_held) {
      _coordinator.release();
      _held = false;
    }
    super.dispose();
  }

  void _sync() {
    if (widget.enabled && !_held) {
      _coordinator.acquire();
      _held = true;
    } else if (!widget.enabled && _held) {
      _coordinator.release();
      _held = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return widget.child;
  }
}
