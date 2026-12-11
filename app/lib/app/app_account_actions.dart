import '../core/account/account_session_controller.dart';
import '../core/database/sqlite_offline_repository.dart';
import '../features/account/remote_list_snapshots.dart';
import '../features/account/remote_novel_list_screen.dart';
import '../features/discover/catalog_models.dart';
import '../features/shell/shell_view_models.dart';
import '../gateway/novelia/novelia_account_gateway.dart';
import '../gateway/novelia/novelia_content_cache_adapter.dart';
import '../gateway/novelia/novelia_domain_adapter.dart';
import '../gateway/novelia/novelia_gateway.dart';

/// Coordinates authenticated favorite-folder and remote-history operations.
final class NoveliaAccountActions {
  NoveliaAccountActions({
    required this.repository,
    required this.remoteLists,
    required this.accountGateway,
    required this.sessionController,
    required this.onFavoritesChanged,
  });

  final SqliteOfflineRepository repository;
  final RemoteListSnapshots remoteLists;
  final NoveliaAccountGateway? accountGateway;
  final AccountSessionController? sessionController;
  final void Function(RemoteFavoritesViewModel favorites) onFavoritesChanged;

  var _favoriteFolderGeneration = 0;

  void resetForSignedOut() {
    _favoriteFolderGeneration += 1;
    onFavoritesChanged(remoteLists.folders);
  }

  Future<void> refreshFavoriteFolders() async {
    final gateway = accountGateway;
    if (gateway == null || sessionController?.snapshot.isSignedIn != true) {
      return;
    }
    final generation = ++_favoriteFolderGeneration;
    try {
      final folders = await gateway.listFavoriteFolders();
      if (generation != _favoriteFolderGeneration) return;
      final viewFolders = [
        for (final folder in folders)
          LibraryFavoriteFolder(id: folder.id, title: folder.title),
      ];
      remoteLists.saveFolders(viewFolders);
      onFavoritesChanged(
        viewFolders.isEmpty
            ? const RemoteFavoritesViewModel.empty()
            : RemoteFavoritesViewModel.available(viewFolders),
      );
    } on Object {
      if (generation != _favoriteFolderGeneration) return;
      onFavoritesChanged(remoteLists.folders);
    }
  }

  Future<LibraryFavoriteFolder> createFavoriteFolder(String title) async {
    final gateway = accountGateway;
    if (gateway == null) throw StateError('Account gateway is unavailable.');
    final folder = await gateway.createFavoriteFolder(title);
    await refreshFavoriteFolders();
    return LibraryFavoriteFolder(id: folder.id, title: folder.title);
  }

  Future<void> favoriteNovel(CatalogNovel novel, String folderId) async {
    final gateway = accountGateway;
    final key = serviceNovelKey(novel.id);
    if (gateway == null || key == null) {
      throw StateError('Novel cannot be mapped to a service identity.');
    }
    await gateway.favoriteWebNovel(
      folderId: folderId,
      providerId: key.$1,
      novelId: key.$2,
    );
  }

  Future<void> unfavoriteNovel(CatalogNovel novel, String folderId) async {
    final gateway = accountGateway;
    final key = serviceNovelKey(novel.id);
    if (gateway == null || key == null) {
      throw StateError('Novel cannot be mapped to a service identity.');
    }
    await gateway.unfavoriteWebNovel(
      folderId: folderId,
      providerId: key.$1,
      novelId: key.$2,
    );
  }

  Future<RemoteNovelPageView> loadFavoriteFolderPage(
    String folderId,
    int pageNumber,
    FavoriteQuery filter,
  ) async {
    final gateway = accountGateway;
    if (gateway == null) throw StateError('Account gateway is unavailable.');
    final page = await gateway.listFavoriteWebNovels(
      folderId: folderId,
      page: pageNumber - 1,
      filter: filter,
    );
    final view = _mapAccountNovelPage(page, pageNumber);
    remoteLists.savePage(
      RemoteListSnapshots.favoriteKey(folderId, pageNumber, filter),
      view,
    );
    return view;
  }

  Future<RemoteNovelPageView> loadReadingHistoryPage(int pageNumber) async {
    final gateway = accountGateway;
    if (gateway == null) throw StateError('Account gateway is unavailable.');
    final page = await gateway.listReadHistory(page: pageNumber - 1);
    final view = _mapAccountNovelPage(page, pageNumber);
    remoteLists.savePage(RemoteListSnapshots.historyKey(pageNumber), view);
    return view;
  }

  RemoteNovelPageView _mapAccountNovelPage(
    NoveliaPage<NoveliaNovelOutline> page,
    int pageNumber,
  ) {
    const domainAdapter = NoveliaDomainAdapter();
    const cacheAdapter = NoveliaContentCacheAdapter();
    final fetchedAt = DateTime.now().toUtc();
    final novels = <CatalogNovel>[];
    for (final outline in page.items) {
      // The server already authorized this response; retain the local list.
      final novel = domainAdapter.mapOutline(outline, allowRestricted: true);
      novels.add(novel);
      try {
        repository.upsertNovelOutline(
          cacheAdapter.cacheOutline(novel, fetchedAt: fetchedAt),
        );
      } on Object {
        // A cache failure must not hide an otherwise valid account row.
      }
    }
    return RemoteNovelPageView(
      novels: novels,
      pageNumber: pageNumber,
      totalPages: page.pageCount,
    );
  }

  static (String, String)? serviceNovelKey(String stableId) {
    final separator = stableId.indexOf('/');
    if (separator <= 0 || separator == stableId.length - 1) return null;
    return (
      stableId.substring(0, separator),
      stableId.substring(separator + 1),
    );
  }
}
