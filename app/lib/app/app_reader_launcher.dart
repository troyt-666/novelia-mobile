import 'dart:async';

import '../core/database/sqlite_offline_repository.dart';
import '../core/model/reader_models.dart';
import '../core/offline/offline_models.dart';
import '../features/discover/catalog_models.dart';
import '../features/discover/rankings_screen.dart';
import '../features/shell/shell_view_models.dart';
import '../gateway/novelia/novelia_content_cache_adapter.dart';
import '../gateway/novelia/novelia_content_coordinator.dart';
import '../gateway/novelia/novelia_gateway.dart';
import '../gateway/novelia/novelia_reader_cache.dart';
import '../gateway/novelia/novelia_reader_window.dart';

/// Handles catalog restoration, rankings, novel details, comments, and reader
/// window hydration for [NoveliaReaderApp].
final class NoveliaReaderLauncher {
  NoveliaReaderLauncher({
    required this.repository,
    required this.contentCoordinator,
    required this.readerCacheLoader,
    required this.isSavedNovel,
    required this.cacheLimitBytes,
    required this.translationSource,
    required this.onRememberDetails,
  });

  final SqliteOfflineRepository repository;
  final NoveliaContentCoordinator contentCoordinator;
  final NoveliaReaderCacheLoader? readerCacheLoader;
  final bool Function(String novelId) isSavedNovel;
  final int Function() cacheLimitBytes;
  final TranslationSource Function() translationSource;
  final void Function(CatalogNovel novel) onRememberDetails;

  var _defaultRankingPageSize = 0;

  List<CatalogNovel> restoreCachedCatalog() {
    const adapter = NoveliaContentCacheAdapter();
    final novels = <CatalogNovel>[];
    for (final outline in repository.listCachedNovels()) {
      try {
        novels.add(adapter.restoreOutline(outline));
      } on Object {
        // One corrupt or obsolete cache row must not hide the remaining shelf.
      }
    }
    novels.sort((a, b) {
      final aUpdated = a.updatedAt;
      final bUpdated = b.updatedAt;
      if (aUpdated == null && bUpdated == null) return a.id.compareTo(b.id);
      if (aUpdated == null) return 1;
      if (bUpdated == null) return -1;
      final order = bUpdated.compareTo(aUpdated);
      return order == 0 ? a.id.compareTo(b.id) : order;
    });
    return List.unmodifiable(novels);
  }

  Future<RankingPageView> loadRankings(RankingsQuery query) async {
    final providerId = _rankingProviderId(query.source);
    final range = _rankingRange(query.period);
    final kakuyomu = providerId == 'kakuyomu';
    final result = await contentCoordinator.loadRankings(
      kakuyomu
          ? NoveliaRankingQuery.kakuyomu(
              genre: query.genre ?? '综合',
              range: range,
              status: _rankingStatus(query.publicationState, kakuyomu: true),
            )
          : NoveliaRankingQuery.syosetu(
              type: query.genre == null ? '综合' : '流派',
              genre: query.genre,
              range: range,
              status: _rankingStatus(query.publicationState, kakuyomu: false),
              page: query.pageNumber,
            ),
    );
    final slice = result.data;
    if (slice == null) {
      throw result.failure ?? StateError('Rankings are unavailable.');
    }
    if (query.pageNumber == 1 && slice.novels.isNotEmpty) {
      _defaultRankingPageSize = slice.novels.length;
    }
    final pageSize = _defaultRankingPageSize > 0
        ? _defaultRankingPageSize
        : slice.novels.length;
    final sourceLabel = kakuyomu ? 'Kakuyomu' : 'Syosetu';
    final genreLabel = query.genre ?? '综合';
    return RankingPageView(
      novels: slice.novels,
      pageNumber: kakuyomu ? query.pageNumber : slice.pageIndex + 1,
      totalPages: kakuyomu
          ? 1
          : slice.totalPages == 0
          ? 1
          : slice.totalPages,
      description:
          '$sourceLabel · $genreLabel · ${query.period.label} · 服务原生排序',
      firstRank: pageSize == 0 ? 1 : ((query.pageNumber - 1) * pageSize) + 1,
    );
  }

  Future<CatalogNovel> loadNovelDetails(CatalogNovel outline) async {
    // A saved book's catalog must open even if the website request never ends.
    if (isSavedNovel(outline.id)) {
      final local = repository.novelDetail(outline.id);
      if (local != null) {
        // Keep new chapters discoverable when online, without delaying local
        // navigation or replacing the protected chapter snapshots.
        unawaited(_refreshSavedDetails(outline));
        return const NoveliaContentCacheAdapter().restoreDetails(
          local,
          allowRestricted: true,
        );
      }
    }
    final result = await contentCoordinator.loadDetails(outline);
    final loaded = result.data;
    if (loaded == null) {
      throw result.failure ?? StateError('Novel details are unavailable.');
    }
    // Do not rebuild the app-level Navigator while its detail loader is
    // completing. The hydrated aggregate is picked up on the next ordinary
    // state change, while the active route receives [loaded] directly.
    onRememberDetails(loaded);
    return loaded;
  }

  Future<void> _refreshSavedDetails(CatalogNovel outline) async {
    try {
      final result = await contentCoordinator.loadDetails(outline);
      if (result.data != null) onRememberDetails(result.data!);
    } on Object {
      // The reader already has a usable local catalog.
    }
  }

  Future<CatalogNovel> _hydrateReaderNovel(CatalogNovel novel) async {
    if (novel.hasChapterCatalog) return novel;
    final local = repository.novelDetail(novel.id);
    if (local != null) {
      // Opening a shelf row needs only this local TOC. Catalog refresh belongs
      // to Details/download sync and must not become a prerequisite for reading.
      return const NoveliaContentCacheAdapter().restoreDetails(
        local,
        allowRestricted: true,
      );
    }
    return loadNovelDetails(novel);
  }

  Future<ReaderLaunchData> loadReaderWindow(
    CatalogNovel novel,
    NovelChapter? selectedChapter,
    ReadingPosition? requestedPosition, {
    TranslationSource? translationSource,
  }) async {
    final hydrated = await _hydrateReaderNovel(novel);
    final effectivePosition =
        requestedPosition ??
        (selectedChapter == null
            ? repository.readingProgressFor(novel.id)?.position
            : null);
    final data =
        await NoveliaReaderWindowFactory(
          contentCoordinator: contentCoordinator,
          cacheLoader: readerCacheLoader,
        ).create(
          novel: hydrated,
          selectedChapter: selectedChapter,
          requestedPosition: effectivePosition,
          translationSource: translationSource ?? this.translationSource(),
        );
    repository.evictCacheTo(
      maxBytes: cacheLimitBytes(),
      protectedChapters: {
        for (final chapter in data.novel.chapters)
          ChapterRef(novelId: data.novel.id, chapterId: chapter.id),
      },
    );
    return data;
  }

  Future<ReaderLaunchData> loadDownloadedReaderWindow(
    LibraryProtectedDownload download,
  ) async {
    // Recheck the repository: a task may have been removed since this row was
    // painted. A different source's copy must not stand in for this group.
    final payloadsByChapter = <String, List<String>>{};
    for (final copy in repository.listCopies(
      novelId: download.novel.id,
      kind: OfflineCopyKind.offlineDownload,
    )) {
      if (copy.translationSource != download.translationSource) continue;
      final payloadId = copy.payloadId;
      if (payloadId != null) {
        payloadsByChapter.putIfAbsent(copy.chapterId, () => []).add(payloadId);
      }
    }
    if (payloadsByChapter.isEmpty) {
      throw StateError('No downloaded chapter is readable.');
    }
    final novel = await _hydrateReaderNovel(download.novel);
    final chapters = novel.readerNovel!.chapters;
    final saved = repository.readingProgressFor(novel.id)?.position;
    final savedChapter = chapters
        .where((chapter) => chapter.id == saved?.chapterId)
        .firstOrNull;
    // Decode only as far as the first usable target, even for very long books.
    final candidates = [
      ?savedChapter,
      ...chapters.where((chapter) => chapter != savedChapter),
    ];
    final target = candidates
        .where(
          (chapter) => (payloadsByChapter[chapter.id] ?? const []).any(
            repository.hasReadableChapterPayload,
          ),
        )
        .firstOrNull;
    if (target == null) {
      throw StateError('The downloaded chapter is absent from the catalog.');
    }
    final position = saved?.chapterId == target.id ? saved : null;
    final data = await loadReaderWindow(
      novel,
      target,
      position,
      translationSource: download.translationSource,
    );
    final loadedTarget = data.novel.chapters
        .where((chapter) => chapter.id == target.id)
        .firstOrNull;
    final firstBlock = loadedTarget?.blocks.firstOrNull;
    if (firstBlock == null) {
      throw StateError('The downloaded chapter contains no readable blocks.');
    }
    return ReaderLaunchData(
      novel: data.novel,
      initialPosition:
          data.initialPosition ??
          ReadingPosition(chapterId: target.id, blockId: firstBlock.id),
      startAtChapterTitle: data.startAtChapterTitle,
      dataSource: data.dataSource,
      initialTranslationSource: download.translationSource,
    );
  }

  Future<NovelCommentPage> loadCommentPage(
    CatalogNovel novel,
    int pageNumber,
  ) async {
    final result = await contentCoordinator.loadComments(
      novel,
      pageNumber: pageNumber,
    );
    final slice = result.data;
    if (slice == null) {
      throw result.failure ?? StateError('Comments are unavailable.');
    }
    return NovelCommentPage(
      pageNumber: slice.pageNumber,
      totalPages: slice.totalPages,
      totalComments: null,
      comments: slice.comments,
    );
  }

  static String _rankingProviderId(String? source) {
    final normalized = (source ?? 'syosetu').toLowerCase();
    return switch (normalized) {
      'syosetu' => 'syosetu',
      'kakuyomu' => 'kakuyomu',
      _ => throw ArgumentError.value(
        source,
        'source',
        'Unsupported ranking provider.',
      ),
    };
  }

  static String _rankingRange(RankingPeriod period) {
    return switch (period) {
      RankingPeriod.overall => '总计',
      RankingPeriod.yearly => '每年',
      RankingPeriod.monthly => '每月',
      RankingPeriod.weekly => '每周',
      RankingPeriod.daily => '每日',
    };
  }

  static String _rankingStatus(
    NovelPublicationState? state, {
    required bool kakuyomu,
  }) {
    // Kakuyomu's `status` parameter describes work length, not publication
    // completion. The UI therefore omits its publication-state filter.
    if (kakuyomu) return '全部';
    return switch (state) {
      null || NovelPublicationState.unknown => '全部',
      NovelPublicationState.shortStory => '短篇',
      NovelPublicationState.ongoing => '连载',
      NovelPublicationState.completed => '完结',
    };
  }
}
