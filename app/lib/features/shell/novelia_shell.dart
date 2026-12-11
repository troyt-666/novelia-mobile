import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/layout/reader_window.dart';
import '../../core/account/account_models.dart';
import '../../core/model/reader_models.dart';
import '../../core/offline/offline_models.dart';
import '../../core/platform/app_update.dart';
import '../../core/platform/app_update_installer.dart';
import '../../core/platform/app_version.dart';
import '../discover/catalog_models.dart';
import '../discover/discover_screen.dart';
import '../discover/rankings_screen.dart';
import '../account/account_screen.dart';
import '../account/remote_novel_list_screen.dart';
import '../account/remote_list_snapshots.dart';
import '../novel_details/novel_details_loader_screen.dart';
import '../novel_details/novel_details_screen.dart';
import '../wenku/wenku_catalog_screen.dart';
import '../wenku/wenku_epub_store.dart';
import '../../gateway/novelia/novelia_wenku_gateway.dart';
import '../../gateway/novelia/novelia_catalog_controller.dart';
import 'download_management_screen.dart';
import 'library_screen.dart';
import 'reader_launch_loader_screen.dart';
import 'settings_screen.dart';
import 'shell_view_models.dart';

typedef ReaderPageBuilder =
    Widget Function(BuildContext context, ReaderLaunchData launchData);

typedef ReaderRouteOpened =
    void Function(CatalogNovel catalogNovel, ReaderLaunchData launchData);

typedef NovelDownloadRequested =
    FutureOr<void> Function(CatalogNovel catalogNovel);

typedef FavoriteToFolderRequested =
    FutureOr<void> Function(CatalogNovel catalogNovel, String folderId);

typedef FavoriteFromFolderRemoveRequested =
    FutureOr<void> Function(CatalogNovel catalogNovel, String folderId);

typedef FavoriteFolderCreateRequested =
    Future<LibraryFavoriteFolder> Function(String title);

typedef NovelOriginalRequested =
    FutureOr<void> Function(CatalogNovel catalogNovel);

class NoveliaShell extends StatefulWidget {
  const NoveliaShell({
    required this.catalogController,
    required this.readerBuilder,
    required this.readerLaunchLoader,
    required this.themeMode,
    required this.onThemeModeChanged,
    this.wenkuGateway,
    this.wenkuStore,
    this.wenkuDownloads = const [],
    this.onWenkuChanged,
    this.appVersion = const AppVersion.unavailable(),
    this.novelDetailsLoader,
    this.commentPageLoader,
    this.onFavoriteToFolderRequested,
    this.onFavoriteFromFolderRemoveRequested,
    this.onFavoriteFolderCreateRequested,
    this.onDownloadRequested,
    this.onDownloadManagementRequested,
    this.downloadManagementSnapshotLoader,
    this.downloadReaderLaunchLoader,
    this.onOpenOriginalRequested,
    this.onOpenNoveliaRequested,
    this.onLoginRequested,
    this.accountSession = const AccountSessionSnapshot.signedOut(),
    this.onAccountLogin,
    this.onAccountLogout,
    this.onHostedAccountHelp,
    this.onReleasesRequested,
    this.onCheckForUpdate,
    this.updateInstaller,
    this.onOpenUpdateLink,
    this.continuedReads = const [],
    this.protectedDownloads = const [],
    this.bookmarks = const [],
    this.remoteFavorites = const RemoteFavoritesViewModel.unavailable(),
    this.remoteListSnapshots,
    this.favoriteFolderLoader,
    this.readingHistoryLoader,
    this.storageSummary = const OfflineStorageSummary(
      cacheBytes: 0,
      offlineDownloadBytes: 0,
      cacheChapterCount: 0,
      offlineDownloadChapterCount: 0,
      perNovel: [],
    ),
    this.cacheLimitBytes,
    this.onCacheLimitChanged,
    this.onClearReadingCache,
    this.rankingsLoader,
    this.initialDestination = 0,
    this.initialRecentSearches = const [],
    this.localDataRevision = 0,
    this.backupPageBuilder,
    this.onDestinationChanged,
    this.onRecentSearchesChanged,
    this.initialReaderNovelId,
    this.initialReaderPosition,
    this.onReaderOpening,
    this.onReaderOpened,
    this.onReaderClosed,
    super.key,
  });

  final NoveliaCatalogController catalogController;
  final AppVersion appVersion;
  final ReaderPageBuilder readerBuilder;
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onThemeModeChanged;
  final NoveliaWenkuGateway? wenkuGateway;
  final WenkuEpubStore? wenkuStore;
  final List<WenkuDownloadedEpub> wenkuDownloads;
  final VoidCallback? onWenkuChanged;
  final NovelDetailsLoader? novelDetailsLoader;
  final ReaderLaunchLoader readerLaunchLoader;
  final NovelCommentPageLoader? commentPageLoader;
  final FavoriteToFolderRequested? onFavoriteToFolderRequested;
  final FavoriteFromFolderRemoveRequested? onFavoriteFromFolderRemoveRequested;
  final FavoriteFolderCreateRequested? onFavoriteFolderCreateRequested;
  final NovelDownloadRequested? onDownloadRequested;
  final DownloadManagementHandler? onDownloadManagementRequested;
  final DownloadManagementSnapshotLoader? downloadManagementSnapshotLoader;
  final Future<ReaderLaunchData> Function(LibraryProtectedDownload download)?
  downloadReaderLaunchLoader;
  final NovelOriginalRequested? onOpenOriginalRequested;
  final NovelOriginalRequested? onOpenNoveliaRequested;
  final FutureOr<void> Function()? onLoginRequested;
  final AccountSessionSnapshot accountSession;
  final AccountLogin? onAccountLogin;
  final Future<void> Function()? onAccountLogout;
  final VoidCallback? onHostedAccountHelp;
  final VoidCallback? onReleasesRequested;
  final Future<AppUpdateCheck> Function()? onCheckForUpdate;
  final AppUpdateInstaller? updateInstaller;
  final Future<void> Function(Uri uri)? onOpenUpdateLink;
  final List<LibraryContinuedRead> continuedReads;
  final List<LibraryProtectedDownload> protectedDownloads;
  final List<LibraryBookmarkItem> bookmarks;
  final RemoteFavoritesViewModel remoteFavorites;
  final RemoteListSnapshots? remoteListSnapshots;
  final FavoriteFolderPageLoader? favoriteFolderLoader;
  final RemoteNovelPageLoader? readingHistoryLoader;
  final OfflineStorageSummary storageSummary;
  final int? cacheLimitBytes;
  final ValueChanged<int>? onCacheLimitChanged;
  final FutureOr<int> Function()? onClearReadingCache;
  final RankingsLoader? rankingsLoader;
  final int initialDestination;
  final List<String> initialRecentSearches;
  final int localDataRevision;
  final WidgetBuilder? backupPageBuilder;
  final ValueChanged<int>? onDestinationChanged;
  final ValueChanged<List<String>>? onRecentSearchesChanged;
  final String? initialReaderNovelId;
  final ReadingPosition? initialReaderPosition;
  final VoidCallback? onReaderOpening;
  final ReaderRouteOpened? onReaderOpened;
  final VoidCallback? onReaderClosed;

  @override
  State<NoveliaShell> createState() => _NoveliaShellState();
}

class _NoveliaShellState extends State<NoveliaShell> {
  final _pagesKey = GlobalKey();
  late int _destination = widget.initialDestination.clamp(0, 3);
  late final List<String> _recentSearches = List.of(
    widget.initialRecentSearches.take(8),
  );
  var _restoringInitialReader = false;
  String? _lastFavoriteFolderId;

  NoveliaCatalogController get _feeds => widget.catalogController;

  @override
  void didUpdateWidget(covariant NoveliaShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.localDataRevision != widget.localDataRevision) {
      _recentSearches
        ..clear()
        ..addAll(widget.initialRecentSearches.take(8));
    }
  }

  @override
  void initState() {
    super.initState();
    final initialNovelId = widget.initialReaderNovelId;
    if (initialNovelId == null) return;
    final initialNovel = [
      for (final row in widget.continuedReads) row.novel,
      for (final row in widget.protectedDownloads) row.novel,
      for (final row in widget.bookmarks) row.novel,
      ..._catalogNovels,
    ].where((novel) => novel.id == initialNovelId).firstOrNull;
    if (initialNovel == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onReaderClosed?.call();
      });
      return;
    }
    _restoringInitialReader = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _openReader(
          initialNovel,
          null,
          requestedPosition: widget.initialReaderPosition,
        );
      }
    });
  }

  void _selectDestination(int value) {
    if (value == _destination) {
      if (value == 0) unawaited(_refreshDiscovery());
      return;
    }
    setState(() => _destination = value);
    widget.onDestinationChanged?.call(value);
  }

  void _notifyRecentSearchesChanged() {
    widget.onRecentSearchesChanged?.call(List.unmodifiable(_recentSearches));
  }

  void _rememberSearch(String query) {
    setState(() {
      _recentSearches.remove(query);
      _recentSearches.insert(0, query);
      if (_recentSearches.length > 8) _recentSearches.removeLast();
    });
    _notifyRecentSearchesChanged();
  }

  Future<void> _refreshDiscovery() => Future.wait([
    _feeds.refreshRecentlyUpdated(),
    _feeds.refreshMostClicked(),
  ]);

  Future<void> _loadMoreDiscovery(CatalogSort sort) =>
      sort == CatalogSort.mostClicked
      ? _feeds.refreshMostClicked(append: true)
      : _feeds.refreshRecentlyUpdated(append: true);

  void _openRemoteCatalogCriteria(CatalogCriteria criteria) {
    if (_destination != 1) {
      setState(() => _destination = 1);
      widget.onDestinationChanged?.call(1);
    }
    Navigator.of(context).popUntil((route) => route.isFirst);
    unawaited(_feeds.refreshCatalog(criteria: criteria));
  }

  void _openTag(String tag) {
    _openRemoteCatalogCriteria(CatalogCriteria(exactTag: tag));
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<bool> _ensureSignedIn() async {
    if (widget.accountSession.isSignedIn) return true;
    if (widget.accountSession.status == AccountSessionStatus.restoring) {
      _showMessage('正在检查账号状态');
      return false;
    }
    if (widget.accountSession.hasStoredAccount) {
      await widget.onLoginRequested?.call();
      if (!mounted) return false;
      if (widget.accountSession.isSignedIn) return true;
      _showMessage('账号服务暂不可用，请到设置中重试或退出后重新登录');
      return false;
    }
    final login = widget.onAccountLogin;
    if (login == null) {
      widget.onLoginRequested?.call();
      return false;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => AccountScreen(
          onLogin: login,
          onHostedAccountHelp: widget.onHostedAccountHelp,
        ),
        settings: const RouteSettings(name: '/account/login'),
      ),
    );
    return mounted && widget.accountSession.isSignedIn;
  }

  Future<CatalogNovel?> _requestFavorite(CatalogNovel novel) async {
    if (!widget.accountSession.isSignedIn) {
      final signedIn = await _ensureSignedIn();
      if (!mounted) return null;
      if (signedIn) _showMessage('登录成功，请再次点击收藏');
      return null;
    }
    try {
      if (novel.isFavorite) {
        final remove = widget.onFavoriteFromFolderRemoveRequested;
        final folderId = novel.favoriteFolderId;
        if (remove == null || folderId == null) {
          _showMessage('收藏状态暂不可用，请重新打开详情后重试');
          return null;
        }
        await remove(novel, folderId);
        if (mounted) _showMessage('已取消收藏');
        return novel.copyWith(isFavorite: false);
      }
      final callback = widget.onFavoriteToFolderRequested;
      if (callback == null) return null;
      if (widget.remoteFavorites.status == RemoteFavoritesStatus.unavailable) {
        _showMessage('收藏夹暂不可用，请稍后重试');
        return null;
      }
      final folders = widget.remoteFavorites.folders;
      String? folderId;
      if (folders.isEmpty) {
        folderId = (await _createFavoriteFolder())?.id;
      } else if (folders.length == 1) {
        folderId = folders.single.id;
      } else {
        folderId = await _chooseFavoriteFolder(folders);
        if (folderId == _createFolderChoice) {
          if (!mounted) return null;
          folderId = (await _createFavoriteFolder())?.id;
        }
      }
      if (folderId == null || !mounted) return null;
      await callback(novel, folderId);
      _lastFavoriteFolderId = folderId;
      if (mounted) _showMessage('已加入收藏夹');
      return novel.copyWith(isFavorite: true, favoriteFolderId: folderId);
    } on Object {
      if (mounted) _showMessage('收藏更新失败，请检查网络后重试');
      return null;
    }
  }

  static const _createFolderChoice = '__create_favorite_folder__';

  Future<String?> _chooseFavoriteFolder(
    List<LibraryFavoriteFolder> folders,
  ) async {
    var selected = folders.any((folder) => folder.id == _lastFavoriteFolderId)
        ? _lastFavoriteFolderId!
        : folders.first.id;
    return showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('收藏到…'),
          content: SizedBox(
            width: 360,
            child: RadioGroup<String>(
              groupValue: selected,
              onChanged: (value) {
                if (value != null) setDialogState(() => selected = value);
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final folder in folders)
                    RadioListTile<String>(
                      key: ValueKey('favorite-folder-choice-${folder.id}'),
                      value: folder.id,
                      title: Text(folder.title),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            if (widget.onFavoriteFolderCreateRequested != null)
              TextButton.icon(
                key: const ValueKey('create-favorite-folder-button'),
                onPressed: () => Navigator.of(context).pop(_createFolderChoice),
                icon: const Icon(Icons.create_new_folder_outlined),
                label: const Text('新建收藏夹'),
              ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('confirm-favorite-folder'),
              onPressed: () => Navigator.of(context).pop(selected),
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
  }

  Future<LibraryFavoriteFolder?> _createFavoriteFolder() async {
    final callback = widget.onFavoriteFolderCreateRequested;
    if (callback == null) return null;
    final controller = TextEditingController();
    try {
      final title = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('新建收藏夹'),
          content: TextField(
            key: const ValueKey('favorite-folder-title-field'),
            controller: controller,
            autofocus: true,
            maxLength: 40,
            textInputAction: TextInputAction.done,
            onSubmitted: (value) {
              final normalized = value.trim();
              if (normalized.isNotEmpty) {
                Navigator.of(context).pop(normalized);
              }
            },
            decoration: const InputDecoration(
              labelText: '收藏夹名称',
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('confirm-create-favorite-folder'),
              onPressed: () {
                final normalized = controller.text.trim();
                if (normalized.isNotEmpty) {
                  Navigator.of(context).pop(normalized);
                }
              },
              child: const Text('创建'),
            ),
          ],
        ),
      );
      if (title == null || !mounted) return null;
      return await callback(title);
    } finally {
      controller.dispose();
    }
  }

  void _openFavoriteFolder(LibraryFavoriteFolder folder) {
    final loader = widget.favoriteFolderLoader;
    if (loader == null) return;
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => RemoteNovelListScreen.favorites(
          title: folder.title,
          cachedPage: (page, filter) => widget.remoteListSnapshots?.page(
            RemoteListSnapshots.favoriteKey(folder.id, page, filter),
          ),
          loader: (page, filter) => loader(folder.id, page, filter),
          onOpenNovel: _openNovel,
          onTagSelected: _openTag,
          onRemoveNovel: widget.onFavoriteFromFolderRemoveRequested == null
              ? null
              : (novel) => widget.onFavoriteFromFolderRemoveRequested!(
                  novel,
                  folder.id,
                ),
        ),
        settings: RouteSettings(name: '/favorite/${folder.id}'),
      ),
    );
  }

  Future<void> _openReadingHistory() async {
    final loader = widget.readingHistoryLoader;
    if (loader == null) return;
    if (!widget.accountSession.isSignedIn &&
        widget.remoteListSnapshots?.page(RemoteListSnapshots.historyKey(1)) ==
            null) {
      final signedIn = await _ensureSignedIn();
      if (!mounted || !signedIn) return;
    }
    if (!mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => RemoteNovelListScreen(
          title: '阅读历史',
          cachedPage: (page, _) => widget.remoteListSnapshots?.page(
            RemoteListSnapshots.historyKey(page),
          ),
          loader: loader,
          onOpenNovel: _openNovel,
          onTagSelected: _openTag,
        ),
        settings: const RouteSettings(name: '/read-history'),
      ),
    );
  }

  Future<void> _openReader(
    CatalogNovel catalogNovel,
    NovelChapter? chapter, {
    ReadingPosition? requestedPosition,
    LibraryProtectedDownload? download,
  }) async {
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    widget.onReaderOpening?.call();
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ReaderLaunchLoaderScreen(
          load: () => _loadReaderWindow(
            catalogNovel,
            chapter,
            requestedPosition,
            download,
          ),
          onLoaded: (data) {
            if (!mounted) return;
            widget.onReaderOpened?.call(catalogNovel, data);
          },
          builder: widget.readerBuilder,
        ),
        settings: RouteSettings(name: '/reader/${catalogNovel.id}'),
      ),
    );
    if (!mounted) return;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    if (_restoringInitialReader) {
      setState(() => _restoringInitialReader = false);
    }
    widget.onReaderClosed?.call();
  }

  Future<ReaderLaunchData> _loadReaderWindow(
    CatalogNovel novel,
    NovelChapter? selectedChapter,
    ReadingPosition? requestedPosition,
    LibraryProtectedDownload? download,
  ) async {
    final loaded = download == null
        ? await widget.readerLaunchLoader(
            novel,
            selectedChapter,
            requestedPosition,
          )
        : await widget.downloadReaderLaunchLoader!(download);
    if (!mounted) {
      throw StateError('Reader launch was cancelled.');
    }
    if (loaded.novel.id != novel.id) {
      throw StateError('Loaded reader novel ID does not match its outline.');
    }
    final loadedChapter = selectedChapter == null
        ? null
        : loaded.novel.chapters
              .where((chapter) => chapter.id == selectedChapter.id)
              .firstOrNull;
    final resolvedPosition = _resolveReaderPosition(
      loaded.novel,
      requestedPosition: loaded.initialPosition ?? requestedPosition,
      requestedChapter: loadedChapter,
    );
    if (resolvedPosition == null) {
      throw StateError('Reader loader returned no readable chapter blocks.');
    }
    return ReaderLaunchData(
      novel: loaded.novel,
      initialPosition: resolvedPosition,
      startAtChapterTitle:
          loaded.startAtChapterTitle ||
          loaded.initialPosition == null && requestedPosition == null,
      dataSource: loaded.dataSource,
      initialTranslationSource: loaded.initialTranslationSource,
    );
  }

  ReadingPosition? _resolveReaderPosition(
    ReaderNovel novel, {
    ReadingPosition? requestedPosition,
    NovelChapter? requestedChapter,
  }) {
    if (requestedPosition != null) {
      final chapter = novel.chapters
          .where((item) => item.id == requestedPosition.chapterId)
          .firstOrNull;
      if (chapter != null) {
        final hasRequestedBlock = chapter.blocks.any(
          (block) => block.id == requestedPosition.blockId,
        );
        if (hasRequestedBlock) return requestedPosition;
        final firstBlock = chapter.blocks.firstOrNull;
        if (firstBlock != null) {
          return ReadingPosition(chapterId: chapter.id, blockId: firstBlock.id);
        }
      }
    }
    if (requestedChapter != null) {
      final firstBlock = requestedChapter.blocks.firstOrNull;
      if (firstBlock != null) {
        return ReadingPosition(
          chapterId: requestedChapter.id,
          blockId: firstBlock.id,
        );
      }
    }
    for (final chapter in novel.chapters) {
      final firstBlock = chapter.blocks.firstOrNull;
      if (firstBlock != null) {
        return ReadingPosition(chapterId: chapter.id, blockId: firstBlock.id);
      }
    }
    return null;
  }

  Future<void> _openNovel(CatalogNovel outline) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (routeContext) => NovelDetailsLoaderScreen(
          outline: outline,
          loader: widget.novelDetailsLoader,
          builder: (context, novel) => NovelDetailsScreen(
            novel: novel,
            commentPageLoader: widget.commentPageLoader,
            onOpenReader: (chapter) => _openReader(novel, chapter),
            onFavorite:
                widget.onFavoriteToFolderRequested == null &&
                    widget.onAccountLogin == null
                ? null
                : _requestFavorite,
            onDownload: widget.onDownloadRequested == null
                ? null
                : () => widget.onDownloadRequested!(novel),
            onOpenOriginal:
                novel.originalUrl == null ||
                    widget.onOpenOriginalRequested == null
                ? null
                : () => widget.onOpenOriginalRequested!(novel),
            onOpenNovelia: widget.onOpenNoveliaRequested == null
                ? null
                : () => widget.onOpenNoveliaRequested!(novel),
            onAuthorSelected: (author) => _openRemoteCatalogCriteria(
              CatalogCriteria(search: author, sort: CatalogSort.relevance),
            ),
            onTagSelected: _openTag,
          ),
        ),
        settings: RouteSettings(name: '/novel/${outline.id}'),
      ),
    );
  }

  Future<void> _openDownloadsManager() async {
    final handler = widget.onDownloadManagementRequested;
    if (handler == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => DownloadManagementScreen(
          downloads: widget.protectedDownloads,
          wenkuStore: widget.wenkuStore,
          onWenkuChanged: widget.onWenkuChanged,
          onAction: handler,
          snapshotLoader: widget.downloadManagementSnapshotLoader,
          onOpenNovel: _openNovel,
        ),
        settings: const RouteSettings(name: '/library/downloads'),
      ),
    );
  }

  Future<void> _openWenku() async {
    final gateway = widget.wenkuGateway;
    if (gateway == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => WenkuCatalogScreen(
          gateway: gateway,
          store: widget.wenkuStore ?? const WenkuEpubStore(),
        ),
        settings: const RouteSettings(name: '/wenku'),
      ),
    );
    widget.onWenkuChanged?.call();
  }

  List<CatalogNovel> get _catalogNovels => _feeds.catalog.novels;

  Widget _buildDiscovery(BuildContext context) {
    final feeds = _feeds;
    final recentlyUpdated = feeds.recentlyUpdated.novels;
    final continuedRead = widget.continuedReads.firstOrNull;
    return DiscoverScreen(
      mode: DiscoverScreenMode.discovery,
      novels: recentlyUpdated.isEmpty ? _catalogNovels : recentlyUpdated,
      catalogAvailability: feeds.discoveryAvailability,
      continuedNovel: continuedRead?.novel,
      continuedProgress: continuedRead?.progress,
      onContinueReading: continuedRead == null
          ? null
          : () => _openReader(
              continuedRead.novel,
              null,
              requestedPosition: continuedRead.position,
            ),
      mostClickedNovels: feeds.mostClicked.novels,
      onRefreshRequested: _refreshDiscovery,
      onDiscoveryLoadMoreRequested: _loadMoreDiscovery,
      recentlyUpdatedHasMore: feeds.recentlyUpdated.hasMore,
      recentlyUpdatedLoadingMore: feeds.recentlyUpdated.loadingMore,
      recentlyUpdatedLoadMoreFailed: feeds.recentlyUpdated.loadMoreFailed,
      mostClickedHasMore: feeds.mostClicked.hasMore,
      mostClickedLoadingMore: feeds.mostClicked.loadingMore,
      mostClickedLoadMoreFailed: feeds.mostClicked.loadMoreFailed,
      rankingsLoader: widget.rankingsLoader,
      onOpenNovel: _openNovel,
      onOpenWenku: widget.wenkuGateway == null ? null : _openWenku,
      onTagSelected: _openTag,
    );
  }

  Widget _buildSearch(BuildContext context) {
    final feed = _feeds.catalog;
    return DiscoverScreen(
      mode: DiscoverScreenMode.search,
      novels: _catalogNovels,
      catalogAvailability: _feeds.searchAvailability,
      initialCriteria: _feeds.criteria,
      onCriteriaRequested: (criteria) =>
          _feeds.refreshCatalog(criteria: criteria),
      onLoadMoreRequested: () => _feeds.refreshCatalog(append: true),
      catalogHasMore: feed.hasMore,
      catalogLoading: feed.loading,
      catalogLoadingMore: feed.loadingMore,
      catalogLoadMoreFailed: feed.loadMoreFailed,
      recentSearches: _recentSearches,
      onSearchCommitted: _rememberSearch,
      rankingsLoader: widget.rankingsLoader,
      onOpenNovel: _openNovel,
      onTagSelected: _openTag,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_restoringInitialReader) {
      return Scaffold(
        key: const ValueKey('reader-restore-placeholder'),
        body: Center(
          child: Semantics(
            label: '正在恢复阅读位置',
            child: const SizedBox.square(
              dimension: 28,
              child: CircularProgressIndicator(strokeWidth: 2.5),
            ),
          ),
        ),
      );
    }
    final feeds = _feeds;
    final pages = [
      ListenableBuilder(
        listenable: Listenable.merge([
          feeds.recentlyUpdated,
          feeds.mostClicked,
        ]),
        builder: (context, _) => ListenableBuilder(
          listenable: feeds.catalog,
          child: feeds.recentlyUpdated.novels.isEmpty
              ? null
              : _buildDiscovery(context),
          builder: (context, child) => child ?? _buildDiscovery(context),
        ),
      ),
      ListenableBuilder(
        listenable: feeds.catalog,
        builder: (context, _) => _buildSearch(context),
      ),
      LibraryScreen(
        wenkuStore: widget.wenkuStore,
        wenkuDownloads: widget.wenkuDownloads,
        onWenkuChanged: widget.onWenkuChanged,
        continuedReads: widget.continuedReads,
        protectedDownloads: widget.protectedDownloads,
        bookmarks: widget.bookmarks,
        remoteFavorites: widget.remoteFavorites,
        isSignedIn: switch (widget.accountSession.status) {
          AccountSessionStatus.signedOut => false,
          AccountSessionStatus.signedIn => true,
          AccountSessionStatus.restoring ||
          AccountSessionStatus.unavailable => null,
        },
        onSignInRequested: widget.onAccountLogin == null
            ? null
            : () => _ensureSignedIn(),
        onFavoriteFolderRequested: widget.favoriteFolderLoader == null
            ? null
            : _openFavoriteFolder,
        onReadingHistoryRequested: widget.readingHistoryLoader == null
            ? null
            : _openReadingHistory,
        onOpenNovel: _openNovel,
        onOpenPosition: (novel, position) =>
            _openReader(novel, null, requestedPosition: position),
        onOpenDownload: widget.downloadReaderLaunchLoader == null
            ? null
            : (download) =>
                  _openReader(download.novel, null, download: download),
        onDownloadsManageRequested:
            widget.onDownloadManagementRequested == null ||
                (widget.protectedDownloads.isEmpty &&
                    widget.wenkuDownloads.isEmpty)
            ? null
            : _openDownloadsManager,
      ),
      SettingsScreen(
        onBackupRequested: widget.backupPageBuilder == null
            ? null
            : () {
                Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: widget.backupPageBuilder!,
                    settings: const RouteSettings(name: '/settings/backup'),
                  ),
                );
              },
        appVersion: widget.appVersion,
        themeMode: widget.themeMode,
        onThemeModeChanged: widget.onThemeModeChanged,
        storageSummary: widget.storageSummary,
        wenkuCount: widget.wenkuDownloads.length,
        wenkuBytes: widget.wenkuDownloads.fold(0, (n, d) => n + d.byteCount),
        cacheLimitBytes: widget.cacheLimitBytes,
        onManageOfflineDownloads: widget.onDownloadManagementRequested == null
            ? null
            : _openDownloadsManager,
        onCacheLimitChanged: widget.onCacheLimitChanged,
        onClearReadingCache: widget.onClearReadingCache,
        onClearSearchHistory: () {
          setState(_recentSearches.clear);
          _notifyRecentSearchesChanged();
          _showMessage('已清除本机搜索历史');
        },
        accountSession: widget.accountSession,
        onAccountLogin: widget.onAccountLogin,
        onAccountLogout: widget.onAccountLogout,
        onHostedAccountHelp: widget.onHostedAccountHelp,
        onLoginRequested: widget.onLoginRequested,
        onReleasesRequested: widget.onReleasesRequested,
        onCheckForUpdate: widget.onCheckForUpdate,
        updateInstaller: widget.updateInstaller,
        onOpenUpdateLink: widget.onOpenUpdateLink,
      ),
    ];
    final window = ReaderWindow.of(context);
    final useRail =
        window?.useHorizontalBars != true &&
        MediaQuery.sizeOf(context).width >= 840;
    final content = IndexedStack(
      key: _pagesKey,
      index: _destination,
      children: pages,
    );

    final slot = window?.sideSlot;
    if (slot != null) {
      final insets = window!.controlInsets(MediaQuery.of(context));
      const destinations = [
        ('发现', Icons.explore_outlined, Icons.explore),
        ('搜索', Icons.manage_search, Icons.search),
        ('书架', Icons.library_books_outlined, Icons.library_books),
        ('设置', Icons.settings_outlined, Icons.settings),
      ];
      return Scaffold(
        key: const ValueKey('novelia-shell'),
        body: Stack(
          children: [
            Positioned.fill(
              left: insets.left,
              right: insets.right,
              child: MediaQuery.removePadding(
                context: context,
                removeLeft: true,
                removeRight: true,
                child: content,
              ),
            ),
            ReaderSideTools(
              slot: slot,
              actions: [
                for (final (index, destination) in destinations.indexed)
                  (
                    label: destination.$1,
                    icon: index == _destination
                        ? destination.$3
                        : destination.$2,
                    invoke: () => _selectDestination(index),
                  ),
              ],
            ),
          ],
        ),
      );
    }
    return Scaffold(
      key: const ValueKey('novelia-shell'),
      body: Row(
        children: [
          if (useRail) ...[
            SafeArea(
              child: NavigationRail(
                key: const ValueKey('shell-navigation-rail'),
                selectedIndex: _destination,
                onDestinationSelected: _selectDestination,
                labelType: NavigationRailLabelType.all,
                destinations: const [
                  NavigationRailDestination(
                    icon: Icon(Icons.explore_outlined),
                    selectedIcon: Icon(Icons.explore),
                    label: Text('发现'),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.search),
                    selectedIcon: Icon(Icons.manage_search),
                    label: Text('搜索'),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.library_books_outlined),
                    selectedIcon: Icon(Icons.library_books),
                    label: Text('书架'),
                  ),
                  NavigationRailDestination(
                    icon: Icon(Icons.settings_outlined),
                    selectedIcon: Icon(Icons.settings),
                    label: Text('设置'),
                  ),
                ],
              ),
            ),
            const VerticalDivider(width: 1),
          ],
          Expanded(child: content),
        ],
      ),
      bottomNavigationBar: useRail
          ? null
          : NavigationBar(
              key: const ValueKey('shell-navigation-bar'),
              selectedIndex: _destination,
              onDestinationSelected: _selectDestination,
              destinations: const [
                NavigationDestination(
                  key: ValueKey('nav-discover'),
                  icon: Icon(Icons.explore_outlined),
                  selectedIcon: Icon(Icons.explore),
                  label: '发现',
                ),
                NavigationDestination(
                  key: ValueKey('nav-search'),
                  icon: Icon(Icons.search),
                  selectedIcon: Icon(Icons.manage_search),
                  label: '搜索',
                ),
                NavigationDestination(
                  key: ValueKey('nav-library'),
                  icon: Icon(Icons.library_books_outlined),
                  selectedIcon: Icon(Icons.library_books),
                  label: '书架',
                ),
                NavigationDestination(
                  key: ValueKey('nav-settings'),
                  icon: Icon(Icons.settings_outlined),
                  selectedIcon: Icon(Icons.settings),
                  label: '设置',
                ),
              ],
            ),
    );
  }
}
