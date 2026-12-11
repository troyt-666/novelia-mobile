part of 'reader_screen.dart';

extension _ReaderSheetsAndNavigation on _ReaderScreenState {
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
      _updateState(() {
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
      _updateState(() {
        _catalogLoading = false;
        _catalogRetryEntry = entry;
        _catalogLoadError = StateError('该章节正文当前不可用。');
      });
      return;
    }
    final requestGeneration = ++_windowGeneration;
    _updateState(() {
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
      _updateState(() {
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
      _updateState(() {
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
    _updateState(() {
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
    _updateState(() {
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
    _updateState(() {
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
}
