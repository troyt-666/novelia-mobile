import 'dart:async';

import '../../core/model/reader_models.dart';
import '../../features/discover/catalog_models.dart';
import 'novelia_content_coordinator.dart';
import 'novelia_gateway.dart';
import 'novelia_reader_cache.dart';

/// Creates a bounded initial reader window and its dynamic chapter data source.
class NoveliaReaderWindowFactory {
  const NoveliaReaderWindowFactory({
    required this.contentCoordinator,
    this.cacheLoader,
  });

  final NoveliaContentCoordinator contentCoordinator;
  final NoveliaReaderCacheLoader? cacheLoader;

  ReaderLaunchLoader loaderFor(TranslationSource translationSource) {
    return (novel, selectedChapter, requestedPosition) => create(
      novel: novel,
      selectedChapter: selectedChapter,
      requestedPosition: requestedPosition,
      translationSource: translationSource,
    );
  }

  Future<ReaderLaunchData> create({
    required CatalogNovel novel,
    required NovelChapter? selectedChapter,
    required ReadingPosition? requestedPosition,
    required TranslationSource translationSource,
  }) async {
    final hydrated = novel.readerNovel;
    if (hydrated == null) {
      throw ArgumentError.value(
        novel.id,
        'novel',
        'Reader windows require a hydrated chapter catalog.',
      );
    }

    final catalogChapters = _dedupeChapters(hydrated.chapters);
    final sectionByChapterId = _sectionTitles(novel.chapterSections);
    late final _NoveliaReaderWindowSession session;
    session = _NoveliaReaderWindowSession(
      contentCoordinator: contentCoordinator,
      cacheLoader: cacheLoader,
      novel: novel,
      translationSource: translationSource,
      chapters: catalogChapters,
      catalog: [
        for (final chapter in catalogChapters)
          ReaderChapterCatalogEntry.fromChapter(
            chapter,
            sectionTitle: sectionByChapterId[chapter.id],
          ),
      ],
    );

    if (catalogChapters.isEmpty) {
      return ReaderLaunchData(
        novel: ReaderNovel(
          id: hydrated.id,
          chineseTitle: hydrated.chineseTitle,
          japaneseTitle: hydrated.japaneseTitle,
          author: hydrated.author,
          chapters: const [],
        ),
        dataSource: session.dataSource,
      );
    }

    final catalogIds = {for (final chapter in catalogChapters) chapter.id};
    final requestedId = requestedPosition?.chapterId;
    final selectedId = selectedChapter?.id;
    final targetId = requestedId != null && catalogIds.contains(requestedId)
        ? requestedId
        : selectedId != null && catalogIds.contains(selectedId)
        ? selectedId
        : catalogChapters.first.id;
    final initialWindow = await session.loadAround(targetId);
    return ReaderLaunchData(
      novel: ReaderNovel(
        id: hydrated.id,
        chineseTitle: hydrated.chineseTitle,
        japaneseTitle: hydrated.japaneseTitle,
        author: hydrated.author,
        chapters: initialWindow.chapters,
      ),
      initialPosition: requestedId != null && catalogIds.contains(requestedId)
          ? requestedPosition
          : null,
      startAtChapterTitle:
          requestedId == null || !catalogIds.contains(requestedId),
      dataSource: session.dataSource,
    );
  }

  static List<NovelChapter> _dedupeChapters(Iterable<NovelChapter> chapters) {
    final ids = <String>{};
    return List.unmodifiable([
      for (final chapter in chapters)
        if (chapter.id.isNotEmpty && ids.add(chapter.id)) chapter,
    ]);
  }

  static Map<String, String> _sectionTitles(
    Iterable<CatalogChapterSection> sections,
  ) {
    final result = <String, String>{};
    for (final section in sections) {
      for (final chapterId in section.chapterIds) {
        result.putIfAbsent(chapterId, () => section.title);
      }
    }
    return result;
  }
}

class _NoveliaReaderWindowSession {
  static const _forwardPrefetchChapterCount = 3;
  static const _maximumCachedChapters = 12;

  _NoveliaReaderWindowSession({
    required this.contentCoordinator,
    required this.cacheLoader,
    required this.novel,
    required this.translationSource,
    required this.chapters,
    required this._catalog,
  }) : _indexById = {
         for (var index = 0; index < chapters.length; index++)
           chapters[index].id: index,
       };

  final NoveliaContentCoordinator contentCoordinator;
  final NoveliaReaderCacheLoader? cacheLoader;
  final CatalogNovel novel;
  TranslationSource translationSource;
  final List<NovelChapter> chapters;
  final List<ReaderChapterCatalogEntry> _catalog;
  final Map<String, int> _indexById;
  final Map<String, NovelChapter> _loaded = <String, NovelChapter>{};
  final Map<String, Future<NovelChapter?>> _loading =
      <String, Future<NovelChapter?>>{};
  final Set<(String, int)> _refreshing = {};
  final Set<String> _sourceReloadIds = {};
  final Set<String> _downloaded = <String>{};
  final Set<String> _unavailable = <String>{};
  int _prefetchGeneration = 0;
  int _translationGeneration = 0;
  bool _disposed = false;

  void _dispose() {
    _disposed = true;
    _prefetchGeneration++;
    _translationGeneration++;
    _loaded.clear();
    _refreshing.clear();
  }

  NovelChapter? _remember(NovelChapter? chapter) {
    if (chapter == null) return null;
    _sourceReloadIds.remove(chapter.id);
    _loaded.remove(chapter.id);
    _loaded[chapter.id] = chapter;
    while (_loaded.length > _maximumCachedChapters) {
      _loaded.remove(_loaded.keys.first);
    }
    return chapter;
  }

  late final ReaderChapterDataSource dataSource = ReaderChapterDataSource(
    catalog: _catalog,
    loadAround: loadAround,
    loadAdjacent: loadAdjacent,
    onTranslationSourceChanged: _selectTranslationSource,
    onDispose: _dispose,
  );

  void _selectTranslationSource(TranslationSource source) {
    if (_disposed || source == translationSource) return;
    translationSource = source;
    final generation = ++_translationGeneration;
    _prefetchGeneration++;
    final loadedIds = {..._sourceReloadIds, ..._loaded.keys}.toList();
    _sourceReloadIds
      ..clear()
      ..addAll(
        loadedIds.skip(
          (loadedIds.length - _maximumCachedChapters).clamp(
            0,
            loadedIds.length,
          ),
        ),
      );
    _loaded.clear();
    _downloaded.clear();
    _unavailable.clear();
    void accept(NovelChapter? cached) {
      if (cached == null || generation != _translationGeneration) return;
      _remember(cached);
      dataSource.notifyChapterUpdated(cached);
    }

    for (final id in loadedIds) {
      final cached = _readCached(chapters[_indexById[id]!]);
      if (cached is Future<NovelChapter?>) {
        unawaited(cached.then<void>(accept).catchError((Object _) {}));
      } else {
        accept(cached);
      }
    }
  }

  Future<ReaderChapterWindow> loadAround(String chapterId) async {
    final targetIndex = _indexById[chapterId];
    if (targetIndex == null) {
      return const ReaderChapterWindow(
        chapters: [],
        before: ReaderBoundaryStatus.unavailable,
        after: ReaderBoundaryStatus.unavailable,
      );
    }

    final target = await _loadRequired(targetIndex);
    if (target == null) {
      return const ReaderChapterWindow(
        chapters: [],
        before: ReaderBoundaryStatus.unavailable,
        after: ReaderBoundaryStatus.unavailable,
      );
    }

    final beforeIndex = targetIndex - 1;
    final afterIndex = targetIndex + 1;
    final loadedByIndex = <int, NovelChapter>{targetIndex: target};
    if (beforeIndex >= 0) {
      final before = await _loadCachedOptional(beforeIndex);
      if (before != null) loadedByIndex[beforeIndex] = before;
    }
    if (afterIndex < chapters.length) {
      final after = await _loadCachedOptional(afterIndex);
      if (after != null) loadedByIndex[afterIndex] = after;
    }
    _scheduleForwardPrefetch(targetIndex);
    final indices = <int>[
      if (beforeIndex >= 0) beforeIndex,
      targetIndex,
      if (afterIndex < chapters.length) afterIndex,
    ];
    return ReaderChapterWindow(
      chapters: [for (final index in indices) ?loadedByIndex[index]],
      before: beforeIndex < 0
          ? ReaderBoundaryStatus.endOfCatalog
          : !loadedByIndex.containsKey(beforeIndex)
          ? _unavailable.contains(chapters[beforeIndex].id)
                ? ReaderBoundaryStatus.unavailable
                : ReaderBoundaryStatus.loadable
          : beforeIndex == 0
          ? ReaderBoundaryStatus.endOfCatalog
          : ReaderBoundaryStatus.loadable,
      after: afterIndex >= chapters.length
          ? ReaderBoundaryStatus.endOfCatalog
          : !loadedByIndex.containsKey(afterIndex)
          ? _unavailable.contains(chapters[afterIndex].id)
                ? ReaderBoundaryStatus.unavailable
                : ReaderBoundaryStatus.loadable
          : afterIndex == chapters.length - 1
          ? ReaderBoundaryStatus.endOfCatalog
          : ReaderBoundaryStatus.loadable,
    );
  }

  Future<ReaderChapterWindow> loadAdjacent(
    ReaderAdjacentRequest request,
  ) async {
    final anchorIndex = _indexById[request.anchorChapterId];
    if (anchorIndex == null) {
      return const ReaderChapterWindow(
        chapters: [],
        before: ReaderBoundaryStatus.unavailable,
        after: ReaderBoundaryStatus.unavailable,
      );
    }
    final delta = request.direction == ReaderLoadDirection.before ? -1 : 1;
    final neighborIndex = anchorIndex + delta;
    if (neighborIndex < 0 || neighborIndex >= chapters.length) {
      return ReaderChapterWindow(
        chapters: const [],
        before: request.direction == ReaderLoadDirection.before
            ? ReaderBoundaryStatus.endOfCatalog
            : _oppositeBoundary(anchorIndex, ReaderLoadDirection.before),
        after: request.direction == ReaderLoadDirection.after
            ? ReaderBoundaryStatus.endOfCatalog
            : _oppositeBoundary(anchorIndex, ReaderLoadDirection.after),
      );
    }

    final chapter = await _loadRequired(neighborIndex);
    if (chapter == null) {
      return ReaderChapterWindow(
        chapters: const [],
        before: request.direction == ReaderLoadDirection.before
            ? ReaderBoundaryStatus.unavailable
            : _oppositeBoundary(anchorIndex, ReaderLoadDirection.before),
        after: request.direction == ReaderLoadDirection.after
            ? ReaderBoundaryStatus.unavailable
            : _oppositeBoundary(anchorIndex, ReaderLoadDirection.after),
      );
    }
    _scheduleForwardPrefetch(neighborIndex);
    return ReaderChapterWindow(
      chapters: [chapter],
      before: neighborIndex == 0
          ? ReaderBoundaryStatus.endOfCatalog
          : ReaderBoundaryStatus.loadable,
      after: neighborIndex == chapters.length - 1
          ? ReaderBoundaryStatus.endOfCatalog
          : ReaderBoundaryStatus.loadable,
    );
  }

  Future<NovelChapter?> _loadRequired(int index) async {
    final metadata = chapters[index];
    final memory = _loaded[metadata.id];
    if (memory != null) return _remember(memory);

    final existing = _loading[metadata.id];
    if (existing != null) return existing;

    late final Future<NovelChapter?> loading;
    loading = _loadRequiredOnce(index).whenComplete(() {
      if (identical(_loading[metadata.id], loading)) {
        _loading.remove(metadata.id);
      }
    });
    _loading[metadata.id] = loading;
    return loading;
  }

  Future<NovelChapter?> _loadRequiredOnce(int index) async {
    final metadata = chapters[index];

    final generation = _translationGeneration;
    final source = translationSource;
    final cached = await _readCached(metadata);
    if (generation != _translationGeneration) return _loadRequiredOnce(index);
    if (cached != null) {
      _remember(cached);
      _unavailable.remove(metadata.id);
      _scheduleRefresh(metadata);
      return cached;
    }

    final response = await contentCoordinator.loadChapter(
      novel,
      chapterId: metadata.id,
      cacheTranslationSource: source,
    );
    if (generation != _translationGeneration) return _loadRequiredOnce(index);
    final loaded = response.data;
    if (loaded != null && loaded.id == metadata.id) {
      _remember(loaded);
      _unavailable.remove(metadata.id);
      return loaded;
    }
    if (_isRetryableChapterFailure(response)) {
      throw response.failure ??
          StateError('Chapter ${metadata.id} failed to load.');
    }
    _unavailable.add(metadata.id);
    return null;
  }

  static bool _isRetryableChapterFailure(
    NoveliaContentResult<NovelChapter> response,
  ) {
    if (response.data != null) return false;
    if (response.availability == CatalogAvailability.authenticationRequired) {
      return true;
    }
    final failure = response.failure;
    if (failure == null) return false;
    return failure.kind == NoveliaGatewayFailureKind.network ||
        failure.kind == NoveliaGatewayFailureKind.timeout ||
        failure.kind == NoveliaGatewayFailureKind.server;
  }

  void _scheduleForwardPrefetch(int anchorIndex) {
    if (_disposed) return;
    final generation = ++_prefetchGeneration;
    final endExclusive = (anchorIndex + 1 + _forwardPrefetchChapterCount).clamp(
      0,
      chapters.length,
    );
    if (anchorIndex + 1 >= endExclusive) return;

    unawaited(
      Future<void>(() async {
        for (var index = anchorIndex + 1; index < endExclusive; index++) {
          if (_disposed || generation != _prefetchGeneration) return;
          try {
            // Fetch sequentially so ordinary reading gets a useful horizon
            // without producing a burst of chapter requests. An adjacent
            // reader request shares the same in-flight Future.
            if (await _loadRequired(index) == null) return;
          } on Object {
            // Prefetch is speculative. The boundary request remains the
            // visible retry/error path if this early request fails.
            return;
          }
        }
      }),
    );
  }

  Future<NovelChapter?> _loadCachedOptional(int index) async {
    final metadata = chapters[index];
    final memory = _loaded[metadata.id];
    if (memory != null) return _remember(memory);
    final generation = _translationGeneration;
    final cached = await _readCached(metadata);
    if (generation != _translationGeneration) return _loadCachedOptional(index);
    if (cached == null) return null;
    _remember(cached);
    _unavailable.remove(metadata.id);
    _scheduleRefresh(metadata);
    return cached;
  }

  NovelChapter? _readDownloaded(NovelChapter metadata) {
    final coordinator = contentCoordinator;
    if (coordinator is! NoveliaDownloadedChapterReader) return null;
    final chapter = (coordinator as NoveliaDownloadedChapterReader)
        .downloadedChapter(
          novel,
          chapterId: metadata.id,
          translationSource: translationSource,
        );
    if (chapter != null) _downloaded.add(metadata.id);
    return chapter;
  }

  FutureOr<NovelChapter?> _readCached(NovelChapter metadata) {
    if (cacheLoader != null) return _readCachedInBackground(metadata);
    final downloaded = _readDownloaded(metadata);
    if (downloaded != null) return downloaded;
    if (contentCoordinator is! NoveliaChapterCacheReader) return null;
    final cacheReader = contentCoordinator as NoveliaChapterCacheReader;
    final cached = cacheReader.cachedChapter(novel, chapterId: metadata.id);
    return cached != null && cached.id == metadata.id ? cached : null;
  }

  Future<NovelChapter?> _readCachedInBackground(NovelChapter metadata) async {
    final generation = _translationGeneration;
    final source = translationSource;
    final result = await cacheLoader!(novel.id, metadata.id, source);
    if (generation != _translationGeneration ||
        result.chapter?.id != metadata.id) {
      return null;
    }
    if (result.downloaded) _downloaded.add(metadata.id);
    return result.chapter;
  }

  void _scheduleRefresh(NovelChapter metadata) {
    // Protected snapshots are refreshed only by their download coordinator.
    if (_disposed || _downloaded.contains(metadata.id)) return;
    final source = translationSource;
    final generation = _translationGeneration;
    if (!_refreshing.add((metadata.id, generation))) return;
    unawaited(
      Future<void>(() async {
        try {
          final response = await contentCoordinator.loadChapter(
            novel,
            chapterId: metadata.id,
            cacheTranslationSource: source,
          );
          if (_disposed || generation != _translationGeneration) return;
          final refreshed = response.data;
          if (refreshed != null && refreshed.id == metadata.id) {
            final previous = _loaded[metadata.id];
            if (previous == null) return;
            _remember(refreshed);
            _unavailable.remove(metadata.id);
            if (_chapterTranslationChanged(
              previous,
              refreshed,
              translationSource,
            )) {
              dataSource.notifyChapterUpdated(refreshed);
            }
          }
        } on Object {
          // Cached content is already readable; revalidation is best effort.
        } finally {
          _refreshing.remove((metadata.id, generation));
        }
      }),
    );
  }

  static bool _chapterTranslationChanged(
    NovelChapter? previous,
    NovelChapter next,
    TranslationSource source,
  ) {
    if (previous == null) return true;
    if (previous.translationState(source) != next.translationState(source)) {
      return true;
    }
    if (previous.blocks.length != next.blocks.length) return true;
    for (var index = 0; index < previous.blocks.length; index++) {
      if (previous.blocks[index].translations[source] !=
          next.blocks[index].translations[source]) {
        return true;
      }
    }
    return false;
  }

  ReaderBoundaryStatus _oppositeBoundary(
    int anchorIndex,
    ReaderLoadDirection direction,
  ) {
    return switch (direction) {
      ReaderLoadDirection.before =>
        anchorIndex == 0
            ? ReaderBoundaryStatus.endOfCatalog
            : ReaderBoundaryStatus.loadable,
      ReaderLoadDirection.after =>
        anchorIndex == chapters.length - 1
            ? ReaderBoundaryStatus.endOfCatalog
            : ReaderBoundaryStatus.loadable,
    };
  }
}
