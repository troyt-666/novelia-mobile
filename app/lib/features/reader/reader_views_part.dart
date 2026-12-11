part of 'reader_screen.dart';

extension _ReaderViews on _ReaderScreenState {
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
}
