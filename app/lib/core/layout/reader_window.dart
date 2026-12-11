import 'dart:async';
import 'dart:ui' show DisplayFeature, DisplayFeatureType, DisplayFeatureState;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// All rectangles are in logical coordinates of the current Flutter window.
class ReaderWindow extends InheritedWidget {
  const ReaderWindow({
    required super.child,
    this.sideSlot,
    this.fold,
    this.useHorizontalBars = false,
    super.key,
  });

  final Rect? sideSlot;
  final Rect? fold;
  final bool useHorizontalBars;

  static ReaderWindow? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ReaderWindow>();

  @override
  bool updateShouldNotify(ReaderWindow oldWidget) =>
      sideSlot != oldWidget.sideSlot ||
      fold != oldWidget.fold ||
      useHorizontalBars != oldWidget.useHorizontalBars;

  double get columnGap {
    final crease = fold;
    return crease != null && crease.height > crease.width
        ? math.max(28, crease.width)
        : 28;
  }

  /// Browsing controls and settings panels stay clear of the entire toolbar.
  EdgeInsets controlInsets(MediaQueryData media) {
    final slot = sideSlot;
    final onLeft = slot != null && slot.center.dx < media.size.width / 2;
    return EdgeInsets.only(
      left: onLeft
          ? math.max(media.padding.left, slot.right)
          : media.padding.left,
      right: slot != null && !onLeft
          ? math.max(media.padding.right, media.size.width - slot.left)
          : media.padding.right,
    );
  }

  /// The book and its touch surface extend underneath the floating tools.
  EdgeInsets readingInsets(MediaQueryData media, {bool centerOnFold = false}) {
    final slot = sideSlot;
    final onLeft = slot != null && slot.center.dx < media.size.width / 2;
    var left = onLeft ? 0.0 : media.padding.left;
    var right = slot != null && !onLeft ? 0.0 : media.padding.right;
    final crease = fold;
    if (centerOnFold && crease != null && crease.height > crease.width) {
      final half = math.min(
        crease.center.dx - left,
        media.size.width - right - crease.center.dx,
      );
      if (half > 0) {
        left = crease.center.dx - half;
        right = media.size.width - crease.center.dx - half;
      }
    }
    return EdgeInsets.only(left: left, right: right);
  }

  /// Use the longest uninterrupted interval at the native toolbar edge.
  static Rect? toolbarSlot(
    MediaQueryData media,
    String edge,
    List<Rect> regions,
  ) {
    if (edge != 'left' && edge != 'right') return null;
    const width = 48.0;
    if (media.size.width < width * 2) return null;
    final safeMargin = edge == 'left'
        ? media.padding.left
        : media.padding.right;
    final outerMargin = math.max(0.0, (safeMargin - width) / 2);
    final x = edge == 'left'
        ? outerMargin
        : media.size.width - outerMargin - width;
    final strip = Rect.fromLTWH(
      x,
      media.padding.top,
      width,
      math.max(
        0,
        media.size.height - media.padding.vertical - media.viewInsets.bottom,
      ),
    );
    final blocked = regions.where(strip.overlaps).map(strip.intersect).toList()
      ..sort((a, b) => a.top.compareTo(b.top));
    var start = strip.top;
    Rect? best;
    void consider(double end) {
      if (end - start >= 2 * width && end - start > (best?.height ?? 0)) {
        best = Rect.fromLTRB(strip.left, start, strip.right, end);
      }
    }

    for (final region in blocked) {
      consider(region.top);
      start = math.max(start, region.bottom);
    }
    consider(strip.bottom);
    return best;
  }
}

class ReaderWindowHost extends StatefulWidget {
  const ReaderWindowHost({required this.child, super.key});
  final Widget child;

  @override
  State<ReaderWindowHost> createState() => _ReaderWindowHostState();
}

class _ReaderWindowHostState extends State<ReaderWindowHost> {
  static const _events = EventChannel(
    'io.github.troyt666.jfzreader/window_geometry',
  );
  StreamSubscription<dynamic>? _subscription;
  Map<dynamic, dynamic> _geometry = const {};

  @override
  void initState() {
    super.initState();
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      _subscription = _events.receiveBroadcastStream().listen(
        (event) {
          if (mounted && event is Map) setState(() => _geometry = event);
        },
        onError: (Object error) {
          if (mounted && _geometry.isNotEmpty) {
            setState(() => _geometry = const {});
          }
        },
      );
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final regions = <Rect>[];
    Rect? fold;
    var edge = '';
    var hasFold = false;
    // Rotation may deliver the platform metrics and channel message in either order.
    final width = _geometry['width'] as num? ?? 0;
    final height = _geometry['height'] as num? ?? 0;
    if ((width - media.size.width).abs() < 1 &&
        (height - media.size.height).abs() < 1) {
      hasFold = _geometry['hasFold'] == true;
      edge = _geometry['edge'] as String? ?? '';
      for (final entry in _geometry['regions'] as List? ?? const []) {
        if (entry is! List || entry.length < 5) continue;
        final coords = entry.skip(1).take(4).toList(growable: false);
        if (!coords.every((value) => value is num && value.isFinite)) continue;
        final values = coords
            .cast<num>()
            .map((n) => n.toDouble())
            .toList(growable: false);
        final rect = Rect.fromLTRB(values[0], values[1], values[2], values[3]);
        regions.add(rect);
        if (entry[0] == true) fold = rect;
      }
    }
    final slot = ReaderWindow.toolbarSlot(media, edge, regions);
    final feature = fold == null
        ? null
        : DisplayFeature(
            bounds: fold,
            type: DisplayFeatureType.fold,
            state: DisplayFeatureState.postureHalfOpened,
          );
    return ReaderWindow(
      sideSlot: slot,
      useHorizontalBars: slot == null && (hasFold || edge.isNotEmpty),
      fold: fold,
      child: MediaQuery(
        data:
            feature == null ||
                media.displayFeatures.any((f) => f.bounds == fold)
            ? media
            : media.copyWith(
                displayFeatures: [...media.displayFeatures, feature],
              ),
        child: widget.child,
      ),
    );
  }
}

typedef SideAction = ({String label, IconData icon, VoidCallback invoke});

/// Short actions stay at the edge. Overflow receives a full-width text menu.
class ReaderSideTools extends StatelessWidget {
  const ReaderSideTools({
    required this.slot,
    required this.actions,
    this.overflow = const [],
    this.onMenuOpened,
    this.onMenuClosed,
    this.foreground,
    this.background,
    super.key,
  });
  final Rect slot;
  final List<SideAction> actions;
  final List<SideAction> overflow;
  final VoidCallback? onMenuOpened;
  final VoidCallback? onMenuClosed;
  final Color? foreground;
  final Color? background;

  @override
  Widget build(BuildContext context) {
    final capacity = math.max(0, slot.height ~/ 48);
    final count = overflow.isNotEmpty || actions.length > capacity
        ? math.min(actions.length, math.max(0, capacity - 1))
        : actions.length;
    final hidden = [...actions.skip(count), ...overflow];
    return Positioned.fromRect(
      rect: slot,
      child: Align(
        alignment: Alignment.topCenter,
        child: Material(
          color: background ?? Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(16),
          child: IconTheme(
            data: IconThemeData(color: foreground),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final action in actions.take(count))
                  SizedBox.square(
                    dimension: 48,
                    child: IconButton(
                      tooltip: action.label,
                      onPressed: action.invoke,
                      icon: Icon(action.icon),
                    ),
                  ),
                if (hidden.isNotEmpty)
                  SizedBox.square(
                    dimension: 48,
                    child: PopupMenuButton<SideAction>(
                      tooltip: '更多',
                      icon: const Icon(Icons.more_horiz),
                      onOpened: onMenuOpened,
                      onCanceled: onMenuClosed,
                      onSelected: (item) {
                        onMenuClosed?.call();
                        item.invoke();
                      },
                      itemBuilder: (_) => [
                        for (final action in hidden)
                          PopupMenuItem(
                            value: action,
                            child: Text(action.label),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<double?> showReaderProgress(
  BuildContext context, {
  required String title,
  required double value,
  required double maximum,
  int? divisions,
  required String Function(double) label,
}) {
  final safeMax = maximum > 0 ? maximum : 1.0;
  var draft = value.clamp(0.0, safeMax).toDouble();
  return showModalBottomSheet<double>(
    context: context,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) => SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: StatefulBuilder(
          builder: (context, setState) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              Text(label(draft)),
              if (maximum > 0)
                Slider(
                  value: draft.clamp(0.0, maximum).toDouble(),
                  max: maximum,
                  divisions: divisions,
                  semanticFormatterCallback: label,
                  onChanged: (target) => setState(() => draft = target),
                  onChangeEnd: (target) => Navigator.pop(context, target),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}
