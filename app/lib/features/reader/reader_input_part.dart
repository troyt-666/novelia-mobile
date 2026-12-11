part of 'reader_screen.dart';

extension _ReaderInputAndSettings on _ReaderScreenState {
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
    _updateState(() {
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
}
