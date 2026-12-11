import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'app/app_account_actions.dart';
import 'app/app_download_manager.dart';
import 'app/app_reader_launcher.dart';
import 'app/app_runtime.dart';
import 'core/account/account_models.dart';
import 'core/account/account_session_controller.dart';
import 'core/account/remote_history_sync.dart';
import 'core/database/local_state_repository.dart';
import 'core/database/reader_progress_writer.dart';
import 'core/database/sqlite_offline_repository.dart';
import 'core/layout/reader_window.dart';
import 'core/model/reader_models.dart';
import 'core/platform/app_update.dart';
import 'core/platform/app_update_installer.dart';
import 'core/platform/app_version.dart';
import 'core/platform/external_link_launcher.dart';
import 'features/account/remote_list_snapshots.dart';
import 'features/backup/backup_screen.dart';
import 'features/discover/catalog_models.dart';
import 'features/reader/reader_screen.dart';
import 'features/shell/local_library_snapshot.dart';
import 'features/shell/novelia_shell.dart';
import 'features/shell/shell_view_models.dart';
import 'features/wenku/wenku_epub_store.dart';
import 'gateway/novelia/novelia_account_gateway.dart';
import 'gateway/novelia/novelia_catalog_controller.dart';
import 'gateway/novelia/novelia_content_coordinator.dart';
import 'gateway/novelia/novelia_domain_adapter.dart';
import 'gateway/novelia/novelia_download_coordinator.dart';
import 'gateway/novelia/novelia_gateway.dart';
import 'gateway/novelia/novelia_reader_cache.dart';
import 'gateway/novelia/novelia_wenku_gateway.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final runtime = await NoveliaAppRuntime.open();
    runApp(
      NoveliaReaderApp(
        appVersion: runtime.appVersion,
        repository: runtime.repository,
        initialLibrarySnapshot: runtime.initialLibrarySnapshot,
        readerCacheLoader: runtime.readerCacheLoader,
        librarySnapshotLoader: runtime.librarySnapshotLoader,
        accountSessionController: runtime.accountSessionController,
        accountGateway: runtime.accountGateway,
        contentCoordinator: runtime.contentCoordinator,
        wenkuGateway: runtime.wenkuGateway,
        wenkuStore: runtime.wenkuStore,
        downloadCoordinator: runtime.downloadCoordinator,
        externalLinkLauncher: runtime.externalLinkLauncher,
        updateChecker: runtime.updateChecker,
        updateInstaller: runtime.updateInstaller,
        closeRepositoryOnDispose: true,
        onRuntimeDispose: runtime.dispose,
      ),
    );
  } on Object {
    runApp(const _DatabaseUnavailableApp());
  }
}

class NoveliaReaderApp extends StatefulWidget {
  const NoveliaReaderApp({
    required this.repository,
    required this.contentCoordinator,
    this.initialLibrarySnapshot,
    this.librarySnapshotLoader,
    this.readerCacheLoader,
    this.appVersion = const AppVersion.unavailable(),
    this.wenkuGateway,
    this.wenkuStore,
    this.downloadCoordinator,
    this.accountSessionController,
    this.accountGateway,
    this.externalLinkLauncher,
    this.updateChecker,
    this.updateInstaller,
    this.catalogQuery = const NoveliaCatalogQuery(),
    this.onRuntimeDispose,
    this.closeRepositoryOnDispose = false,
    super.key,
  });

  final SqliteOfflineRepository repository;

  /// Production supplies an initial worker snapshot and an asynchronous loader.
  /// Embedded/in-memory fixtures can use the synchronous repository fallback.
  final LocalLibrarySnapshot? initialLibrarySnapshot;
  final LibrarySnapshotLoader? librarySnapshotLoader;
  final NoveliaReaderCacheLoader? readerCacheLoader;
  final AppVersion appVersion;
  final NoveliaContentCoordinator contentCoordinator;
  final NoveliaWenkuGateway? wenkuGateway;
  final WenkuEpubStore? wenkuStore;
  final NoveliaDownloadCoordinator? downloadCoordinator;
  final AccountSessionController? accountSessionController;
  final NoveliaAccountGateway? accountGateway;
  final ExternalLinkLauncher? externalLinkLauncher;
  final AppUpdateChecker? updateChecker;
  final AppUpdateInstaller? updateInstaller;
  final NoveliaCatalogQuery catalogQuery;
  final VoidCallback? onRuntimeDispose;
  final bool closeRepositoryOnDispose;

  @override
  State<NoveliaReaderApp> createState() => _NoveliaReaderAppState();
}

class _NoveliaReaderAppState extends State<NoveliaReaderApp>
    with WidgetsBindingObserver {
  late LocalLibrarySnapshot _library;
  bool _readerOpen = false;
  bool _libraryDirty = false;
  int _libraryGeneration = 0;
  Future<void>? _libraryRefresh;
  late ThemeMode _themeMode;
  late ReaderSettings _readerSettings;
  late int _cacheLimitBytes;
  late int _initialDestination;
  late List<String> _initialRecentSearches;
  var _localDataRevision = 0;
  List<WenkuDownloadedEpub> _wenkuDownloads = const [];
  bool _repairingWenku = false;
  late String? _initialReaderNovelId;
  late ReadingPosition? _initialReaderPosition;
  bool _hasMountedShell = false;
  late final NoveliaCatalogController _feeds;
  late final NoveliaAccountActions _accountActions;
  late final NoveliaReaderLauncher _readerLauncher;
  late final NoveliaAppDownloadManager _downloadManager;
  List<CatalogNovel> get _catalogNovels => _feeds.catalog.novels;
  CatalogCriteria get _catalogCriteria => _feeds.criteria;
  var _currentDestination = 0;
  var _remoteFavorites = const RemoteFavoritesViewModel.unavailable();
  late final RemoteHistorySync _historySync;
  late final ReaderProgressWriter _progressWriter;
  RemoteListSnapshots get _remoteLists => RemoteListSnapshots(_repository);

  SqliteOfflineRepository get _repository => widget.repository;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _progressWriter = ReaderProgressWriter(
      savePosition: _repository.saveReaderPosition,
      saveExitPosition: (progress) =>
          _repository.saveReaderPosition(progress, restoreRoute: false),
      onError: (error, _) => debugPrint('Reading progress save failed: $error'),
    );
    _historySync = RemoteHistorySync(
      repository: _repository,
      sessionController: widget.accountSessionController,
      gateway: widget.accountGateway,
    );
    _accountActions = NoveliaAccountActions(
      repository: _repository,
      remoteLists: _remoteLists,
      accountGateway: widget.accountGateway,
      sessionController: widget.accountSessionController,
      onFavoritesChanged: (favorites) {
        if (!mounted) return;
        setState(() => _remoteFavorites = favorites);
      },
    );
    _readerLauncher = NoveliaReaderLauncher(
      repository: _repository,
      contentCoordinator: widget.contentCoordinator,
      readerCacheLoader: widget.readerCacheLoader,
      isSavedNovel: (novelId) => _library.novelIds.contains(novelId),
      cacheLimitBytes: () => _cacheLimitBytes,
      translationSource: () => _readerSettings.translationSource,
      onRememberDetails: (loaded) {
        if (mounted) _feeds.rememberDetails(loaded);
      },
    );
    _downloadManager = NoveliaAppDownloadManager(
      repository: _repository,
      downloadCoordinator: widget.downloadCoordinator,
      isMounted: () => mounted,
      translationSource: () => _readerSettings.translationSource,
      onRefreshLibrary: _refreshLibrary,
      onFlushLibrary: () => _flushLibrary(force: true),
      currentDownloads: () => _library.downloads,
      onResumeCompleted: () {
        if (mounted && _libraryDirty) _refreshLibrary();
      },
    );

    widget.accountSessionController?.addListener(_accountSessionChanged);
    if (widget.accountSessionController != null) {
      unawaited(widget.accountSessionController!.restore());
    }
    final settings = _repository.appSettings();
    _readerSettings = settings?.readerSettings ?? const ReaderSettings();
    _themeMode = _themeModeFromPreference(
      settings?.themePreference ?? ThemePreference.system,
    );
    _cacheLimitBytes = settings?.cacheLimitBytes ?? defaultAppCacheLimitBytes;
    _initialRecentSearches = _repository.recentSearches();

    final route = _repository.lastRoute();
    _initialDestination = _destinationForRoute(route?.routeName);
    _currentDestination = _initialDestination;
    final restoreReader = route?.routeName == '/reader';
    _readerOpen = restoreReader;
    _initialReaderNovelId = restoreReader ? route?.novelId : null;
    _initialReaderPosition = restoreReader ? route?.position : null;

    if (widget.initialLibrarySnapshot == null) {
      _repository.evictCacheTo(maxBytes: _cacheLimitBytes);
    }
    _feeds = NoveliaCatalogController(
      contentCoordinator: widget.contentCoordinator,
      baseQuery: widget.catalogQuery,
      initialNovels: _readerLauncher.restoreCachedCatalog(),
      canAccessRestrictedContent: () =>
          widget.accountSessionController?.snapshot.isSignedIn == true,
      onContentChanged: (novels) {
        if (novels.any((novel) => _library.novelIds.contains(novel.id))) {
          _refreshLibrary();
        }
      },
    );
    _library =
        widget.initialLibrarySnapshot ??
        LocalLibrarySnapshot.load(_repository, knownNovels: _catalogNovels);
    _remoteFavorites = _remoteLists.folders;
    unawaited(_feeds.refreshCatalog());
    unawaited(_feeds.refreshRecentlyUpdated());
    unawaited(_feeds.refreshMostClicked());
    unawaited(_downloadManager.resumeDownloadIntents());
    unawaited(_refreshWenku(repair: true));
  }

  @override
  void dispose() {
    _progressWriter.dispose();
    WidgetsBinding.instance.removeObserver(this);
    widget.accountSessionController?.removeListener(_accountSessionChanged);
    _feeds.dispose();
    _historySync.dispose();
    widget.onRuntimeDispose?.call();
    if (widget.closeRepositoryOnDispose) _repository.close();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    unawaited(_refreshWenku(repair: true));
    // Search owns its current query, loaded pages and scroll position until
    // the reader explicitly changes the search criteria.
    unawaited(_feeds.refreshRecentlyUpdated());
    unawaited(_feeds.refreshMostClicked());
    if (widget.downloadCoordinator != null) {
      unawaited(_downloadManager.resumeDownloadIntents());
    }
    if (widget.accountSessionController?.snapshot.status ==
        AccountSessionStatus.unavailable) {
      unawaited(widget.accountSessionController!.retry());
    } else if (widget.accountSessionController?.snapshot.isSignedIn == true) {
      unawaited(_accountActions.refreshFavoriteFolders());
      unawaited(_historySync.flush());
    }
  }

  Future<void> _refreshWenku({bool repair = false}) async {
    final store = widget.wenkuStore;
    if (store == null) return;
    try {
      final downloads = await store.listDownloads();
      if (!mounted) return;
      setState(() => _wenkuDownloads = downloads);
      if (!repair || _repairingWenku) return;
      _repairingWenku = true;
      try {
        for (final download in downloads.where((d) => d.missingImages > 0)) {
          if (!mounted) return;
          final complete = await store.repairImages(download);
          final latest = await store.listDownloads();
          if (mounted) setState(() => _wenkuDownloads = latest);
          if (!complete) break;
        }
      } finally {
        _repairingWenku = false;
      }
    } on Object {
      // A failed background repair never prevents local reading.
    }
  }

  void _accountSessionChanged() {
    if (!mounted) return;
    final session = widget.accountSessionController?.snapshot;
    _historySync.updateSession(session);
    if (session?.isSignedIn == true) {
      unawaited(_accountActions.refreshFavoriteFolders());
      unawaited(_historySync.flush());
    } else {
      _accountActions.resetForSignedOut();
    }
    if (_catalogCriteria.contentLevel != CatalogContentLevel.general) {
      unawaited(_feeds.refreshCatalog(criteria: _catalogCriteria));
    }
    _refreshLibrary();
  }

  void _setThemeMode(ThemeMode mode) {
    if (mode != _themeMode) setState(() => _themeMode = mode);
    _saveSettings();
  }

  void _setReaderSettings(ReaderSettings settings) {
    _readerSettings = settings;
    _saveSettings();
  }

  void _saveSettings() {
    _repository.saveAppSettings(
      LocalAppSettings(
        readerSettings: _readerSettings,
        themePreference: _preferenceFromThemeMode(_themeMode),
        cacheLimitBytes: _cacheLimitBytes,
        updatedAt: DateTime.now().toUtc(),
      ),
    );
  }

  void _setCacheLimit(int bytes) {
    if (bytes == _cacheLimitBytes) return;
    _cacheLimitBytes = bytes;
    _saveSettings();
    _repository.evictCacheTo(maxBytes: bytes);
    _refreshLibrary();
  }

  Future<int> _clearReadingCache() async {
    final removed = _repository.evictCacheTo(maxBytes: 0);
    _refreshLibrary();
    return removed.length;
  }

  void _saveTopLevelRoute(int destination) {
    _progressWriter.flush();
    _currentDestination = destination;
    if (destination == 2) unawaited(_accountActions.refreshFavoriteFolders());
    _repository.saveLastRoute(
      LastRouteState(
        routeName: _routeForDestination(destination),
        updatedAt: DateTime.now().toUtc(),
      ),
    );
    _refreshLibrary(force: true);
  }

  void _saveReaderPosition(
    ReaderNovel novel,
    ReadingPosition position, {
    bool syncRemoteHistory = true,
    bool immediately = false,
  }) {
    final now = DateTime.now().toUtc();
    final progress = LocalReadingProgress(
      novelId: novel.id,
      position: position,
      updatedAt: now,
    );
    if (immediately) {
      _progressWriter.saveNow(progress);
    } else {
      _progressWriter.schedule(progress);
    }
    if (syncRemoteHistory) _historySync.record(novel, position, now);
  }

  void _saveProgressOnly(
    ReaderNovel novel,
    ReadingPosition position, [
    DateTime? savedAt,
  ]) {
    final now = savedAt ?? DateTime.now().toUtc();
    _progressWriter.finish(
      LocalReadingProgress(
        novelId: novel.id,
        position: position,
        updatedAt: now,
      ),
    );
  }

  void _saveBookmark(
    ReaderNovel novel,
    ReadingPosition position,
    bool bookmarked,
  ) {
    final id = _bookmarkId(novel.id, position);
    if (!bookmarked) {
      _repository.removeBookmark(id);
      return;
    }
    _repository.saveBookmark(
      LocalBookmark(
        id: id,
        novelId: novel.id,
        position: position,
        createdAt: DateTime.now().toUtc(),
      ),
    );
  }

  Future<AppUpdateCheck> _checkForUpdate() =>
      widget.updateChecker!.check(widget.appVersion);

  Future<LocalLibrarySnapshot> _loadLibrarySnapshot() {
    final loader = widget.librarySnapshotLoader;
    return loader != null
        ? loader(_catalogNovels)
        : Future.sync(
            () => LocalLibrarySnapshot.load(
              _repository,
              knownNovels: _catalogNovels,
            ),
          );
  }

  bool get _canRefreshLibrary =>
      !_readerOpen && (!_downloadManager.isResuming || _currentDestination == 2);

  void _refreshLibrary({bool force = false}) {
    if (!mounted) return;
    _libraryDirty = true;
    _libraryGeneration++;
    if (!force && !_canRefreshLibrary) return;
    unawaited(
      _flushLibrary(force: force).catchError((Object error) {
        // Retain the last usable shelf and retry on the next invalidation.
        debugPrint('Library refresh failed: $error');
      }),
    );
  }

  Future<void> _flushLibrary({bool force = false}) {
    if (!mounted ||
        _readerOpen ||
        !_libraryDirty ||
        (!force && !_canRefreshLibrary)) {
      return Future.value();
    }
    final active = _libraryRefresh;
    if (active != null) {
      return force ? active.then((_) => _flushLibrary(force: true)) : active;
    }
    late final Future<void> refresh;
    refresh = _readDirtyLibrary(force: force).whenComplete(() {
      if (identical(_libraryRefresh, refresh)) _libraryRefresh = null;
    });
    _libraryRefresh = refresh;
    return refresh;
  }

  Future<void> _readDirtyLibrary({required bool force}) async {
    while (mounted &&
        !_readerOpen &&
        _libraryDirty &&
        (force || _canRefreshLibrary)) {
      final generation = _libraryGeneration;
      final snapshot = await _loadLibrarySnapshot();
      if (!mounted) return;
      if (_readerOpen) return;
      // A write after this read began invalidates its result. Never replace a
      // newer progress/deletion with an older background projection.
      if (generation != _libraryGeneration) continue;
      if (!force && !_canRefreshLibrary) return;
      setState(() {
        _library = snapshot;
        _libraryDirty = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'JFZ Reader',
      builder: (_, child) => ReaderWindowHost(child: child!),
      debugShowCheckedModeBanner: false,
      restorationScopeId: 'jfzreader-app',
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      themeMode: _themeMode,
      theme: _theme(Brightness.light),
      darkTheme: _theme(Brightness.dark),
      home: ListenableBuilder(
        listenable: _feeds.catalog,
        builder: (context, child) {
          // Wait only before the first mount. Later feed refreshes can omit
          // the restored novel while its reader route is still loading.
          // Replacing the shell then would invalidate that route's callbacks.
          if (!_hasMountedShell &&
              _initialReaderNovelId != null &&
              !_library.continuedReads.any(
                (row) => row.novel.id == _initialReaderNovelId,
              ) &&
              !_library.downloads.any(
                (row) => row.novel.id == _initialReaderNovelId,
              ) &&
              _feeds.catalog.loading &&
              !_catalogNovels.any(
                (novel) => novel.id == _initialReaderNovelId,
              )) {
            return Scaffold(
              key: const ValueKey('reader-restore-placeholder'),
              body: Center(
                child: Semantics(
                  label: '正在恢复阅读位置',
                  child: SizedBox.square(
                    dimension: 28,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                ),
              ),
            );
          }
          _hasMountedShell = true;
          return child!;
        },
        child: NoveliaShell(
          backupPageBuilder: (_) => BackupScreen(
            repository: _repository,
            wenkuStore: widget.wenkuStore,
            onImported: _handleBackupImported,
          ),
          localDataRevision: _localDataRevision,
          catalogController: _feeds,
          wenkuGateway: widget.wenkuGateway,
          wenkuStore: widget.wenkuStore,
          wenkuDownloads: _wenkuDownloads,
          onWenkuChanged: _refreshWenku,
          appVersion: widget.appVersion,
          continuedReads: _library.continuedReads,
          protectedDownloads: _library.downloads,
          bookmarks: _library.bookmarks,
          remoteFavorites: _remoteFavorites,
          remoteListSnapshots: _remoteLists,
          favoriteFolderLoader: widget.accountGateway == null
              ? null
              : _accountActions.loadFavoriteFolderPage,
          readingHistoryLoader: widget.accountGateway == null
              ? null
              : _accountActions.loadReadingHistoryPage,
          accountSession:
              widget.accountSessionController?.snapshot ??
              const AccountSessionSnapshot.signedOut(),
          onAccountLogin: widget.accountSessionController == null
              ? null
              : ({required username, required password}) => widget
                    .accountSessionController!
                    .login(username: username, password: password),
          onAccountLogout: widget.accountSessionController?.logout,
          onLoginRequested: widget.accountSessionController?.retry,
          onHostedAccountHelp: widget.externalLinkLauncher == null
              ? null
              : () => widget.externalLinkLauncher!.open(
                  Uri.parse('https://auth.novelia.cc/?app=n'),
                ),
          onReleasesRequested: widget.externalLinkLauncher == null
              ? null
              : () => widget.externalLinkLauncher!.open(
                  Uri.parse(defaultReleasesUri),
                ),
          onCheckForUpdate: widget.updateChecker == null
              ? null
              : _checkForUpdate,
          updateInstaller: widget.updateInstaller,
          onOpenUpdateLink: widget.externalLinkLauncher?.open,
          onFavoriteToFolderRequested: widget.accountGateway == null
              ? null
              : _accountActions.favoriteNovel,
          onFavoriteFromFolderRemoveRequested: widget.accountGateway == null
              ? null
              : _accountActions.unfavoriteNovel,
          onFavoriteFolderCreateRequested: widget.accountGateway == null
              ? null
              : _accountActions.createFavoriteFolder,
          storageSummary: _library.storageSummary,
          cacheLimitBytes: _cacheLimitBytes,
          onCacheLimitChanged: _setCacheLimit,
          onClearReadingCache: _clearReadingCache,
          rankingsLoader: _readerLauncher.loadRankings,
          novelDetailsLoader: _readerLauncher.loadNovelDetails,
          readerLaunchLoader: _readerLauncher.loadReaderWindow,
          downloadReaderLaunchLoader: _readerLauncher.loadDownloadedReaderWindow,
          commentPageLoader: _readerLauncher.loadCommentPage,
          onOpenOriginalRequested: widget.externalLinkLauncher == null
              ? null
              : _openOriginalUrl,
          onOpenNoveliaRequested: widget.externalLinkLauncher == null
              ? null
              : _openNoveliaUrl,
          themeMode: _themeMode,
          initialDestination: _initialDestination,
          initialRecentSearches: _initialRecentSearches,
          initialReaderNovelId: _initialReaderNovelId,
          initialReaderPosition: _initialReaderPosition,
          onThemeModeChanged: _setThemeMode,
          onDestinationChanged: _saveTopLevelRoute,
          onRecentSearchesChanged: _repository.saveRecentSearches,
          onReaderOpening: () => _readerOpen = true,
          onReaderOpened: (_, data) {
            _initialReaderNovelId = null;
            final readerNovel = data.novel;
            final position = data.initialPosition;
            if (position != null) {
              _saveReaderPosition(
                readerNovel,
                position,
                syncRemoteHistory: false,
                immediately: true,
              );
            }
          },
          onReaderClosed: () {
            _readerOpen = false;
            _initialReaderNovelId = null;
            _saveTopLevelRoute(_currentDestination);
          },
          onDownloadRequested: widget.downloadCoordinator == null
              ? null
              : _downloadManager.downloadNovel,
          onDownloadManagementRequested: _downloadManager.manageDownload,
          downloadManagementSnapshotLoader: () async {
            // Download Management explicitly requests current task progress.
            return (await _loadLibrarySnapshot()).downloads;
          },
          readerBuilder: _buildReaderScreen,
        ),
      ),
    );
  }

  void _handleBackupImported() {
    if (!mounted) return;
    unawaited(_refreshWenku());
    setState(() {
      final settings = _repository.appSettings();
      if (settings != null) {
        _readerSettings = settings.readerSettings;
        _themeMode = _themeModeFromPreference(settings.themePreference);
        _cacheLimitBytes = settings.cacheLimitBytes;
      }
      _initialRecentSearches = _repository.recentSearches();
      _localDataRevision++;
    });
    _refreshLibrary();
  }

  Future<void> _openOriginalUrl(CatalogNovel novel) {
    final uri = novel.originalUrl;
    if (uri == null) {
      throw StateError('The novel has no original-site URL.');
    }
    return widget.externalLinkLauncher!.open(uri);
  }

  Future<void> _openNoveliaUrl(CatalogNovel novel) {
    final key = const NoveliaDomainAdapter().keyFromStableId(novel.id);
    if (key == null) {
      throw StateError('Invalid Novelia novel ID.');
    }
    return widget.externalLinkLauncher!.open(
      Uri.https('n.novelia.cc', '/novel/${key.stableId}'),
    );
  }

  Widget _buildReaderScreen(BuildContext context, ReaderLaunchData data) {
    final novel = data.novel;
    // The shell has already resolved explicit chapter selection, saved
    // progress, and the first-readable-block fallback. Reconsulting the
    // repository here can override an explicit chapter tap with an older
    // saved position from a different chapter.
    final initialPosition = data.initialPosition;
    final savedBookmarks = _repository.listBookmarks(novelId: novel.id);
    final bookmarkedBlocks = savedBookmarks
        .map((bookmark) => bookmark.position.blockId)
        .toSet();
    return ReaderScreen(
      novel: novel,
      initialPosition: initialPosition,
      startAtChapterTitle: data.startAtChapterTitle,
      initialBookmarkedBlockIds: bookmarkedBlocks,
      initialBookmarks: savedBookmarks
          .map((bookmark) => bookmark.position)
          .toList(growable: false),
      initialSettings: data.initialTranslationSource == null
          ? _readerSettings
          : _readerSettings.copyWith(
              translationSource: data.initialTranslationSource,
            ),
      themeMode: _themeMode,
      onThemeModeChanged: _setThemeMode,
      onSettingsChanged: _setReaderSettings,
      onPositionChanged: (position) => _saveReaderPosition(novel, position),
      onFlushProgress: _progressWriter.flush,
      onExitPosition: (position) => _saveProgressOnly(novel, position),
      onBookmarkChanged: (position, bookmarked) =>
          _saveBookmark(novel, position, bookmarked),
      chapterDataSource: data.dataSource,
    );
  }

  static ThemeData _theme(Brightness brightness) {
    return ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: brightness == Brightness.light
            ? const Color(0xFF397B62)
            : const Color(0xFF78B99A),
        brightness: brightness,
      ),
      useMaterial3: true,
      fontFamilyFallback: const [
        'PingFang SC',
        'Noto Sans CJK SC',
        'Hiragino Sans',
      ],
    );
  }

  static int _destinationForRoute(String? routeName) => switch (routeName) {
    '/search' => 1,
    '/library' => 2,
    '/settings' => 3,
    _ => 0,
  };

  static String _routeForDestination(int destination) => switch (destination) {
    1 => '/search',
    2 => '/library',
    3 => '/settings',
    _ => '/discover',
  };

  static ThemeMode _themeModeFromPreference(ThemePreference preference) {
    return switch (preference) {
      ThemePreference.system => ThemeMode.system,
      ThemePreference.light => ThemeMode.light,
      ThemePreference.dark => ThemeMode.dark,
    };
  }

  static ThemePreference _preferenceFromThemeMode(ThemeMode mode) {
    return switch (mode) {
      ThemeMode.system => ThemePreference.system,
      ThemeMode.light => ThemePreference.light,
      ThemeMode.dark => ThemePreference.dark,
    };
  }

  static String _bookmarkId(String novelId, ReadingPosition position) {
    return [
      novelId,
      position.chapterId,
      position.blockId,
    ].map(Uri.encodeComponent).join('::');
  }
}

class _DatabaseUnavailableApp extends StatelessWidget {
  const _DatabaseUnavailableApp();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: const Locale('zh', 'CN'),
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.storage_rounded,
                    size: 44,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    '无法打开本地阅读数据',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '应用没有创建新的数据库覆盖原数据。请重新启动；如果问题持续，请保留应用数据并导出诊断信息。',
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
