import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show PointerScrollEvent, PointerSignalEvent;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show ScrollCacheExtent, ScrollDirection, SelectedContent;
import 'package:flutter/services.dart';

import '../../core/layout/reader_window.dart';
import '../../core/model/reader_models.dart';
import 'reader_body.dart';
import 'reader_controls.dart';
import 'reader_pagination.dart';
import 'reader_volume_keys.dart';

typedef ReaderBookmarkChanged =
    void Function(ReadingPosition position, bool bookmarked);

@visibleForTesting
ReaderLoadDirection? readerNavigationDirectionForKey(
  LogicalKeyboardKey key,
  ReaderLayoutMode layoutMode,
) {
  if (layoutMode == ReaderLayoutMode.scroll) {
    if (key == LogicalKeyboardKey.arrowUp) return ReaderLoadDirection.before;
    if (key == LogicalKeyboardKey.arrowDown) return ReaderLoadDirection.after;
    return null;
  }
  if (key == LogicalKeyboardKey.arrowLeft) return ReaderLoadDirection.before;
  if (key == LogicalKeyboardKey.arrowRight) return ReaderLoadDirection.after;
  return null;
}

abstract interface class ReaderOrientationController {
  Future<void> apply(ReaderOrientationPreference preference);

  Future<void> reset();
}

class SystemReaderOrientationController implements ReaderOrientationController {
  const SystemReaderOrientationController();

  @override
  Future<void> apply(ReaderOrientationPreference preference) {
    return SystemChrome.setPreferredOrientations(switch (preference) {
      ReaderOrientationPreference.followDevice => DeviceOrientation.values,
      ReaderOrientationPreference.portrait => const [
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ],
      ReaderOrientationPreference.landscape => const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ],
    });
  }

  @override
  Future<void> reset() =>
      SystemChrome.setPreferredOrientations(DeviceOrientation.values);
}

class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    required this.novel,
    required this.themeMode,
    required this.onThemeModeChanged,
    this.initialPosition,
    this.startAtChapterTitle = false,
    this.onPositionChanged,
    this.onFlushProgress,
    this.onExitPosition,
    this.initialBookmarkedBlockIds = const {},
    this.initialBookmarks = const [],
    this.onBookmarkChanged,
    this.initialSettings = const ReaderSettings(),
    this.onSettingsChanged,
    this.chapterDataSource,
    this.orientationController,
    super.key,
  });

  final ReaderNovel novel;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;
  final ReadingPosition? initialPosition;
  final bool startAtChapterTitle;
  final ValueChanged<ReadingPosition>? onPositionChanged;
  final VoidCallback? onFlushProgress;
  final ValueChanged<ReadingPosition>? onExitPosition;
  final Set<String> initialBookmarkedBlockIds;
  final List<ReadingPosition> initialBookmarks;
  final ReaderBookmarkChanged? onBookmarkChanged;
  final ReaderSettings initialSettings;
  final ValueChanged<ReaderSettings>? onSettingsChanged;
  final ReaderChapterDataSource? chapterDataSource;
  final ReaderOrientationController? orientationController;

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen>
    with RestorationMixin, WidgetsBindingObserver {
  static const _boundaryTriggerExtent = 640.0;
  static const _initialWindowItems = 128;
  static const _windowExpansionItems = 96;
  static const _jumpLeadInItems = 2;
  static const _windowLeadInItems = 24;
  static const _maximumLoadedChapters = 8;
  static const _chromeAutoHideDelay = Duration(seconds: 4);
  static const _verticalCenterKey = ValueKey('reader-scroll-center');

  late List<NovelChapter> _loadedChapters;
  late List<ReaderStreamItem> _items;
  Object? _catalogIdentity;
  List<ReaderChapterCatalogEntry> _cachedCatalog = const [];
  Map<String, int> _catalogIndices = const {};
  late Map<String, int> _itemIndices;
  final Map<String, GlobalKey> _itemKeys = {};
  final Map<String, (Record, Widget)> _itemWidgets = {};
  final Map<String, BuildContext> _mountedItemContexts = {};
  final Map<String, NovelChapter> _pendingChapterUpdates = {};
  final _verticalScrollController = ScrollController();
  final _pageController = PageController();
  final _keyboardFocusNode = FocusNode(
    debugLabel: 'reader-keyboard-navigation',
  );
  final _viewportKey = GlobalKey(debugLabel: 'reader-viewport');
  String? _verticalCenterId;
  final _anchorBlockId = RestorableStringN(null);
  late final RestorableInt _modeIndex;
  late final RestorableInt _sourceIndex;
  late final RestorableInt _layoutIndex;
  late final RestorableInt _paletteIndex;
  late final RestorableInt _fontFamilyIndex;
  late final RestorableBool _bodyBold;
  late final RestorableDouble _chineseFontSize;
  late final RestorableDouble _japaneseFontSize;
  late final RestorableDouble _lineHeight;
  late final RestorableDouble _paragraphSpacing;
  late final RestorableDouble _japaneseOpacity;
  late final RestorableDouble _pageMargin;
  late final RestorableDouble _readingWidth;
  late final RestorableInt _columnLayoutIndex;
  late final RestorableInt _orientationIndex;
  late final RestorableBool _textSelectionEnabled;
  late final RestorableBool _tapPageTurnEnabled;
  late final RestorableBool _oneHandedMode;
  final Set<String> _bookmarks = {};
  final Map<String, ReadingPosition> _bookmarkPositions = {};

  late ReaderSettings _settings;
  final _chromeChanges = ValueNotifier(0);
  bool _chromeVisible = true;
  late final Widget _readerChrome = Positioned.fill(
    child: ListenableBuilder(
      listenable: _chromeChanges,
      builder: (context, _) {
        final colors = ReaderPaletteColors.resolve(
          _settings.palette,
          Theme.of(context).brightness,
        );
        return ExcludeFocus(
          excluding: !_chromeVisible,
          child: ExcludeSemantics(
            excluding: !_chromeVisible,
            child: _buildReaderChrome(
              context,
              colors.chrome,
              colors.foreground,
            ),
          ),
        );
      },
    ),
  );
  bool _anchorCaptureScheduled = false;
  bool _publishScheduledAnchor = false;
  bool _restoring = true;
  bool _waitingForUserScrollAfterJump = true;
  bool _preservingDynamicAnchor = false;
  bool _beforeLoading = false;
  bool _afterLoading = false;
  Object? _beforeLoadError;
  Object? _afterLoadError;
  late ReaderBoundaryStatus _beforeBoundary;
  late ReaderBoundaryStatus _afterBoundary;
  bool _catalogLoading = false;
  Object? _catalogLoadError;
  ReaderChapterCatalogEntry? _catalogRetryEntry;
  var _windowGeneration = 0;
  String? _activeChapterId;
  ReadingPosition? _lastPosition;
  ReadingPosition? _lastReportedPosition;
  var _windowStart = 0;
  var _windowEnd = 0;
  final _readerPointers = <int>{};
  int? _tapPointer;
  Offset? _tapOrigin;
  DateTime? _tapStartedAt;
  Timer? _chromeDismissTimer;
  bool _turningPage = false;
  int _pageTurnGeneration = 0;
  bool _selectionActive = false;
  ReaderPagination? _pagination;
  Record? _paginationKey;
  (String, int)? _trimmedPageLocation;
  final _pendingPageExpansions = <ReaderLoadDirection>{};
  final _pendingPageWindows =
      <ReaderLoadDirection, (List<NovelChapter>, ReaderBoundaryStatus)>{};
  bool _pageMaintenanceScheduled = false;
  int _positioningGeneration = 0;
  late ReaderOrientationController _orientationController;

  ScrollController get _activeScrollController =>
      _settings.layoutMode == ReaderLayoutMode.pages
      ? _pageController
      : _verticalScrollController;

  bool get _readerIsInteracting =>
      _readerPointers.isNotEmpty ||
      (_activeScrollController.hasClients &&
          _activeScrollController.position.isScrollingNotifier.value);

  @override
  String? get restorationId => 'reader:${widget.novel.id}';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _settings = widget.initialSettings;
    _modeIndex = RestorableInt(_settings.readingMode.index);
    _sourceIndex = RestorableInt(_settings.translationSource.index);
    _layoutIndex = RestorableInt(_settings.layoutMode.index);
    _paletteIndex = RestorableInt(_settings.palette.index);
    _fontFamilyIndex = RestorableInt(_settings.fontFamily.index);
    _bodyBold = RestorableBool(_settings.bodyBold);
    _chineseFontSize = RestorableDouble(_settings.chineseFontSize);
    _japaneseFontSize = RestorableDouble(_settings.japaneseFontSize);
    _lineHeight = RestorableDouble(_settings.lineHeight);
    _paragraphSpacing = RestorableDouble(_settings.paragraphSpacing);
    _japaneseOpacity = RestorableDouble(_settings.japaneseOpacity);
    _pageMargin = RestorableDouble(_settings.pageMargin);
    _readingWidth = RestorableDouble(_settings.readingWidth);
    _columnLayoutIndex = RestorableInt(_settings.columnLayout.index);
    _orientationIndex = RestorableInt(_settings.orientationPreference.index);
    _textSelectionEnabled = RestorableBool(_settings.textSelectionEnabled);
    _tapPageTurnEnabled = RestorableBool(_settings.tapPageTurnEnabled);
    _oneHandedMode = RestorableBool(_settings.oneHandedMode);
    _orientationController =
        widget.orientationController ??
        const SystemReaderOrientationController();
    unawaited(_orientationController.apply(_settings.orientationPreference));
    _loadedChapters = List.of(widget.novel.chapters);
    _rebuildStream();
    _verticalCenterId = _items.firstOrNull?.stableId;
    final initialBoundaries = _initialBoundaryStatuses();
    _beforeBoundary = initialBoundaries.$1;
    _afterBoundary = initialBoundaries.$2;
    _windowEnd = _items.length.clamp(0, _initialWindowItems);
    _bookmarks.addAll(widget.initialBookmarkedBlockIds);
    for (final position in widget.initialBookmarks) {
      _bookmarks.add(position.blockId);
      _bookmarkPositions[position.blockId] = position;
    }
    for (final chapter in _loadedChapters) {
      for (final block in chapter.blocks) {
        if (_bookmarks.contains(block.id)) {
          _bookmarkPositions.putIfAbsent(
            block.id,
            () => ReadingPosition(chapterId: chapter.id, blockId: block.id),
          );
        }
      }
    }
    _activeChapterId =
        widget.initialPosition?.chapterId ??
        (_loadedChapters.isEmpty ? null : _loadedChapters.first.id);
    _lastPosition = _resolvePosition(widget.initialPosition);
    _lastReportedPosition = _lastPosition;
    widget.chapterDataSource?.addChapterUpdateListener(_onChapterUpdated);
  }

  @override
  void didUpdateWidget(ReaderScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.novel != widget.novel) _refreshChrome();
    if (oldWidget.orientationController != widget.orientationController) {
      unawaited(_orientationController.reset());
      _orientationController =
          widget.orientationController ??
          const SystemReaderOrientationController();
      unawaited(_orientationController.apply(_settings.orientationPreference));
    }
    if (oldWidget.chapterDataSource == widget.chapterDataSource) return;
    oldWidget.chapterDataSource?.removeChapterUpdateListener(_onChapterUpdated);
    _pendingChapterUpdates.clear();
    widget.chapterDataSource?.addChapterUpdateListener(_onChapterUpdated);
    _refreshChrome();
  }

  void _onChapterUpdated(NovelChapter chapter) {
    if (!mounted) return;
    final index = _loadedChapters.indexWhere((item) => item.id == chapter.id);
    if (index < 0) return;
    if (identical(_loadedChapters[index], chapter)) return;
    _pendingChapterUpdates[chapter.id] = chapter;
    _applyPendingChapterUpdates();
  }

  void _applyPendingChapterUpdates() {
    if (!mounted || _restoring || _pendingChapterUpdates.isEmpty) return;
    // A refresh must not cancel a drag or its ballistic continuation.
    if (_activeScrollController.hasClients &&
        _activeScrollController.position.isScrollingNotifier.value) {
      return;
    }
    final position = _positionToPreserve();
    final pageLocation = _settings.layoutMode == ReaderLayoutMode.pages
        ? _pageLocationToPreserve()
        : null;
    final anchor = _captureVerticalAnchor();
    final firstId = _windowStart < _items.length
        ? _items[_windowStart].stableId
        : null;
    final lastId = _windowEnd > 0 && _windowEnd <= _items.length
        ? _items[_windowEnd - 1].stableId
        : null;
    setState(() {
      _loadedChapters = [
        for (final chapter in _loadedChapters)
          _pendingChapterUpdates[chapter.id] ?? chapter,
      ];
      _pendingChapterUpdates.clear();
      _rebuildStream();
      _windowStart =
          _itemIndices[firstId] ?? _windowStart.clamp(0, _items.length);
      final lastIndex = _itemIndices[lastId];
      _windowEnd = lastIndex == null
          ? _windowEnd.clamp(_windowStart, _items.length)
          : lastIndex + 1;
    });
    _refreshChrome();
    final resolved = _resolvePosition(position);
    if (resolved != null) {
      _recordPosition(resolved, notify: false);
      if (anchor != null && _itemIndices.containsKey(anchor.$1)) {
        _rebaseVerticalAnchor(anchor);
        return;
      }
      unawaited(
        _restoreAfterLayout(
          pageLocation?.$1 ?? 'block:${resolved.blockId}',
          intraBlockOffset: pageLocation?.$2 ?? resolved.intraBlockOffset,
        ),
      );
    }
  }

  List<ReaderChapterCatalogEntry> get _chapterCatalog {
    final remoteCatalog = widget.chapterDataSource?.catalog;
    final identity = remoteCatalog ?? _loadedChapters;
    if (!identical(identity, _catalogIdentity)) {
      _catalogIdentity = identity;
      _cachedCatalog =
          remoteCatalog ??
          [
            for (final chapter in _loadedChapters)
              ReaderChapterCatalogEntry.fromChapter(chapter),
          ];
      _catalogIndices = {
        for (var i = 0; i < _cachedCatalog.length; i++) _cachedCatalog[i].id: i,
      };
    }
    return _cachedCatalog;
  }

  Map<String, int> get _chapterOrder {
    _chapterCatalog;
    return _catalogIndices;
  }

  void _rebuildStream() {
    final order = _chapterOrder;
    _loadedChapters.sort((a, b) {
      final aOrder = order[a.id];
      final bOrder = order[b.id];
      if (aOrder != null && bOrder != null) return aOrder.compareTo(bOrder);
      if (aOrder != null) return -1;
      if (bOrder != null) return 1;
      return a.index.compareTo(b.index);
    });
    _items = ReaderNovel(
      id: widget.novel.id,
      chineseTitle: widget.novel.chineseTitle,
      japaneseTitle: widget.novel.japaneseTitle,
      author: widget.novel.author,
      chapters: _loadedChapters,
    ).buildStream();
    final stableIds = <String>{};
    for (final item in _items) {
      if (!stableIds.add(item.stableId)) {
        throw StateError('阅读窗口包含重复的语义位置：${item.stableId}');
      }
    }
    _itemIndices = {
      for (var index = 0; index < _items.length; index++)
        _items[index].stableId: index,
    };
    for (final item in _items) {
      if (item is ChapterBoundaryItem) {
        _itemKeys.putIfAbsent(
          item.stableId,
          () => GlobalKey(debugLabel: item.stableId),
        );
      }
    }
    _itemKeys.removeWhere((id, _) => !stableIds.contains(id));
    _itemWidgets.removeWhere((id, _) => !stableIds.contains(id));
  }

  BuildContext? _mountedContextFor(String stableId) {
    final mountedContext = _mountedItemContexts[stableId];
    if (mountedContext != null && mountedContext.mounted) {
      return mountedContext;
    }
    final keyedContext = _itemKeys[stableId]?.currentContext;
    return keyedContext != null && keyedContext.mounted ? keyedContext : null;
  }

  void _registerMountedItem(String stableId, BuildContext itemContext) {
    _mountedItemContexts[stableId] = itemContext;
  }

  void _unregisterMountedItem(String stableId, BuildContext itemContext) {
    if (identical(_mountedItemContexts[stableId], itemContext)) {
      _mountedItemContexts.remove(stableId);
    }
  }

  (ReaderBoundaryStatus, ReaderBoundaryStatus) _initialBoundaryStatuses() {
    final dataSource = widget.chapterDataSource;
    if (dataSource == null || dataSource.catalog.isEmpty) {
      return (
        ReaderBoundaryStatus.endOfCatalog,
        ReaderBoundaryStatus.endOfCatalog,
      );
    }
    final loadedIds = _loadedChapters.map((chapter) => chapter.id).toSet();
    final firstLoaded = dataSource.catalog.indexWhere(
      (chapter) => loadedIds.contains(chapter.id),
    );
    final lastLoaded = dataSource.catalog.lastIndexWhere(
      (chapter) => loadedIds.contains(chapter.id),
    );
    if (firstLoaded == -1 || lastLoaded == -1) {
      return (
        ReaderBoundaryStatus.unavailable,
        ReaderBoundaryStatus.unavailable,
      );
    }
    return (
      firstLoaded == 0
          ? ReaderBoundaryStatus.endOfCatalog
          : ReaderBoundaryStatus.loadable,
      lastLoaded == dataSource.catalog.length - 1
          ? ReaderBoundaryStatus.endOfCatalog
          : ReaderBoundaryStatus.loadable,
    );
  }

  @override
  void restoreState(RestorationBucket? oldBucket, bool initialRestore) {
    registerForRestoration(_anchorBlockId, 'anchor-block-id');
    registerForRestoration(_modeIndex, 'reading-mode');
    registerForRestoration(_sourceIndex, 'translation-source');
    registerForRestoration(_layoutIndex, 'layout-mode');
    registerForRestoration(_paletteIndex, 'reader-palette');
    registerForRestoration(_fontFamilyIndex, 'font-family');
    registerForRestoration(_bodyBold, 'body-bold');
    registerForRestoration(_chineseFontSize, 'chinese-font-size');
    registerForRestoration(_japaneseFontSize, 'japanese-font-size');
    registerForRestoration(_lineHeight, 'line-height');
    registerForRestoration(_paragraphSpacing, 'paragraph-spacing');
    registerForRestoration(_japaneseOpacity, 'japanese-opacity');
    registerForRestoration(_pageMargin, 'page-margin');
    registerForRestoration(_readingWidth, 'reading-width');
    registerForRestoration(_columnLayoutIndex, 'column-layout');
    registerForRestoration(_orientationIndex, 'orientation-preference');
    registerForRestoration(_textSelectionEnabled, 'text-selection-enabled');
    registerForRestoration(_tapPageTurnEnabled, 'tap-page-turn-enabled');
    registerForRestoration(_oneHandedMode, 'one-handed-mode');

    _anchorBlockId.value ??= widget.initialPosition?.blockId;
    _settings = _settings.copyWith(
      readingMode: ReadingMode.values[_modeIndex.value],
      translationSource: TranslationSource.values[_sourceIndex.value],
      layoutMode: ReaderLayoutMode.values[_layoutIndex.value],
      palette: ReaderPalette.values[_paletteIndex.value],
      fontFamily: ReaderFontFamily.values[_fontFamilyIndex.value],
      bodyBold: _bodyBold.value,
      chineseFontSize: _chineseFontSize.value,
      japaneseFontSize: _japaneseFontSize.value,
      lineHeight: _lineHeight.value,
      paragraphSpacing: _paragraphSpacing.value,
      japaneseOpacity: _japaneseOpacity.value,
      pageMargin: _pageMargin.value,
      readingWidth: _readingWidth.value,
      columnLayout: ReaderColumnLayout.values[_columnLayoutIndex.value],
      orientationPreference:
          ReaderOrientationPreference.values[_orientationIndex.value],
      textSelectionEnabled: _textSelectionEnabled.value,
      tapPageTurnEnabled: _tapPageTurnEnabled.value,
      oneHandedMode: _oneHandedMode.value,
    );
    _scheduleInitialRestore();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _scheduleChromeDismiss();
      return;
    }
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      _chromeDismissTimer?.cancel();
      _readerPointers.clear();
      _clearTapCandidate();
      if (!_restoring) {
        _captureAnchor(updateUi: false);
        widget.onFlushProgress?.call();
      }
    }
  }

  @override
  void didChangeMetrics() {
    if (!mounted || _restoring || _readerIsInteracting) return;
    final view = View.of(context);
    // Insets and repeated platform notifications do not resize the page.
    // Restoring anyway would realign the paragraph and cancel an active drag.
    if (view.physicalSize / view.devicePixelRatio ==
        MediaQuery.sizeOf(context)) {
      return;
    }
    if (_settings.layoutMode == ReaderLayoutMode.scroll) {
      final anchor = _captureVerticalAnchor();
      if (anchor != null) {
        _rebaseVerticalAnchor(
          anchor,
          topPadding:
              view.padding.top / view.devicePixelRatio + _scrollTopMargin,
        );
      }
      return;
    }
    final location = _pageLocationToPreserve();
    if (location == null) return;
    unawaited(
      _restoreAfterLayout(
        location.$1,
        intraBlockOffset: location.$2,
        preserveUserScroll: true,
      ),
    );
  }

  Record? _windowLayout;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final media = MediaQuery.of(context);
    final window = ReaderWindow.of(context);
    final geometry = (
      media.padding.horizontal,
      media.padding.vertical,
      window?.sideSlot?.left,
      window?.fold,
    );
    final previous = _windowLayout;
    _windowLayout = geometry;
    if (previous == null ||
        previous == geometry ||
        _restoring ||
        _preservingDynamicAnchor ||
        _readerIsInteracting) {
      return;
    }
    if (_settings.layoutMode == ReaderLayoutMode.scroll) {
      final anchor = _captureVerticalAnchor();
      if (anchor != null) _rebaseVerticalAnchor(anchor);
    } else {
      final location = _pageLocationToPreserve();
      if (location != null) {
        _trimmedPageLocation = location;
        _settleWindowLayout(null);
      }
    }
  }

  @override
  void dispose() {
    widget.chapterDataSource?.removeChapterUpdateListener(_onChapterUpdated);
    unawaited(_orientationController.reset());
    _windowGeneration += 1;
    _chromeDismissTimer?.cancel();
    _chromeChanges.dispose();
    if (!_restoring) {
      final position = _lastPosition;
      if (position != null) {
        (widget.onExitPosition ?? widget.onPositionChanged)?.call(position);
      }
    }
    WidgetsBinding.instance.removeObserver(this);
    _verticalScrollController.dispose();
    _pageController.dispose();
    _keyboardFocusNode.dispose();
    _anchorBlockId.dispose();
    _modeIndex.dispose();
    _sourceIndex.dispose();
    _layoutIndex.dispose();
    _paletteIndex.dispose();
    _fontFamilyIndex.dispose();
    _bodyBold.dispose();
    _chineseFontSize.dispose();
    _japaneseFontSize.dispose();
    _lineHeight.dispose();
    _paragraphSpacing.dispose();
    _japaneseOpacity.dispose();
    _pageMargin.dispose();
    _readingWidth.dispose();
    _columnLayoutIndex.dispose();
    _orientationIndex.dispose();
    _textSelectionEnabled.dispose();
    _tapPageTurnEnabled.dispose();
    _oneHandedMode.dispose();
    super.dispose();
  }

  ReadingPosition? _resolvePosition(ReadingPosition? requested) {
    if (requested case final initial?) {
      for (final chapter in _loadedChapters) {
        if (chapter.id != initial.chapterId) continue;
        if (chapter.blocks.any((block) => block.id == initial.blockId)) {
          return initial;
        }
        if (chapter.blocks.firstOrNull case final firstBlock?) {
          return ReadingPosition(chapterId: chapter.id, blockId: firstBlock.id);
        }
      }
    }
    for (final chapter in _loadedChapters) {
      if (chapter.blocks.firstOrNull case final firstBlock?) {
        return ReadingPosition(chapterId: chapter.id, blockId: firstBlock.id);
      }
    }
    return null;
  }

  void _scheduleInitialRestore() {
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final blockId = _anchorBlockId.value;
      String? stableId;
      if (widget.startAtChapterTitle && _activeChapterId != null) {
        final chapterStableId = 'chapter:$_activeChapterId';
        if (_itemIndices.containsKey(chapterStableId)) {
          stableId = chapterStableId;
          final chapter = _loadedChapters
              .where((chapter) => chapter.id == _activeChapterId)
              .firstOrNull;
          _anchorBlockId.value = chapter?.blocks.firstOrNull?.id;
        }
      } else if (blockId != null) {
        final blockStableId = 'block:$blockId';
        if (_itemIndices.containsKey(blockStableId)) {
          stableId = blockStableId;
        } else if (widget.initialPosition case final position?) {
          final chapterStableId = 'chapter:${position.chapterId}';
          if (_itemIndices.containsKey(chapterStableId)) {
            stableId = chapterStableId;
            final chapter = _loadedChapters
                .where((chapter) => chapter.id == position.chapterId)
                .firstOrNull;
            _anchorBlockId.value = chapter?.blocks.firstOrNull?.id;
          }
        }
      }
      if (stableId != null) {
        final restoreOffset =
            widget.initialPosition != null &&
                widget.initialPosition!.blockId == blockId
            ? widget.initialPosition!.intraBlockOffset
            : 0;
        if (!await _restoreAfterLayout(
          stableId,
          intraBlockOffset: restoreOffset,
          alignment: widget.startAtChapterTitle ? 0.1 : 0,
        )) {
          return;
        }
        if (!mounted) return;
        final itemIndex = _itemIndices[stableId];
        if (itemIndex != null) {
          final item = _items[itemIndex];
          _activeChapterId = item.chapter.id;
          final block = switch (item) {
            AlignedBlockItem(:final block) => block,
            ChapterBoundaryItem() => item.chapter.blocks.firstOrNull,
          };
          if (block != null) {
            _lastPosition = ReadingPosition(
              chapterId: item.chapter.id,
              blockId: block.id,
              intraBlockOffset: restoreOffset,
            );
          }
        }
      } else if (_verticalScrollController.hasClients) {
        _verticalScrollController.jumpTo(
          _verticalScrollController.position.minScrollExtent,
        );
      }
      if (mounted) {
        setState(() => _restoring = false);
        _refreshChrome();
        _scheduleChromeDismiss();
        if (_pendingChapterUpdates.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => _applyPendingChapterUpdates(),
          );
        }
      }
    });
  }

  Future<bool> _restoreAfterLayout(
    String? stableId, {
    int intraBlockOffset = 0,
    double alignment = 0,
    bool preserveUserScroll = false,
  }) async {
    // ScrollEnd already records the final visible anchor. A resize must not
    // replay an older position after the user has continued reading.
    if (preserveUserScroll && _readerIsInteracting) return false;
    final generation = ++_positioningGeneration;
    _preservingDynamicAnchor = true;
    _waitingForUserScrollAfterJump = true;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || generation != _positioningGeneration) return false;
    // Input clears the wait flag even if its gesture ends before this frame.
    if (preserveUserScroll &&
        (_readerIsInteracting || !_waitingForUserScrollAfterJump)) {
      _preservingDynamicAnchor = false;
      _waitingForUserScrollAfterJump = false;
      _captureAnchor(notify: !_readerIsInteracting);
      return false;
    }
    if (stableId != null) {
      await _jumpToStableId(
        stableId,
        intraBlockOffset: intraBlockOffset,
        alignment: alignment,
        generation: generation,
        preserveUserScroll: preserveUserScroll,
      );
    }
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || generation != _positioningGeneration) return false;
    setState(() {
      _preservingDynamicAnchor = false;
      _restoring = false;
    });
    if (preserveUserScroll && !_waitingForUserScrollAfterJump) {
      _captureAnchor(notify: !_readerIsInteracting);
    }
    return true;
  }

  Future<void> _jumpToStableId(
    String stableId, {
    required int generation,
    int intraBlockOffset = 0,
    double alignment = 0,
    bool preserveUserScroll = false,
  }) async {
    if (!mounted || generation != _positioningGeneration) return;
    final targetIndex = _itemIndices[stableId];
    if (targetIndex == null || !_activeScrollController.hasClients) return;

    final paged = _settings.layoutMode == ReaderLayoutMode.pages;
    final targetAvailable = paged
        ? _pagination?.pageForStableId(stableId, intraBlockOffset) != null
        : _mountedContextFor(stableId) != null;
    if (!targetAvailable) {
      _activeScrollController.jumpTo(0);
      setState(() {
        _verticalCenterId = stableId;
        _windowStart = targetIndex;
        _windowEnd = (targetIndex + _initialWindowItems).clamp(
          _windowStart,
          _items.length,
        );
      });
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || generation != _positioningGeneration) return;
      if (preserveUserScroll &&
          (_readerIsInteracting || !_waitingForUserScrollAfterJump)) {
        return;
      }
    }
    if (paged) {
      final page = _pagination?.pageForStableId(stableId, intraBlockOffset);
      if (page != null && _pageController.hasClients) {
        _pageController.jumpToPage(page);
        await WidgetsBinding.instance.endOfFrame;
      }
      return;
    }
    final targetContext = _mountedContextFor(stableId);
    if (targetContext != null && targetContext.mounted) {
      await Scrollable.ensureVisible(
        targetContext,
        alignment: alignment,
        duration: Duration.zero,
      );
      if (intraBlockOffset > 0 &&
          _settings.layoutMode == ReaderLayoutMode.scroll &&
          _verticalScrollController.hasClients &&
          targetContext.mounted) {
        final box = targetContext.findRenderObject();
        if (box is RenderBox && box.hasSize) {
          final extra = box.size.height * intraBlockOffset / 1000.0;
          final position = _verticalScrollController.position;
          _verticalScrollController.jumpTo(
            (position.pixels + extra).clamp(
              position.minScrollExtent,
              position.maxScrollExtent,
            ),
          );
        }
      }
    }
  }

  Future<void> _extendWindow(ReaderLoadDirection direction) async {
    if (_settings.layoutMode == ReaderLayoutMode.pages &&
        _readerIsInteracting) {
      _pendingPageExpansions.add(direction);
      return;
    }
    final before = direction == ReaderLoadDirection.before;
    final canExpand = before ? _windowStart > 0 : _windowEnd < _items.length;
    if (!canExpand) {
      await _requestAdjacent(direction);
      return;
    }
    final location = _settings.layoutMode == ReaderLayoutMode.pages
        ? _pageLocationToPreserve()
        : null;
    setState(() {
      if (before) {
        _windowStart = math.max(0, _windowStart - _windowExpansionItems);
      } else {
        _windowEnd = math.min(
          _items.length,
          _windowEnd + _windowExpansionItems,
        );
      }
    });
    if (location != null) {
      _trimmedPageLocation = location;
      _settleWindowLayout(null);
    }
  }

  // Apply new page geometry only after the gesture and its snap have settled.
  // Capture the location at that point, not at a fractional page mid-swipe.
  void _schedulePageMaintenance() {
    if (_pageMaintenanceScheduled ||
        (_pendingPageExpansions.isEmpty && _pendingPageWindows.isEmpty)) {
      return;
    }
    _pageMaintenanceScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pageMaintenanceScheduled = false;
      if (!mounted || _readerIsInteracting) return;
      final windows = Map.of(_pendingPageWindows);
      _pendingPageWindows.clear();
      for (final entry in windows.entries) {
        if (entry.key == ReaderLoadDirection.before) {
          _applyPrependedWindow(entry.value.$1, beforeStatus: entry.value.$2);
        } else {
          _applyAppendedWindow(entry.value.$1, afterStatus: entry.value.$2);
        }
      }
      final directions = Set.of(_pendingPageExpansions);
      _pendingPageExpansions.clear();
      for (final direction in directions) {
        unawaited(_extendWindow(direction));
      }
    });
  }

  void _handleScrollMetrics(
    ScrollMetrics metrics, {
    required bool movingTowardBefore,
    required bool movingTowardAfter,
  }) {
    if (_restoring || _preservingDynamicAnchor) return;

    if (movingTowardBefore &&
        metrics.extentBefore < _boundaryTriggerExtent &&
        _beforeLoadError == null) {
      unawaited(_extendWindow(ReaderLoadDirection.before));
    }
    if (movingTowardAfter &&
        metrics.extentAfter < _boundaryTriggerExtent &&
        _afterLoadError == null) {
      unawaited(_extendWindow(ReaderLoadDirection.after));
    }
  }

  Future<void> _requestAdjacent(ReaderLoadDirection direction) async {
    final dataSource = widget.chapterDataSource;
    if (dataSource == null || _loadedChapters.isEmpty) return;
    final isBefore = direction == ReaderLoadDirection.before;
    if (isBefore ? _beforeLoading : _afterLoading) return;
    final status = isBefore ? _beforeBoundary : _afterBoundary;
    if (status != ReaderBoundaryStatus.loadable) return;

    final anchorChapter = isBefore
        ? _loadedChapters.first
        : _loadedChapters.last;
    final requestGeneration = _windowGeneration;
    setState(() {
      if (isBefore) {
        _beforeLoading = true;
        _beforeLoadError = null;
      } else {
        _afterLoading = true;
        _afterLoadError = null;
      }
    });

    try {
      final window = await dataSource.loadAdjacent(
        ReaderAdjacentRequest(
          anchorChapterId: anchorChapter.id,
          direction: direction,
        ),
      );
      if (!mounted || requestGeneration != _windowGeneration) return;
      final incoming = _validatedWindowChapters(
        window,
        adjacentTo: anchorChapter.id,
        direction: direction,
      );
      final loadedIds = _loadedChapters.map((chapter) => chapter.id).toSet();
      final hasNewChapter = incoming.any(
        (chapter) => !loadedIds.contains(chapter.id),
      );
      final resultingStatus = isBefore ? window.before : window.after;
      if (!hasNewChapter && resultingStatus == ReaderBoundaryStatus.loadable) {
        throw StateError('相邻章节服务未返回新内容。');
      }

      if (_settings.layoutMode == ReaderLayoutMode.pages &&
          _readerIsInteracting) {
        _pendingPageWindows[direction] = (incoming, resultingStatus);
      } else if (isBefore) {
        _applyPrependedWindow(incoming, beforeStatus: window.before);
      } else {
        _applyAppendedWindow(incoming, afterStatus: window.after);
      }
    } catch (error) {
      if (!mounted || requestGeneration != _windowGeneration) return;
      setState(() {
        if (isBefore) {
          _beforeLoading = false;
          _beforeLoadError = error;
        } else {
          _afterLoading = false;
          _afterLoadError = error;
        }
      });
    }
  }

  List<NovelChapter> _validatedWindowChapters(
    ReaderChapterWindow window, {
    String? adjacentTo,
    ReaderLoadDirection? direction,
    String? requiredChapterId,
  }) {
    final catalogOrder = _chapterOrder;
    final seen = <String>{};
    for (final chapter in window.chapters) {
      if (!seen.add(chapter.id)) {
        throw StateError('章节窗口包含重复章节：${chapter.id}');
      }
      if (!catalogOrder.containsKey(chapter.id)) {
        throw StateError('章节窗口包含目录外章节：${chapter.id}');
      }
    }
    if (requiredChapterId != null &&
        !window.chapters.any(
          (chapter) =>
              chapter.id == requiredChapterId && chapter.blocks.isNotEmpty,
        )) {
      throw StateError('章节窗口未包含所选章节正文。');
    }
    if (adjacentTo != null && direction != null) {
      final anchorOrder = catalogOrder[adjacentTo];
      if (anchorOrder == null) {
        throw StateError('当前章节不在完整目录中。');
      }
      final existingIds = _loadedChapters.map((chapter) => chapter.id).toSet();
      final newOrders = <int>[];
      for (final chapter in window.chapters) {
        if (existingIds.contains(chapter.id)) continue;
        final chapterOrder = catalogOrder[chapter.id]!;
        newOrders.add(chapterOrder);
        final isOnRequestedSide = direction == ReaderLoadDirection.before
            ? chapterOrder < anchorOrder
            : chapterOrder > anchorOrder;
        if (!isOnRequestedSide) {
          throw StateError('相邻章节服务返回了错误方向的章节。');
        }
      }
      if (newOrders.isNotEmpty) {
        newOrders.sort();
        final expectedAdjacent = direction == ReaderLoadDirection.before
            ? anchorOrder - 1
            : anchorOrder + 1;
        if (!newOrders.contains(expectedAdjacent)) {
          throw StateError('相邻章节窗口跳过了紧邻章节。');
        }
        for (var index = 1; index < newOrders.length; index++) {
          if (newOrders[index] != newOrders[index - 1] + 1) {
            throw StateError('相邻章节窗口不连续。');
          }
        }
      }
    }
    return List.of(window.chapters);
  }

  void _mergeLoadedChapters(List<NovelChapter> incoming) {
    final byId = {
      for (final chapter in _loadedChapters) chapter.id: chapter,
      for (final chapter in incoming) chapter.id: chapter,
    };
    _loadedChapters = byId.values.toList();
    _rebuildStream();
  }

  void _applyAppendedWindow(
    List<NovelChapter> incoming, {
    required ReaderBoundaryStatus afterStatus,
  }) {
    final oldItemCount = _items.length;
    final oldWindowEnd = _windowEnd;
    setState(() {
      _mergeLoadedChapters(incoming);
      final addedItems = (_items.length - oldItemCount).clamp(0, _items.length);
      _windowEnd = (oldWindowEnd + addedItems).clamp(
        _windowStart,
        _items.length,
      );
      _afterBoundary = afterStatus;
      _afterLoading = false;
      _afterLoadError = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _trimLoadedWindow());
  }

  void _applyPrependedWindow(
    List<NovelChapter> incoming, {
    required ReaderBoundaryStatus beforeStatus,
  }) {
    final location = _settings.layoutMode == ReaderLayoutMode.pages
        ? _pageLocationToPreserve()
        : null;
    final firstId = _items[_windowStart].stableId;
    final lastId = _items[_windowEnd - 1].stableId;
    setState(() {
      _mergeLoadedChapters(incoming);
      _windowStart = (_itemIndices[firstId]! - _windowLeadInItems).clamp(
        0,
        _items.length,
      );
      _windowEnd = _itemIndices[lastId]! + 1;
      _beforeBoundary = beforeStatus;
      _beforeLoading = false;
      _beforeLoadError = null;
    });
    // Rebase pages in the same layout that installs the expanded window.
    if (location != null) {
      _trimmedPageLocation = location;
      _settleWindowLayout(null);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _trimLoadedWindow());
  }

  void _trimLoadedWindow() {
    if (!mounted ||
        widget.chapterDataSource == null ||
        _loadedChapters.length <= _maximumLoadedChapters ||
        _restoring ||
        _preservingDynamicAnchor ||
        _selectionActive ||
        _beforeLoading ||
        _afterLoading ||
        !_activeScrollController.hasClients ||
        _activeScrollController.position.isScrollingNotifier.value) {
      return;
    }
    final position = _lastPosition;
    if (position == null) return;
    final chapterIndex = _loadedChapters.indexWhere(
      (chapter) => chapter.id == position.chapterId,
    );
    if (chapterIndex < 0) return;
    final start = math.max(0, chapterIndex - 2);
    final end = math.min(_loadedChapters.length, chapterIndex + 4);
    final paged = _settings.layoutMode == ReaderLayoutMode.pages;
    final pageLocation = paged ? _pageLocationToPreserve() : null;
    (String, double)? verticalAnchor;
    var originId = 'block:${position.blockId}';
    if (!paged) {
      final anchor = _mountedContextFor(originId)?.findRenderObject();
      final viewport = _viewportKey.currentContext?.findRenderObject();
      if (anchor is! RenderBox ||
          !anchor.hasSize ||
          viewport is! RenderBox ||
          !viewport.hasSize) {
        return;
      }
      // Keep the mounted reading cache on the same side of the sliver origin,
      // so a trim can move keyed children instead of remounting visible text.
      final retainedIds = {
        for (final chapter in _loadedChapters.sublist(start, end)) chapter.id,
      };
      var originBox = anchor;
      var originIndex = _itemIndices[originId]!;
      for (final entry in _mountedItemContexts.entries) {
        final index = _itemIndices[entry.key];
        if (index == null ||
            index >= originIndex ||
            !entry.value.mounted ||
            !retainedIds.contains(_items[index].chapter.id)) {
          continue;
        }
        final candidate = entry.value.findRenderObject();
        if (candidate is RenderBox && candidate.hasSize) {
          originId = entry.key;
          originIndex = index;
          originBox = candidate;
        }
      }
      final anchorTop =
          originBox.localToGlobal(Offset.zero).dy -
          viewport.localToGlobal(Offset.zero).dy;
      verticalAnchor = (originId, anchorTop);
    } else if (pageLocation == null) {
      return;
    }
    final firstId = _windowStart < _items.length
        ? _items[_windowStart].stableId
        : null;
    final lastId = _windowEnd > 0 && _windowEnd <= _items.length
        ? _items[_windowEnd - 1].stableId
        : null;
    setState(() {
      _preservingDynamicAnchor = true;
      if (start > 0) _beforeBoundary = ReaderBoundaryStatus.loadable;
      if (end < _loadedChapters.length) {
        _afterBoundary = ReaderBoundaryStatus.loadable;
      }
      _loadedChapters = _loadedChapters.sublist(start, end);
      _rebuildStream();
      _windowStart = (_itemIndices[firstId] ?? 0).clamp(0, _items.length);
      final rawEnd = (_itemIndices[lastId] ?? (_items.length - 1)) + 1;
      _windowEnd = rawEnd.clamp(_windowStart, _items.length);
      _trimmedPageLocation = pageLocation;
    });
    if (verticalAnchor != null) {
      _rebaseVerticalAnchor(verticalAnchor);
    } else {
      _settleWindowLayout(null);
    }
  }

  void _settleWindowLayout(double? verticalOffset) {
    final generation = ++_positioningGeneration;
    _preservingDynamicAnchor = true;
    // Rebase the sliver origin and scroll offset together, before the next
    // paint. Hold until layout updates the scroll bounds; never stop a fling.
    ScrollHoldController? hold;
    if (verticalOffset != null) {
      _verticalScrollController.jumpTo(verticalOffset);
      hold = _verticalScrollController.position.hold(() {});
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _positioningGeneration) return;
      // A fresh gesture may already have replaced the temporary hold.
      if (!_activeScrollController.hasClients ||
          !_activeScrollController.position.isScrollingNotifier.value) {
        hold?.cancel();
      }
      _preservingDynamicAnchor = false;
      if (!_restoring && !_waitingForUserScrollAfterJump) {
        _captureAnchor(notify: false);
      }
    });
  }

  // Layout maintenance uses screen geometry, never the rounded reading
  // progress. Prefer the visible paragraph starting nearest the viewport top.
  (String, double)? _captureVerticalAnchor() {
    if (_restoring || _settings.layoutMode != ReaderLayoutMode.scroll) {
      return null;
    }
    final viewport = _viewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return null;
    final viewportTop = viewport.localToGlobal(Offset.zero).dy;
    var firstIndex = _items.length;
    var nearestDistance = double.infinity;
    (String, double)? anchor;
    for (final entry in _mountedItemContexts.entries) {
      final index = _itemIndices[entry.key];
      if (index == null || !entry.value.mounted) {
        continue;
      }
      final box = entry.value.findRenderObject();
      if (box is! RenderBox || !box.hasSize) continue;
      final top = box.localToGlobal(Offset.zero).dy - viewportTop;
      if (top >= viewport.size.height || top + box.size.height <= 0) continue;
      final distance = top.abs();
      if (distance > nearestDistance ||
          (distance == nearestDistance && index >= firstIndex)) {
        continue;
      }
      firstIndex = index;
      nearestDistance = distance;
      anchor = (entry.key, top);
    }
    return anchor;
  }

  double get _scrollTopMargin =>
      ReaderWindow.of(context)?.sideSlot == null ? 88 : _settings.pageMargin;

  void _rebaseVerticalAnchor((String, double) anchor, {double? topPadding}) {
    setState(() => _verticalCenterId = anchor.$1);
    _settleWindowLayout(
      (topPadding ?? MediaQuery.paddingOf(context).top + _scrollTopMargin) -
          anchor.$2,
    );
  }

  ReadingPosition? _positionToPreserve() {
    if (!_restoring &&
        !_waitingForUserScrollAfterJump &&
        !_preservingDynamicAnchor) {
      _captureAnchor(notify: false, updateUi: false);
    }
    return _lastPosition;
  }

  (String, int)? _pageLocationToPreserve() {
    if (_trimmedPageLocation != null) return _trimmedPageLocation;
    if (_restoring || _preservingDynamicAnchor) {
      final position = _lastPosition;
      return position == null
          ? null
          : ('block:${position.blockId}', position.intraBlockOffset);
    }
    final page = _currentHorizontalPage;
    if (page == null) return null;
    // A title-only page must stay on its title, not the first body block
    // represented by its persisted reading position.
    for (final entry in page.entries) {
      final stableId = _pagination!.items[entry.readerItemIndex]?.stableId;
      if (stableId != null) {
        return (stableId, entry.fragment?.intraBlockOffset ?? 0);
      }
    }
    return null;
  }

  void _scheduleAnchorCapture({required bool publish}) {
    _publishScheduledAnchor |= publish;
    if (_anchorCaptureScheduled) return;
    _anchorCaptureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _anchorCaptureScheduled = false;
      final notify = _publishScheduledAnchor;
      _publishScheduledAnchor = false;
      if (!mounted ||
          _restoring ||
          _waitingForUserScrollAfterJump ||
          _preservingDynamicAnchor) {
        return;
      }
      _captureAnchor(notify: notify);
      if (notify) _trimLoadedWindow();
    });
  }

  AlignedBlockItem? _captureAnchor({bool notify = true, bool updateUi = true}) {
    if (_settings.layoutMode == ReaderLayoutMode.pages) {
      return _captureHorizontalAnchor(notify: notify, updateUi: updateUi);
    }
    final viewportContext = _viewportKey.currentContext;
    if (viewportContext == null) return null;
    final viewportBox = viewportContext.findRenderObject();
    if (viewportBox is! RenderBox || !viewportBox.hasSize) return null;

    final viewportOrigin = viewportBox.localToGlobal(Offset.zero);
    final viewportStart = viewportOrigin.dy;
    final viewportExtent = viewportBox.size.height;
    final viewportEnd = viewportStart + viewportExtent;
    AlignedBlockItem? firstSubstantiallyVisible;
    AlignedBlockItem? nearestVisible;
    var nearestLeadingEdge = double.infinity;

    var firstVisibleIndex = _items.length;
    var nearestIndex = _items.length;
    for (final entry in _mountedItemContexts.entries) {
      final index = _itemIndices[entry.key];
      if (index == null || !entry.value.mounted) continue;
      final item = _items[index];
      if (item is! AlignedBlockItem) continue;
      final renderObject = entry.value.findRenderObject();
      if (renderObject is! RenderBox || !renderObject.hasSize) continue;
      final itemOrigin = renderObject.localToGlobal(Offset.zero);
      final itemStart = itemOrigin.dy;
      final itemExtent = renderObject.size.height;
      final itemEnd = itemStart + itemExtent;
      final visibleExtent =
          (itemEnd.clamp(viewportStart, viewportEnd) -
                  itemStart.clamp(viewportStart, viewportEnd))
              .clamp(0.0, itemExtent);
      if (visibleExtent <= 0) continue;

      final distanceFromLeadingEdge = (itemStart - viewportStart).abs();
      if (distanceFromLeadingEdge < nearestLeadingEdge ||
          (distanceFromLeadingEdge == nearestLeadingEdge &&
              index < nearestIndex)) {
        nearestIndex = index;
        nearestLeadingEdge = distanceFromLeadingEdge;
        nearestVisible = item;
      }
      if (index < firstVisibleIndex && visibleExtent >= itemExtent * 0.35) {
        firstVisibleIndex = index;
        firstSubstantiallyVisible = item;
      }
    }

    final anchor = firstSubstantiallyVisible ?? nearestVisible;
    if (anchor == null) return null;
    var intraBlockOffset = 0;
    final anchorContext = _mountedContextFor(anchor.stableId);
    final anchorBox = anchorContext?.findRenderObject();
    if (anchorBox is RenderBox &&
        anchorBox.hasSize &&
        anchorBox.size.height > 0) {
      final top = anchorBox.localToGlobal(Offset.zero).dy;
      final pixelsIntoBlock = (viewportStart - top).clamp(
        0.0,
        anchorBox.size.height,
      );
      intraBlockOffset = (pixelsIntoBlock / anchorBox.size.height * 1000)
          .round()
          .clamp(0, 1000);
    }
    final position = ReadingPosition(
      chapterId: anchor.chapter.id,
      blockId: anchor.block.id,
      intraBlockOffset: intraBlockOffset,
    );
    _recordPosition(position, notify: notify, updateUi: updateUi);
    return anchor;
  }

  ReaderHorizontalPage? get _currentHorizontalPage {
    final pages = _pagination?.pages ?? const [];
    if (pages.isEmpty || !_pageController.hasClients) return null;
    final pageIndex = (_pageController.page?.round() ?? 0).clamp(
      0,
      pages.length - 1,
    );
    return pages[pageIndex];
  }

  AlignedBlockItem? _captureHorizontalAnchor({
    required bool notify,
    required bool updateUi,
  }) {
    final page = _currentHorizontalPage;
    if (page == null) return null;
    final anchor = page.anchor;
    if (anchor == null) return null;
    final position = ReadingPosition(
      chapterId: anchor.chapter.id,
      blockId: anchor.block.id,
      intraBlockOffset: page.anchorIntraBlockOffset,
    );
    _recordPosition(position, notify: notify, updateUi: updateUi);
    return anchor;
  }

  void _recordPosition(
    ReadingPosition position, {
    bool notify = true,
    bool updateUi = true,
  }) {
    final changed = _lastPosition != position;
    _anchorBlockId.value = position.blockId;
    _lastPosition = position;
    _activeChapterId = position.chapterId;
    if (changed && updateUi) _refreshChrome();
    // Scroll updates observe the viewport; only completed user actions publish
    // progress. Compare with the last publication, not the last observation.
    if (notify && _lastReportedPosition != position) {
      _lastReportedPosition = position;
      widget.onPositionChanged?.call(position);
    }
  }

  Future<void> _applySettings(
    ReaderSettings settings, {
    ThemeMode? themeMode,
    bool notify = true,
  }) async {
    final layoutChanged = settings.layoutMode != _settings.layoutMode;
    final sourceChanged =
        settings.translationSource != _settings.translationSource;
    final reflow =
        layoutChanged ||
        _textLayoutKey(settings) != _textLayoutKey(_settings) ||
        settings.textSelectionEnabled != _settings.textSelectionEnabled;
    if (reflow) _pageTurnGeneration += 1;
    final position = reflow ? _positionToPreserve() : null;
    final pageLocation =
        reflow &&
            !layoutChanged &&
            _settings.layoutMode == ReaderLayoutMode.pages
        ? _pageLocationToPreserve()
        : null;
    final anchor = reflow && !layoutChanged ? _captureVerticalAnchor() : null;
    final restore = reflow && anchor == null;
    final orientationChanged =
        settings.orientationPreference != _settings.orientationPreference;
    final showSkeletonRestore = restore && (notify || layoutChanged);
    setState(() {
      _settings = settings;
      if (restore) {
        _waitingForUserScrollAfterJump = true;
        if (showSkeletonRestore) _restoring = true;
      }
      if (!settings.textSelectionEnabled) _selectionActive = false;
      if (notify) {
        _modeIndex.value = settings.readingMode.index;
        _sourceIndex.value = settings.translationSource.index;
        _layoutIndex.value = settings.layoutMode.index;
        _paletteIndex.value = settings.palette.index;
        _fontFamilyIndex.value = settings.fontFamily.index;
        _bodyBold.value = settings.bodyBold;
        _chineseFontSize.value = settings.chineseFontSize;
        _japaneseFontSize.value = settings.japaneseFontSize;
        _lineHeight.value = settings.lineHeight;
        _paragraphSpacing.value = settings.paragraphSpacing;
        _japaneseOpacity.value = settings.japaneseOpacity;
        _pageMargin.value = settings.pageMargin;
        _readingWidth.value = settings.readingWidth;
        _columnLayoutIndex.value = settings.columnLayout.index;
        _orientationIndex.value = settings.orientationPreference.index;
        _textSelectionEnabled.value = settings.textSelectionEnabled;
        _tapPageTurnEnabled.value = settings.tapPageTurnEnabled;
        _oneHandedMode.value = settings.oneHandedMode;
      }
    });
    _refreshChrome();
    if (anchor != null) _rebaseVerticalAnchor(anchor);
    final restoration = restore
        ? _restoreAfterLayout(
            pageLocation?.$1 ??
                (position == null ? null : 'block:${position.blockId}'),
            intraBlockOffset:
                pageLocation?.$2 ?? position?.intraBlockOffset ?? 0,
          )
        : null;
    if (notify && orientationChanged) {
      unawaited(_orientationController.apply(settings.orientationPreference));
    }
    if (themeMode != null && themeMode != widget.themeMode) {
      widget.onThemeModeChanged(themeMode);
    }
    if (notify) widget.onSettingsChanged?.call(settings);
    if (restoration != null) await restoration;
    if (notify && sourceChanged && mounted) {
      widget.chapterDataSource?.onTranslationSourceChanged?.call(
        settings.translationSource,
      );
    }
  }

  // The same geometry inputs govern reflow and the measured page cache.
  Record _textLayoutKey(ReaderSettings settings) => (
    settings.readingMode,
    settings.translationSource,
    settings.fontFamily,
    settings.bodyBold,
    settings.chineseFontSize,
    settings.japaneseFontSize,
    settings.lineHeight,
    settings.paragraphSpacing,
    settings.pageMargin,
    settings.readingWidth,
    settings.columnLayout,
  );

  void _handlePointerDown(PointerDownEvent event) {
    _pageTurnGeneration += 1;
    _readerPointers.add(event.pointer);
    _waitingForUserScrollAfterJump = false;
    if (!_keyboardFocusNode.hasFocus) _keyboardFocusNode.requestFocus();
    if (_selectionActive) return;
    if (_activeScrollController.hasClients &&
        _activeScrollController.position.isScrollingNotifier.value) {
      return;
    }
    if (_tapPointer != null) return;
    _tapPointer = event.pointer;
    _tapOrigin = event.position;
    _tapStartedAt = DateTime.now();
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (event.pointer == _tapPointer &&
        _tapOrigin != null &&
        (event.position - _tapOrigin!).distance >= 12) {
      _clearTapCandidate();
    }
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    _readerPointers.remove(event.pointer);
    _schedulePageMaintenance();
    if (event.pointer == _tapPointer) {
      _clearTapCandidate();
    }
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent && event.scrollDelta != Offset.zero) {
      _pageTurnGeneration += 1;
      _waitingForUserScrollAfterJump = false;
    }
  }

  void _handlePointerUp(PointerUpEvent event) {
    _readerPointers.remove(event.pointer);
    _schedulePageMaintenance();
    if (event.pointer != _tapPointer ||
        _tapOrigin == null ||
        _tapStartedAt == null) {
      return;
    }
    final travel = (event.position - _tapOrigin!).distance;
    final elapsed = DateTime.now().difference(_tapStartedAt!);
    final isTap = travel < 12 && elapsed < const Duration(milliseconds: 450);
    _clearTapCandidate();
    if (isTap) {
      _handleReadingTap(event.localPosition);
    }
  }

  void _clearTapCandidate() {
    _tapPointer = null;
    _tapOrigin = null;
    _tapStartedAt = null;
  }

  void _handleSelectionChanged(SelectedContent? content) {
    _selectionActive = content?.plainText.isNotEmpty ?? false;
    if (_selectionActive) _clearTapCandidate();
  }

  void _handleReadingTap(Offset point) {
    if (_chromeVisible) {
      _hideChrome();
      return;
    }
    final viewport = _viewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return;
    final size = viewport.size;
    final inHorizontalCenter =
        point.dx >= size.width * 0.25 && point.dx <= size.width * 0.75;
    if (inHorizontalCenter) {
      _showChrome();
      return;
    }
    if (!_settings.tapPageTurnEnabled) return;
    unawaited(
      _turnPage(
        !_settings.oneHandedMode && point.dx < size.width * 0.25
            ? ReaderLoadDirection.before
            : ReaderLoadDirection.after,
      ),
    );
  }

  void _handleKeyEvent(KeyEvent event) {
    if (!mounted || _selectionActive) return;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return;
    }
    final direction = readerNavigationDirectionForKey(
      event.logicalKey,
      _settings.layoutMode,
    );
    if (direction == null) return;
    unawaited(_turnPage(direction));
  }

  Future<void> _turnPage(ReaderLoadDirection direction) async {
    if (_turningPage || _restoring || !_activeScrollController.hasClients) {
      return;
    }
    final navigationGeneration = _windowGeneration;
    final turnGeneration = ++_pageTurnGeneration;
    final controller = _activeScrollController;
    var position = controller.position;
    final forward = direction == ReaderLoadDirection.after;
    final atAvailableEdge = forward
        ? position.extentAfter <= 1
        : position.extentBefore <= 1;
    if (atAvailableEdge) {
      // Loading must not hold the short animation lock. The user can navigate
      // elsewhere while a chapter request is in flight.
      await _extendWindow(direction);
      if (!mounted ||
          navigationGeneration != _windowGeneration ||
          turnGeneration != _pageTurnGeneration) {
        return;
      }
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted ||
          navigationGeneration != _windowGeneration ||
          turnGeneration != _pageTurnGeneration ||
          !controller.hasClients) {
        return;
      }
      position = controller.position;
    }
    _waitingForUserScrollAfterJump = false;
    _turningPage = true;
    try {
      _hideChrome();
      if (_settings.layoutMode == ReaderLayoutMode.pages) {
        final currentPage = _pageController.page?.round() ?? 0;
        final lastPage = position.viewportDimension <= 0
            ? 0
            : (position.maxScrollExtent / position.viewportDimension).round();
        final targetPage = (currentPage + (forward ? 1 : -1)).clamp(
          0,
          lastPage,
        );
        if (targetPage == currentPage) return;
        await _pageController.animateToPage(
          targetPage,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        );
      } else {
        final overlap = (position.viewportDimension * 0.08).clamp(40.0, 72.0);
        final step = (position.viewportDimension - overlap).clamp(
          120.0,
          position.viewportDimension,
        );
        final target = (position.pixels + (forward ? step : -step)).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if ((target - position.pixels).abs() < 0.5) return;
        await _verticalScrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        );
      }
    } finally {
      _turningPage = false;
    }
  }

  void _showChrome() {
    if (!_chromeVisible) {
      _chromeVisible = true;
      _chromeChanges.value++;
    }
    _scheduleChromeDismiss();
  }

  void _hideChrome() {
    _chromeDismissTimer?.cancel();
    if (_chromeVisible && mounted) {
      _chromeVisible = false;
      _chromeChanges.value++;
    }
  }

  void _refreshChrome() {
    if (_chromeVisible) _chromeChanges.value++;
  }

  void _scheduleChromeDismiss() {
    _chromeDismissTimer?.cancel();
    if (!mounted ||
        !_chromeVisible ||
        _restoring ||
        MediaQuery.accessibleNavigationOf(context)) {
      return;
    }
    _chromeDismissTimer = Timer(_chromeAutoHideDelay, _hideChrome);
  }

  void _handleReaderScroll(ScrollNotification notification) {
    final userScrollStarted =
        notification is ScrollStartNotification &&
            notification.dragDetails != null ||
        notification is UserScrollNotification &&
            notification.direction != ScrollDirection.idle;
    if (userScrollStarted) {
      _pageTurnGeneration += 1;
      // The new gesture owns progress, including a swipe that finishes before
      // an automatic layout's next-frame cleanup.
      _preservingDynamicAnchor = false;
      _hideChrome();
    }
  }

  void _runChromeAction(VoidCallback action) {
    _scheduleChromeDismiss();
    action();
  }

  bool _modalSheetOpen = false;

  Future<void> _openSidePanel(Future<void> Function() open) async {
    if (_modalSheetOpen) return;
    _modalSheetOpen = true;
    _chromeDismissTimer?.cancel();
    try {
      await open();
    } finally {
      _modalSheetOpen = false;
      if (mounted) _scheduleChromeDismiss();
    }
  }

  void _openCatalogIndex(int index) {
    final catalog = _chapterCatalog;
    if (index < 0 || index >= catalog.length) return;
    _scheduleChromeDismiss();
    unawaited(_openCatalogEntry(catalog[index]));
  }

  Future<void> _showCatalog() async {
    final target = await showModalBottomSheet<ReaderNavigationTarget>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => ReaderChapterCatalogSheet(
        catalog: _chapterCatalog,
        activeChapterId: _activeChapterId,
        loadedChapterIds: _loadedChapters
            .where((chapter) => chapter.blocks.isNotEmpty)
            .map((chapter) => chapter.id)
            .toSet(),
        loadedChapters: _loadedChapters,
        bookmarks: _bookmarkPositions.values.toList(growable: false),
        settings: _settings,
        onBookmarkRemoved: (position) => _setBookmark(position, false),
      ),
    );
    if (target == null || !mounted) return;
    await _openCatalogEntry(target.chapter, position: target.position);
  }

  Future<void> _openCatalogEntry(
    ReaderChapterCatalogEntry entry, {
    ReadingPosition? position,
  }) async {
    if (_catalogLoading) return;
    _pendingPageWindows.clear();
    _pendingPageExpansions.clear();
    _positioningGeneration += 1;
    _preservingDynamicAnchor = false;
    _restoring = false;
    final loadedChapter = _loadedChapters
        .where((chapter) => chapter.id == entry.id && chapter.blocks.isNotEmpty)
        .firstOrNull;
    if (loadedChapter != null) {
      final navigationGeneration = ++_windowGeneration;
      setState(() {
        _beforeLoading = false;
        _afterLoading = false;
        _beforeLoadError = null;
        _afterLoadError = null;
        _catalogLoadError = null;
        _catalogRetryEntry = null;
      });
      await _jumpToLoadedPosition(
        loadedChapter,
        position,
        navigationGeneration: navigationGeneration,
      );
      return;
    }
    final dataSource = widget.chapterDataSource;
    if (dataSource == null) {
      setState(() {
        _catalogLoading = false;
        _catalogRetryEntry = entry;
        _catalogLoadError = StateError('该章节正文当前不可用。');
      });
      return;
    }
    final requestGeneration = ++_windowGeneration;
    setState(() {
      _beforeLoading = false;
      _afterLoading = false;
      _beforeLoadError = null;
      _afterLoadError = null;
      _catalogLoading = true;
      _catalogLoadError = null;
      _catalogRetryEntry = entry;
    });
    try {
      final window = await dataSource.loadAround(entry.id);
      if (!mounted || requestGeneration != _windowGeneration) return;
      final chapters = _validatedWindowChapters(
        window,
        requiredChapterId: entry.id,
      );
      setState(() {
        _loadedChapters = chapters;
        _rebuildStream();
        final targetIndex = _itemIndices['chapter:${entry.id}'] ?? 0;
        _verticalCenterId = _items[targetIndex].stableId;
        _windowStart = (targetIndex - _jumpLeadInItems).clamp(0, _items.length);
        _windowEnd = (targetIndex + _initialWindowItems).clamp(
          _windowStart,
          _items.length,
        );
        _beforeBoundary = window.before;
        _afterBoundary = window.after;
        _beforeLoadError = null;
        _afterLoadError = null;
        _beforeLoading = false;
        _afterLoading = false;
        _catalogLoading = false;
        _catalogLoadError = null;
        _catalogRetryEntry = null;
      });
      final selected = _loadedChapters
          .where((chapter) => chapter.id == entry.id)
          .first;
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || requestGeneration != _windowGeneration) return;
      await _jumpToLoadedPosition(
        selected,
        position,
        navigationGeneration: requestGeneration,
      );
    } catch (error) {
      if (!mounted || requestGeneration != _windowGeneration) return;
      setState(() {
        _catalogLoading = false;
        _catalogLoadError = error;
        _catalogRetryEntry = entry;
      });
    }
  }

  Future<void> _jumpToLoadedPosition(
    NovelChapter chapter,
    ReadingPosition? requested, {
    required int navigationGeneration,
  }) async {
    final requestedBlock = requested?.chapterId == chapter.id
        ? chapter.blocks
              .where((block) => block.id == requested!.blockId)
              .firstOrNull
        : null;
    final targetBlock = requestedBlock ?? chapter.blocks.firstOrNull;
    setState(() {
      _restoring = true;
      _activeChapterId = chapter.id;
      if (targetBlock != null) {
        _recordPosition(
          ReadingPosition(
            chapterId: chapter.id,
            blockId: targetBlock.id,
            intraBlockOffset: requestedBlock == null
                ? 0
                : requested!.intraBlockOffset,
          ),
          notify: false,
          updateUi: false,
        );
      }
    });
    await _restoreAfterLayout(
      requestedBlock == null
          ? 'chapter:${chapter.id}'
          : 'block:${requestedBlock.id}',
      intraBlockOffset: requestedBlock == null
          ? 0
          : requested!.intraBlockOffset,
      alignment: requestedBlock == null ? 0.16 : 0,
    );
    if (!mounted || navigationGeneration != _windowGeneration) return;
    // A content refresh may redo the layout, but preserves this navigation's
    // semantic target. Only a newer navigation supersedes its progress.
    if (_lastPosition case final position?) {
      _recordPosition(position);
      // Explicit chapter/bookmark navigation is a durable restore point,
      // unlike a burst of short page-turn animations.
      widget.onFlushProgress?.call();
    }
    _refreshChrome();
  }

  void _dismissCatalogError() {
    setState(() {
      _catalogLoadError = null;
      _catalogRetryEntry = null;
    });
  }

  Future<void> _showTranslationSources() async {
    final source = await showModalBottomSheet<TranslationSource>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => ReaderTranslationSourceSheet(
        selectedSource: _settings.translationSource,
      ),
    );
    if (source != null && source != _settings.translationSource && mounted) {
      await _applySettings(_settings.copyWith(translationSource: source));
    }
  }

  Future<void> _showSettings() async {
    final originalSettings = _settings;
    final result = await showModalBottomSheet<ReaderSettings>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => ReaderSettingsSheet(
        settings: _settings,
        onPreview: (settings) {
          unawaited(_applySettings(settings, notify: false));
        },
      ),
    );
    if (!mounted) return;
    if (result == null) {
      await _applySettings(originalSettings, notify: false);
      return;
    }
    await _applySettings(result);
  }

  void _toggleMode() {
    final nextMode = _settings.readingMode == ReadingMode.chineseJapanese
        ? ReadingMode.chineseOnly
        : ReadingMode.chineseJapanese;
    unawaited(_applySettings(_settings.copyWith(readingMode: nextMode)));
  }

  void _toggleBookmark() {
    final anchor = _captureAnchor();
    if (anchor == null) return;
    final position = ReadingPosition(
      chapterId: anchor.chapter.id,
      blockId: anchor.block.id,
    );
    final bookmarked = !_bookmarks.contains(anchor.block.id);
    _setBookmark(position, bookmarked);
  }

  void _setBookmark(ReadingPosition position, bool bookmarked) {
    setState(() {
      if (bookmarked) {
        _bookmarks.add(position.blockId);
        _bookmarkPositions[position.blockId] = position;
      } else {
        _bookmarks.remove(position.blockId);
        _bookmarkPositions.remove(position.blockId);
      }
    });
    _refreshChrome();
    widget.onBookmarkChanged?.call(position, bookmarked);
  }

  int get _readerItemCount =>
      _windowEnd -
      _windowStart +
      (_windowStart == 0 ? 1 : 0) +
      (_windowEnd == _items.length ? 1 : 0);

  int? _streamIndexForReaderItem(int index) {
    final showBeforeBoundary = _windowStart == 0;
    if (showBeforeBoundary && index == 0) return null;
    final streamIndex = index - (showBeforeBoundary ? 1 : 0);
    if (streamIndex >= _windowEnd - _windowStart) return null;
    return _windowStart + streamIndex;
  }

  Widget _buildReaderItem(BuildContext context, int index, Color foreground) {
    final showBeforeBoundary = _windowStart == 0;
    if (showBeforeBoundary && index == 0) {
      return ReaderAvailabilityBoundary(
        key: const ValueKey('reader-availability-before'),
        direction: ReaderLoadDirection.before,
        status: _beforeBoundary,
        loading: _beforeLoading,
        error: _beforeLoadError,
        onRetry: () => unawaited(_requestAdjacent(ReaderLoadDirection.before)),
      );
    }
    final streamIndex = index - (showBeforeBoundary ? 1 : 0);
    if (streamIndex >= _windowEnd - _windowStart) {
      return ReaderAvailabilityBoundary(
        key: const ValueKey('reader-availability-after'),
        direction: ReaderLoadDirection.after,
        status: _afterBoundary,
        loading: _afterLoading,
        error: _afterLoadError,
        onRetry: () => unawaited(_requestAdjacent(ReaderLoadDirection.after)),
      );
    }
    final item = _items[_windowStart + streamIndex];
    final bookmarked =
        item is AlignedBlockItem && _bookmarks.contains(item.block.id);
    final inputs = (item.chapter, _settings, foreground, bookmarked);
    final cached = _itemWidgets[item.stableId];
    if (cached?.$1 == inputs) return cached!.$2;
    final child = switch (item) {
      ChapterBoundaryItem() => ReaderChapterBoundary(
        key: ValueKey(item.stableId),
        item: item,
        itemKey: _itemKeys[item.stableId]!,
        settings: _settings,
        foreground: foreground,
      ),
      AlignedBlockItem() => ReaderAlignedBlockView(
        key: ValueKey(item.stableId),
        item: item,
        settings: _settings,
        foreground: foreground,
        bookmarked: bookmarked,
        onMounted: (itemContext) {
          _registerMountedItem(item.stableId, itemContext);
        },
        onUnmounted: (itemContext) {
          _unregisterMountedItem(item.stableId, itemContext);
        },
      ),
    };
    _itemWidgets[item.stableId] = (inputs, child);
    return child;
  }

  int? _readerIndexForKey(Key key) {
    if (key == const ValueKey('reader-availability-before')) {
      return _windowStart == 0 ? 0 : null;
    }
    if (key == const ValueKey('reader-availability-after')) {
      return _windowEnd == _items.length ? _readerItemCount - 1 : null;
    }
    if (key is! ValueKey<String>) return null;
    final index = _itemIndices[key.value];
    if (index == null || index < _windowStart || index >= _windowEnd) {
      return null;
    }
    return index - _windowStart + (_windowStart == 0 ? 1 : 0);
  }

  Widget _buildVerticalReader(Color foreground) {
    final maxStreamIndex = _windowEnd > _windowStart
        ? _windowEnd - 1
        : _windowStart;
    final centerStreamIndex = (_itemIndices[_verticalCenterId] ?? _windowStart)
        .clamp(_windowStart, maxStreamIndex);
    _verticalCenterId = _items.elementAtOrNull(centerStreamIndex)?.stableId;
    final centerIndex =
        centerStreamIndex - _windowStart + (_windowStart == 0 ? 1 : 0);
    final topPadding = MediaQuery.paddingOf(context).top + _scrollTopMargin;
    return LayoutBuilder(
      builder: (context, constraints) => CustomScrollView(
        controller: _verticalScrollController,
        physics: const ClampingScrollPhysics(),
        scrollCacheExtent: const ScrollCacheExtent.viewport(2),
        // Keep the same semantic origin while earlier items grow upwards.
        // A lazy list's estimated maxScrollExtent is not a prepend distance.
        center: _verticalCenterKey,
        anchor: (topPadding / constraints.maxHeight).clamp(0.0, 1.0),
        slivers: [
          SliverPadding(
            padding: EdgeInsets.only(top: topPadding),
            sliver: SliverList.builder(
              addAutomaticKeepAlives: false,
              addSemanticIndexes: false,
              itemCount: centerIndex,
              findChildIndexCallback: (key) {
                final index = _readerIndexForKey(key);
                return index != null && index < centerIndex
                    ? centerIndex - index - 1
                    : null;
              },
              itemBuilder: (context, index) => _buildReaderItem(
                context,
                centerIndex - index - 1,
                foreground,
              ),
            ),
          ),
          SliverPadding(
            key: _verticalCenterKey,
            padding: EdgeInsets.only(
              bottom:
                  MediaQuery.paddingOf(context).bottom +
                  (ReaderWindow.of(context)?.sideSlot == null
                      ? 164
                      : _settings.pageMargin),
            ),
            sliver: SliverList.builder(
              addAutomaticKeepAlives: false,
              addSemanticIndexes: false,
              itemCount: _readerItemCount - centerIndex,
              findChildIndexCallback: (key) {
                final index = _readerIndexForKey(key);
                return index != null && index >= centerIndex
                    ? index - centerIndex
                    : null;
              },
              itemBuilder: (context, index) =>
                  _buildReaderItem(context, centerIndex + index, foreground),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHorizontalReader(Color foreground) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final mediaPadding = MediaQuery.paddingOf(context);
        // Page content should use the book surface, not permanently reserve
        // the transient chrome's full footprint. The chrome overlays pages
        // while visible and disappears during reading.
        final window = ReaderWindow.of(context);
        final gap = window?.columnGap ?? 28.0;
        final verticalMargin = window?.sideSlot == null
            ? 44.0
            : _settings.pageMargin;
        final topPadding = mediaPadding.top + verticalMargin;
        final bottomPadding = mediaPadding.bottom + verticalMargin;
        final availableHeight = math.max(
          1.0,
          constraints.maxHeight - topPadding - bottomPadding,
        );
        final textScaler = MediaQuery.textScalerOf(context);
        final baseTextStyle = DefaultTextStyle.of(context).style;
        final paginationKey = (
          _items,
          _windowStart,
          _windowEnd,
          _readerItemCount,
          _textLayoutKey(_settings),
          textScaler,
          baseTextStyle,
          constraints.maxWidth,
          availableHeight,
          gap,
          _trimmedPageLocation,
        );
        final pagination = _paginationKey == paginationKey
            ? _pagination!
            : ReaderPagination.compose(
                items: [
                  for (var index = 0; index < _readerItemCount; index++)
                    if (_streamIndexForReaderItem(index)
                        case final streamIndex?)
                      _items[streamIndex]
                    else
                      null,
                ],
                settings: _settings,
                textScaler: textScaler,
                baseTextStyle: baseTextStyle,
                viewportWidth: constraints.maxWidth,
                availableHeight: availableHeight,
                columnGap: gap,
                pageBreakBefore: _trimmedPageLocation,
              );
        _pagination = pagination;
        _paginationKey = paginationKey;
        if (_trimmedPageLocation case final location?) {
          _trimmedPageLocation = null;
          final page = pagination.pageForStableId(location.$1, location.$2);
          if (page != null && _pageController.hasClients) {
            _pageController.jumpToPage(page);
          }
        }
        final pages = pagination.pages;
        return PageView.builder(
          key: const ValueKey('reader-horizontal-pages'),
          controller: _pageController,
          scrollDirection: Axis.horizontal,
          physics: const PageScrollPhysics(parent: ClampingScrollPhysics()),
          // Offscreen pages contain selectable paragraphs too. Build them on
          // demand so the active SelectionArea tracks only the visible page.
          allowImplicitScrolling: false,
          itemCount: pages.length,
          itemBuilder: (context, pageIndex) {
            final page = pages[pageIndex];
            return Padding(
              padding: EdgeInsets.only(top: topPadding, bottom: bottomPadding),
              child: ClipRect(
                key: ValueKey('reader-horizontal-page-$pageIndex'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final entry in page.entries)
                      _buildHorizontalEntry(
                        context,
                        entry,
                        foreground,
                        constraints.maxWidth,
                        availableHeight,
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildHorizontalEntry(
    BuildContext context,
    ReaderHorizontalEntry entry,
    Color foreground,
    double viewportWidth,
    double availableHeight,
  ) {
    final fragment = entry.fragment;
    Widget? fragmentChild;
    if (fragment != null) {
      final streamIndex = _streamIndexForReaderItem(entry.readerItemIndex);
      final item = streamIndex == null ? null : _items[streamIndex];
      if (item is AlignedBlockItem) {
        fragmentChild = ReaderHorizontalBlockFragmentView(
          key: ValueKey(
            'block-${item.block.id}-horizontal-fragment-${fragment.index}',
          ),
          item: item,
          fragment: fragment,
          settings: _settings,
          foreground: foreground,
          bookmarked: _bookmarks.contains(item.block.id),
        );
      }
    }
    final child =
        fragmentChild ??
        _buildReaderItem(context, entry.readerItemIndex, foreground);
    if (!entry.scaleToFit) return child;
    return SizedBox(
      height: availableHeight,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.topCenter,
        child: SizedBox(width: viewportWidth, child: child),
      ),
    );
  }

  Widget _buildReaderChrome(
    BuildContext chromeContext,
    Color chrome,
    Color foreground,
  ) {
    NovelChapter? currentChapter;
    for (final chapter in _loadedChapters) {
      if (chapter.id == _activeChapterId) {
        currentChapter = chapter;
        break;
      }
    }
    if (currentChapter == null && _loadedChapters.isNotEmpty) {
      currentChapter = _loadedChapters.first;
    }
    final currentBookmark =
        _anchorBlockId.value != null &&
        _bookmarks.contains(_anchorBlockId.value);
    final catalog = _chapterCatalog;
    final currentCatalogIndex = _chapterOrder[currentChapter?.id] ?? -1;
    var chapterProgress = 0.0;
    if (currentChapter != null && currentChapter.blocks.isNotEmpty) {
      final blockIndex = currentChapter.blocks.indexWhere(
        (block) => block.id == _lastPosition?.blockId,
      );
      if (blockIndex >= 0) {
        final intraBlock = (_lastPosition?.intraBlockOffset ?? 0) / 1000;
        chapterProgress =
            ((blockIndex + intraBlock) / currentChapter.blocks.length).clamp(
              0.0,
              1.0,
            );
      }
    }

    final slot = ReaderWindow.of(chromeContext)?.sideSlot;
    if (slot != null) {
      if (!_chromeVisible) return const SizedBox.shrink();
      return Stack(
        children: [
          ReaderSideTools(
            slot: slot,
            onMenuOpened: () => _chromeDismissTimer?.cancel(),
            onMenuClosed: _scheduleChromeDismiss,
            background: chrome,
            foreground: foreground,
            actions: [
              (
                label: '返回',
                icon: Icons.arrow_back,
                invoke: () => Navigator.maybePop(context),
              ),
              (
                label: '目录',
                icon: Icons.toc,
                invoke: () => _openSidePanel(_showCatalog),
              ),
              (
                label: _settings.readingMode == ReadingMode.chineseOnly
                    ? '显示中日对照'
                    : '只看中文',
                icon: Icons.translate,
                invoke: () => _runChromeAction(_toggleMode),
              ),
            ],
            overflow: [
              (
                label: currentBookmark ? '移除书签' : '添加书签',
                icon: Icons.bookmark_outline,
                invoke: _toggleBookmark,
              ),
              (
                label: '译文来源 · ${_settings.translationSource.label}',
                icon: Icons.translate,
                invoke: () => _openSidePanel(_showTranslationSources),
              ),
              (
                label: '阅读外观',
                icon: Icons.text_fields,
                invoke: () => _openSidePanel(_showSettings),
              ),
              if (currentCatalogIndex > 0)
                (
                  label: '上一章',
                  icon: Icons.skip_previous,
                  invoke: () => _openCatalogIndex(currentCatalogIndex - 1),
                ),
              if (currentCatalogIndex >= 0 &&
                  currentCatalogIndex < catalog.length - 1)
                (
                  label: '下一章',
                  icon: Icons.skip_next,
                  invoke: () => _openCatalogIndex(currentCatalogIndex + 1),
                ),
              if (catalog.isNotEmpty)
                (
                  label: '阅读进度',
                  icon: Icons.menu_book,
                  invoke: () async {
                    _chromeDismissTimer?.cancel();
                    final index = await showReaderProgress(
                      context,
                      title: widget.novel.chineseTitle,
                      value: math.max(0, currentCatalogIndex).toDouble(),
                      maximum: (catalog.length - 1).toDouble(),
                      divisions: catalog.length - 1,
                      label: (value) =>
                          '第 ${value.round() + 1} 章 · ${catalog[value.round()].chineseTitle}',
                    );
                    if (mounted) _scheduleChromeDismiss();
                    if (mounted && index != null) {
                      _openCatalogIndex(index.round());
                    }
                  },
                ),
            ],
          ),
        ],
      );
    }
    return Stack(
      children: [
        ReaderTopChrome(
          visible: _chromeVisible,
          title: widget.novel.chineseTitle,
          chapterTitle: currentChapter?.chineseTitle ?? '',
          onBack: () => Navigator.maybePop(context),
          background: chrome,
          foreground: foreground,
        ),
        ReaderBottomChrome(
          visible: _chromeVisible,
          mode: _settings.readingMode,
          source: _settings.translationSource,
          bookmarked: currentBookmark,
          catalog: catalog,
          activeChapterIndex: currentCatalogIndex < 0 ? 0 : currentCatalogIndex,
          chapterProgress: chapterProgress,
          onChapterSelected: _openCatalogIndex,
          onCatalog: () => unawaited(_openSidePanel(_showCatalog)),
          onMode: () => _runChromeAction(_toggleMode),
          onSource: () => unawaited(_openSidePanel(_showTranslationSources)),
          onSettings: () => unawaited(_openSidePanel(_showSettings)),
          onBookmark: () => _runChromeAction(_toggleBookmark),
          background: chrome,
          foreground: foreground,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final readerColors = ReaderPaletteColors.resolve(
      _settings.palette,
      theme.brightness,
    );
    final readerBackground = readerColors.background;
    final foreground = readerColors.foreground;
    final readerStream = KeyedSubtree(
      key: const ValueKey('reader-stream'),
      child: SizedBox.expand(
        key: _viewportKey,
        child: RepaintBoundary(
          key: const ValueKey('reader-scroll-repaint-boundary'),
          child: _settings.layoutMode == ReaderLayoutMode.pages
              ? _buildHorizontalReader(foreground)
              : _buildVerticalReader(foreground),
        ),
      ),
    );

    final media = MediaQuery.of(context);
    final window = ReaderWindow.of(context);
    final centered = window?.readingInsets(media, centerOnFold: true);
    final alignColumns =
        centered != null &&
        _settings.readingMode == ReadingMode.chineseJapanese &&
        usesReaderParallelColumns(
          _settings,
          media.size.width - centered.horizontal,
          media.textScaler,
          window!.columnGap,
        );
    final insets =
        window?.readingInsets(media, centerOnFold: alignColumns) ??
        EdgeInsets.only(left: media.padding.left, right: media.padding.right);
    final bookWidth = math.max(1.0, media.size.width - insets.horizontal);
    final reader = KeyboardListener(
      key: const ValueKey('reader-keyboard-navigation'),
      focusNode: _keyboardFocusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: Scaffold(
        backgroundColor: readerBackground,
        body: Stack(
          children: [
            Positioned.fill(
              left: insets.left,
              right: insets.right,
              child: MediaQuery(
                data: media.copyWith(
                  size: Size(bookWidth, media.size.height),
                  padding: media.padding.copyWith(left: 0, right: 0),
                ),
                child: Semantics(
                  label: _settings.layoutMode == ReaderLayoutMode.pages
                      ? '分页阅读区域'
                      : '滚动阅读区域',
                  onIncrease: () =>
                      unawaited(_turnPage(ReaderLoadDirection.after)),
                  onDecrease: () =>
                      unawaited(_turnPage(ReaderLoadDirection.before)),
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (notification) {
                      final expectedAxis =
                          _settings.layoutMode == ReaderLayoutMode.pages
                          ? Axis.horizontal
                          : Axis.vertical;
                      if (notification.metrics.axis != expectedAxis) {
                        return false;
                      }
                      // A restored or catalog-selected window intentionally
                      // starts close to its semantic anchor. Do not prepend
                      // older items merely because the reader continues
                      // forward from that position.
                      final movingTowardBefore = switch (notification) {
                        ScrollUpdateNotification(:final scrollDelta) =>
                          (scrollDelta ?? 0) < 0,
                        OverscrollNotification(:final overscroll) =>
                          overscroll < 0,
                        _ => false,
                      };
                      final movingTowardAfter = switch (notification) {
                        ScrollUpdateNotification(:final scrollDelta) =>
                          (scrollDelta ?? 0) > 0,
                        OverscrollNotification(:final overscroll) =>
                          overscroll > 0,
                        _ => false,
                      };
                      _handleScrollMetrics(
                        notification.metrics,
                        movingTowardBefore: movingTowardBefore,
                        movingTowardAfter: movingTowardAfter,
                      );
                      _handleReaderScroll(notification);
                      if (notification is ScrollEndNotification) {
                        _schedulePageMaintenance();
                      }
                      if (!_restoring &&
                          !_waitingForUserScrollAfterJump &&
                          !_preservingDynamicAnchor &&
                          (notification is ScrollEndNotification ||
                              (notification is ScrollUpdateNotification &&
                                  (_chromeVisible ||
                                      _settings.layoutMode ==
                                          ReaderLayoutMode.pages)))) {
                        _scheduleAnchorCapture(
                          publish: notification is ScrollEndNotification,
                        );
                      }
                      if (notification is ScrollEndNotification &&
                          _pendingChapterUpdates.isNotEmpty) {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          _applyPendingChapterUpdates();
                        });
                      }
                      return false;
                    },
                    child: _settings.textSelectionEnabled
                        ? SelectionArea(
                            key: const ValueKey('reader-selection-area'),
                            onSelectionChanged: _handleSelectionChanged,
                            child: readerStream,
                          )
                        : readerStream,
                  ),
                ),
              ),
            ),
            // Observe the touch before Scrollable holds an active fling. An
            // ancestor Listener runs after that hold and sees an idle scroll.
            // Translucent hit testing still delivers the touch to the reader.
            Positioned.fill(
              left: insets.left,
              right: insets.right,
              child: Listener(
                key: const ValueKey('reader-center-tap-area'),
                behavior: HitTestBehavior.translucent,
                onPointerDown: _handlePointerDown,
                onPointerMove: _handlePointerMove,
                onPointerUp: _handlePointerUp,
                onPointerCancel: _handlePointerCancel,
                onPointerSignal: _handlePointerSignal,
              ),
            ),
            _readerChrome,
            if (_catalogLoading || _catalogLoadError != null)
              ReaderCatalogLoadOverlay(
                loading: _catalogLoading,
                error: _catalogLoadError,
                chapter: _catalogRetryEntry,
                onDismiss: _dismissCatalogError,
                onRetry: _catalogRetryEntry == null
                    ? null
                    : () => unawaited(_openCatalogEntry(_catalogRetryEntry!)),
              ),
            if (_restoring)
              Positioned.fill(
                child: ColoredBox(
                  key: const ValueKey('reader-restoring'),
                  color: readerBackground,
                  child: const ReaderSkeleton(),
                ),
              ),
          ],
        ),
      ),
    );
    return ReaderVolumeKeys(
      onPrevious: () {
        if (!_selectionActive) unawaited(_turnPage(ReaderLoadDirection.before));
      },
      onNext: () {
        if (!_selectionActive) unawaited(_turnPage(ReaderLoadDirection.after));
      },
      child: reader,
    );
  }
}
