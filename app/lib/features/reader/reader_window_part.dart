part of 'reader_screen.dart';

extension _ReaderWindowManagement on _ReaderScreenState {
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
    _updateState(() {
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
        _updateState(() => _restoring = false);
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
    _updateState(() {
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
      _updateState(() {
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
    _updateState(() {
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
    _updateState(() {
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
      _updateState(() {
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
    _updateState(() {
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
    _updateState(() {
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
    _updateState(() {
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
    _updateState(() => _verticalCenterId = anchor.$1);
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
}
