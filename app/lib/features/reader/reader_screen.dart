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


part 'reader_input_part.dart';
part 'reader_sheets_part.dart';
part 'reader_views_part.dart';
part 'reader_window_part.dart';

const _boundaryTriggerExtent = 640.0;
const _initialWindowItems = 128;
const _windowExpansionItems = 96;
const _jumpLeadInItems = 2;
const _windowLeadInItems = 24;
const _maximumLoadedChapters = 8;
const _chromeAutoHideDelay = Duration(seconds: 4);
const _verticalCenterKey = ValueKey('reader-scroll-center');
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

  Record? _windowLayout;
  bool _modalSheetOpen = false;

  void _updateState(VoidCallback fn) => setState(fn);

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
    widget.chapterDataSource?.dispose();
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
