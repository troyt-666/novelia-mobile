import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Receives native volume key events only while the reader is active.
class ReaderVolumeKeys extends StatefulWidget {
  const ReaderVolumeKeys({
    required this.onPrevious,
    required this.onNext,
    required this.child,
    this.enabled = true,
    super.key,
  });

  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final Widget child;
  final bool enabled;

  @override
  State<ReaderVolumeKeys> createState() => _ReaderVolumeKeysState();
}

class _ReaderVolumeKeysState extends State<ReaderVolumeKeys>
    with WidgetsBindingObserver {
  static const _channel = EventChannel(
    'io.github.troyt666.jfzreader/reader_volume_keys',
  );
  StreamSubscription<dynamic>? _subscription;
  var _isCurrentRoute = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  bool get _active {
    // The standard Flutter SDK does not declare TargetPlatform.ohos.
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform.name != 'ohos') ||
        !widget.enabled ||
        !_isCurrentRoute) {
      return false;
    }
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
      return false;
    }
    return true;
  }

  void _syncSubscription() {
    if (_active) {
      _subscription ??= _channel.receiveBroadcastStream().listen(
        (direction) {
          if (!mounted || !_active) return;
          if (direction == -1) widget.onPrevious();
          if (direction == 1) widget.onNext();
        },
        onError: (Object _) {
          // Hardware volume key interception is optional; ignore platform errors.
        },
      );
    } else {
      unawaited(_subscription?.cancel());
      _subscription = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _isCurrentRoute = ModalRoute.of(context)?.isCurrent == true;
    _syncSubscription();
  }

  @override
  void didUpdateWidget(ReaderVolumeKeys oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncSubscription();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _syncSubscription();

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
