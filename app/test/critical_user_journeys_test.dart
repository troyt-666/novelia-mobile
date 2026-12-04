import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jfzreader/core/account/account_models.dart';
import 'package:jfzreader/core/account/account_session_controller.dart';
import 'package:jfzreader/core/account/account_sync_models.dart';
import 'package:jfzreader/core/account/secure_session_store.dart';
import 'package:jfzreader/core/database/sqlite_offline_repository.dart';
import 'package:jfzreader/core/database/local_state_repository.dart';
import 'package:jfzreader/core/model/reader_models.dart';
import 'package:jfzreader/core/offline/content_models.dart';
import 'package:jfzreader/core/offline/offline_models.dart';
import 'package:jfzreader/features/discover/catalog_models.dart';
import 'package:jfzreader/features/reader/reader_controls.dart';
import 'package:jfzreader/features/reader/reader_screen.dart';
import 'package:jfzreader/gateway/novelia/novelia_content_coordinator.dart';
import 'package:jfzreader/fixtures/catalog_fixture.dart';
import 'package:jfzreader/fixtures/reader_fixture.dart';
import 'package:jfzreader/gateway/novelia/novelia_account_gateway.dart';
import 'package:jfzreader/gateway/novelia/novelia_auth_gateway.dart';
import 'package:jfzreader/gateway/novelia/novelia_download_coordinator.dart';
import 'package:jfzreader/gateway/novelia/novelia_gateway.dart';
import 'package:jfzreader/main.dart';

import 'support/fixture_content_coordinator.dart';

void main() => runCriticalUserJourneys();

void runCriticalUserJourneys({bool useDeviceViewport = false}) {
  for (final savedIsDownloaded in [false, true]) {
    testWidgets(
      'offline entry selects its source and local chapter (saved=$savedIsDownloaded)',
      (tester) async {
        final repository = SqliteOfflineRepository.openInMemory();
        final now = DateTime.utc(2026, 9, 14);
        for (final source in [
          TranslationSource.sakura,
          TranslationSource.gpt,
        ]) {
          final id = 'offline-source-${source.name}';
          repository.saveIntent(
            NovelDownloadIntent(
              id: id,
              novelId: fixtureNovel.id,
              translationSource: source,
              createdAt: now,
            ),
          );
          await _FixtureDownloadCoordinator(
            repository,
            chapterIds: source == TranslationSource.gpt ? ['chapter-2'] : null,
          ).synchronizeIntent(id);
        }
        final saved = ReadingPosition(
          chapterId: savedIsDownloaded ? 'chapter-2' : 'chapter-1',
          blockId: savedIsDownloaded ? 'c2-1' : 'c1-1',
          intraBlockOffset: 4,
        );
        repository.saveReadingProgress(
          LocalReadingProgress(
            novelId: fixtureNovel.id,
            position: saved,
            updatedAt: now,
          ),
        );
        await _pumpApp(
          tester,
          repository,
          useDeviceViewport: useDeviceViewport,
          contentCoordinator: _CachedJourneyCoordinator(),
        );
        await tester.tap(find.byKey(const ValueKey('nav-library')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('library-tab-downloads')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(ValueKey('offline-download-${fixtureNovel.id}::gpt')),
        );
        await tester.pumpAndSettle();
        final reader = tester.widget<ReaderScreen>(find.byType(ReaderScreen));
        expect(reader.initialSettings.translationSource, TranslationSource.gpt);
        expect(
          reader.initialPosition,
          savedIsDownloaded
              ? saved
              : const ReadingPosition(chapterId: 'chapter-2', blockId: 'c2-0'),
        );
        expect(reader.startAtChapterTitle, !savedIsDownloaded);
        expect(
          repository.appSettings()?.readerSettings.translationSource ??
              TranslationSource.sakura,
          TranslationSource.sakura,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('login unlocks account-only library data', (tester) async {
    final repository = SqliteOfflineRepository.openInMemory();
    final store = InMemoryAccountSessionStore();
    final accountGateway = _AccountJourneyGateway();
    final sessionController = AccountSessionController(
      gateway: _AuthJourneyGateway(),
      store: store,
    );

    await _pumpApp(
      tester,
      repository,
      useDeviceViewport: useDeviceViewport,
      accountSessionController: sessionController,
      accountGateway: accountGateway,
    );

    await tester.tap(find.byKey(const ValueKey('nav-library')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('library-tab-favorites')));
    await tester.pumpAndSettle();
    expect(find.text('登录后查看账号收藏'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('nav-settings')));
    await tester.pumpAndSettle();
    expect(find.text('未登录'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('settings-account')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('account-username-field')),
      'alice',
    );
    await tester.enterText(
      find.byKey(const ValueKey('account-password-field')),
      'fixture-password',
    );
    await tester.tap(find.byKey(const ValueKey('account-login-button')));
    await tester.pumpAndSettle();

    expect(find.text('@alice'), findsOneWidget);
    expect(find.text('已登录 · member'), findsOneWidget);
    expect(store.value, isNotNull);
    expect(store.value!.encode(), isNot(contains('fixture-password')));

    await tester.tap(find.byKey(const ValueKey('nav-library')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('favorite-folder-fixture-folder')),
      findsOneWidget,
    );
    expect(find.text('我的收藏'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('favorite-folder-fixture-folder')),
    );
    await tester.pumpAndSettle();
    for (final id in ['general-favorite', 'restricted-favorite']) {
      final book = find.byKey(ValueKey('open-details-syosetu/$id'));
      await tester.ensureVisible(book);
      await tester.pumpAndSettle();
      expect(book.hitTestable(), findsOneWidget);
    }
    expect(
      repository.cachedNovelOutline('syosetu/restricted-favorite')!.tags,
      contains('R18'),
    );
    expect(tester.takeException(), isNull);
    await tester.enterText(find.byKey(const ValueKey('favorite-search')), '夜间');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(accountGateway.favoriteQueries.last.search, '夜间');
  });

  testWidgets('reader discovers and searches the catalog', (tester) async {
    final repository = SqliteOfflineRepository.openInMemory();
    await _pumpApp(tester, repository, useDeviceViewport: useDeviceViewport);

    expect(find.text('最多点击'), findsOneWidget);
    expect(find.text('最近更新'), findsOneWidget);
    await _openDetails(tester, fixtureCatalogNovels.first);
    expect(
      find.byKey(ValueKey('novel-details-${fixtureNovel.id}')),
      findsOneWidget,
    );
    await _closeDetails(tester, fixtureCatalogNovels.first);

    await tester.tap(find.byKey(const ValueKey('nav-search')));
    await tester.pumpAndSettle();
    final search = find.byKey(const ValueKey('discover-search-field'));
    await tester.scrollUntilVisible(
      search,
      500,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.enterText(search, '齿轮图书馆');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();

    expect(find.text('已加载 1 部小说'), findsOneWidget);
    final result = fixtureCatalogNovels[1];
    await _openDetails(tester, result);
    expect(find.text(result.chineseTitle), findsWidgets);
    expect(repository.recentSearches(), ['齿轮图书馆']);
  });

  testWidgets(
    'reader scrolls, turns pages, jumps chapters, and resumes progress',
    (tester) async {
      final repository = SqliteOfflineRepository.openInMemory();
      await _pumpApp(tester, repository, useDeviceViewport: useDeviceViewport);
      await _openDetails(tester, fixtureCatalogNovels.first);
      await tester.tap(find.byKey(const ValueKey('start-reading-button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('block-c1-0-chinese')), findsOneWidget);
      expect(find.byKey(const ValueKey('block-c1-0-japanese')), findsOneWidget);
      final scrollable = tester.state<ScrollableState>(
        find
            .descendant(
              of: find.byKey(const ValueKey('reader-stream')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      final beforeScroll = scrollable.position.pixels;
      expect(
        scrollable.position.maxScrollExtent,
        greaterThan(scrollable.position.minScrollExtent),
      );
      final scrollGesture =
          beforeScroll < scrollable.position.maxScrollExtent - 1
          ? const Offset(0, -360)
          : const Offset(0, 360);
      final readerRect = tester.getRect(
        find.byKey(const ValueKey('reader-stream')),
      );
      await tester.dragFrom(
        Offset(readerRect.left + 8, readerRect.center.dy),
        scrollGesture,
      );
      await tester.pumpAndSettle();
      expect(scrollable.position.pixels, isNot(closeTo(beforeScroll, 1)));
      final afterScroll = repository.readingProgressFor(fixtureNovel.id);
      expect(afterScroll, isNotNull);

      await _closeReader(tester);
      await _closeDetails(tester, fixtureCatalogNovels.first);
      await tester.tap(find.byKey(const ValueKey('nav-library')));
      await tester.pumpAndSettle();
      final continued = find.byKey(
        ValueKey('continued-read-${fixtureNovel.id}'),
      );
      expect(continued, findsOneWidget);
      await tester.tap(continued);
      await tester.pumpAndSettle();
      final restoredBlock = find.byKey(
        ValueKey('block-${afterScroll!.position.blockId}-chinese'),
      );
      expect(restoredBlock, findsOneWidget);
      expect(
        tester
            .getRect(restoredBlock)
            .overlaps(
              Offset.zero &
                  tester.view.physicalSize / tester.view.devicePixelRatio,
            ),
        isTrue,
      );

      await tester.tap(find.byKey(const ValueKey('catalog-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('catalog-chapter-chapter-2')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('block-c2-0-chinese')), findsOneWidget);
      expect(find.byKey(const ValueKey('block-c2-0-japanese')), findsOneWidget);
      expect(
        repository.readingProgressFor(fixtureNovel.id)!.position.chapterId,
        'chapter-2',
      );

      await _closeReader(tester);
      expect(continued, findsOneWidget);
      await tester.tap(continued);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('block-c2-0-chinese')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('previous-chapter-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('block-c1-0-chinese')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('reader-settings-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('翻页'));
      final oneHanded = find.byKey(const ValueKey('settings-one-handed-mode'));
      await tester.scrollUntilVisible(
        oneHanded,
        180,
        scrollable: find.descendant(
          of: find.byType(ReaderSettingsSheet),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.tap(oneHanded);
      await tester.pumpAndSettle();
      final sepia = find.byKey(const ValueKey('reader-palette-sepia'));
      await tester.scrollUntilVisible(
        sepia,
        200,
        scrollable: find.descendant(
          of: find.byType(ReaderSettingsSheet),
          matching: find.byType(Scrollable),
        ),
      );
      // Keep the chip clear of the sheet header after iOS scroll settling.
      await Scrollable.ensureVisible(tester.element(sepia), alignment: .5);
      await tester.pumpAndSettle();
      expect(sepia.hitTestable(), findsOneWidget);
      await tester.tap(sepia);
      await tester.tap(find.byKey(const ValueKey('settings-apply')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('reader-horizontal-pages')),
        findsOneWidget,
      );
      expect(
        repository.appSettings()!.readerSettings.layoutMode,
        ReaderLayoutMode.pages,
      );
      expect(
        repository.appSettings()!.readerSettings.palette,
        ReaderPalette.sepia,
      );
      expect(repository.appSettings()!.readerSettings.oneHandedMode, isTrue);

      final pageScrollable = tester.state<ScrollableState>(
        find
            .descendant(
              of: find.byKey(const ValueKey('reader-stream')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      final pageRect = tester.getRect(
        find.byKey(const ValueKey('reader-stream')),
      );
      await tester.tapAt(pageRect.center);
      await tester.pumpAndSettle();
      for (final x in [pageRect.left + 8, pageRect.right - 8]) {
        final beforeTap = pageScrollable.position.pixels;
        await tester.tapAt(Offset(x, pageRect.center.dy));
        await tester.pumpAndSettle();
        expect(pageScrollable.position.pixels, greaterThan(beforeTap));
      }
      final beforeSwipe = pageScrollable.position.pixels;
      final swipe = Offset(
        pageRect.width *
            (beforeSwipe < pageScrollable.position.maxScrollExtent - 1
                ? -0.7
                : 0.7),
        0,
      );
      await tester.dragFrom(
        Offset(
          swipe.dx.isNegative ? pageRect.right - 8 : pageRect.left + 8,
          pageRect.center.dy,
        ),
        swipe,
      );
      await tester.pumpAndSettle();
      expect(pageScrollable.position.pixels, isNot(closeTo(beforeSwipe, 1)));

      await _closeReader(tester);
      expect(continued, findsOneWidget);
    },
  );

  testWidgets('offline download survives cache clearing and app recreation', (
    tester,
  ) async {
    final repository = SqliteOfflineRepository.openInMemory();
    final downloadCoordinator = _FixtureDownloadCoordinator(repository);
    final cachedPayload = CachedChapterPayload(
      id: 'journey-cache-payload',
      novelId: fixtureNovel.id,
      chapterId: 'chapter-1',
      index: 1,
      chineseTitle: '',
      japaneseTitle: '',
      previousChapterId: null,
      nextChapterId: null,
      publishedAt: null,
      japaneseBlocks: const ['原文'],
      translations: {
        TranslationSource.sakura: CachedChapterTranslation(
          availability: TranslationAvailability.complete,
          blocks: const ['译文'],
        ),
      },
      fetchedAt: DateTime.utc(2026, 8, 18),
      revision: 'fixture-cache-v1',
    );
    repository.cacheChapterPayload(
      payload: cachedPayload,
      copy: OfflineChapterCopy(
        id: 'journey-cache-copy',
        novelId: fixtureNovel.id,
        chapterId: 'chapter-1',
        kind: OfflineCopyKind.cacheCopy,
        translationSource: TranslationSource.sakura,
        originalBytes: 120,
        translationBytes: 80,
        storedAt: DateTime.utc(2026, 8, 18),
        payloadId: cachedPayload.id,
        revision: 'fixture-cache-v1',
      ),
    );
    await _pumpApp(
      tester,
      repository,
      useDeviceViewport: useDeviceViewport,
      downloadCoordinator: downloadCoordinator,
    );

    await _openDetails(tester, fixtureCatalogNovels.first);
    await tester.tap(find.byKey(const ValueKey('download-novel-button')));
    await tester.pumpAndSettle();
    expect(find.text('已加入离线下载'), findsOneWidget);
    expect(
      repository.listCopies(kind: OfflineCopyKind.offlineDownload),
      hasLength(fixtureNovel.chapters.length),
    );

    await _closeDetails(tester, fixtureCatalogNovels.first);
    await tester.tap(find.byKey(const ValueKey('nav-settings')));
    await tester.pumpAndSettle();
    final cache = find.byKey(const ValueKey('settings-cache-storage'));
    await tester.scrollUntilVisible(
      cache,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(cache);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('clear-reading-cache-button')));
    await tester.pumpAndSettle();

    expect(find.text('已清除 1 章阅读缓存'), findsOneWidget);
    expect(repository.listCopies(kind: OfflineCopyKind.cacheCopy), isEmpty);
    expect(
      repository.listCopies(kind: OfflineCopyKind.offlineDownload),
      hasLength(fixtureNovel.chapters.length),
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(
      NoveliaReaderApp(
        repository: repository,
        contentCoordinator: FixtureContentCoordinator(fixtureCatalogNovels),
        downloadCoordinator: downloadCoordinator,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('nav-library')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('library-tab-downloads')));
    await tester.pumpAndSettle();
    final download = find.byKey(
      ValueKey('offline-download-${fixtureNovel.id}::sakura'),
    );
    expect(download, findsOneWidget);
    await tester.tap(download);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('block-c1-0-chinese')), findsOneWidget);
    expect(find.byKey(const ValueKey('block-c1-0-japanese')), findsOneWidget);
  });
}

Future<void> _pumpApp(
  WidgetTester tester,
  SqliteOfflineRepository repository, {
  required bool useDeviceViewport,
  AccountSessionController? accountSessionController,
  NoveliaAccountGateway? accountGateway,
  NoveliaDownloadCoordinator? downloadCoordinator,
  FixtureContentCoordinator? contentCoordinator,
}) async {
  if (!useDeviceViewport) {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    repository.close();
  });
  await tester.pumpWidget(
    NoveliaReaderApp(
      repository: repository,
      contentCoordinator:
          contentCoordinator ?? FixtureContentCoordinator(fixtureCatalogNovels),
      accountSessionController: accountSessionController,
      accountGateway: accountGateway,
      downloadCoordinator: downloadCoordinator,
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openDetails(WidgetTester tester, CatalogNovel novel) async {
  final title = find.descendant(
    of: find.byKey(ValueKey('open-details-${novel.id}')).first,
    matching: find.text(novel.chineseTitle),
  );
  await tester.ensureVisible(title);
  await tester.pumpAndSettle();
  await tester.tap(title);
  await tester.pumpAndSettle();
}

Future<void> _closeDetails(WidgetTester tester, CatalogNovel novel) async {
  Navigator.of(
    tester.element(find.byKey(ValueKey('novel-details-${novel.id}'))),
  ).pop();
  await tester.pumpAndSettle();
}

Future<void> _closeReader(WidgetTester tester) async {
  Navigator.of(
    tester.element(find.byKey(const ValueKey('reader-stream'))),
  ).pop();
  await tester.pumpAndSettle();
}

class _AuthJourneyGateway implements NoveliaAuthGateway {
  @override
  Future<StoredAccountSession> login({
    required String username,
    required String password,
  }) async => _session(username);

  @override
  Future<void> logout(StoredAccountSession session) async {}

  @override
  Future<StoredAccountSession> refresh(StoredAccountSession session) async =>
      session;
}

class _AccountJourneyGateway implements NoveliaAccountGateway {
  final favoriteQueries = <FavoriteQuery>[];
  @override
  Future<List<RemoteFavoriteFolder>> listFavoriteFolders() async => const [
    RemoteFavoriteFolder(id: 'fixture-folder', title: '我的收藏'),
  ];

  @override
  Future<NoveliaPage<NoveliaNovelOutline>> listFavoriteWebNovels({
    required String folderId,
    int page = 0,
    int pageSize = 30,
    FavoriteQuery filter = const FavoriteQuery(),
  }) async {
    favoriteQueries.add(filter);
    return NoveliaPage(
      items: [
        for (final restricted in [false, true])
          NoveliaNovelOutline(
            key: NoveliaNovelKey(
              providerId: 'syosetu',
              novelId: restricted ? 'restricted-favorite' : 'general-favorite',
            ),
            japaneseTitle: '收藏测试作品',
            chineseTitle: restricted ? '夜间图书馆' : '清晨列车',
            publicationType: '连载中',
            extra: null,
            attentions: [if (restricted) 'R18'],
            keywords: const [],
            totalChapters: 2,
            originalChapters: 2,
            baiduChapters: 0,
            youdaoChapters: 0,
            gptChapters: 0,
            sakuraChapters: 2,
            updatedAt: null,
            favoriteFolderId: folderId,
          ),
      ],
      pageCount: 1,
    );
  }

  @override
  Future<NoveliaPage<NoveliaNovelOutline>> listReadHistory({
    int page = 0,
    int pageSize = 30,
  }) async => const NoveliaPage(items: [], pageCount: 0);

  @override
  Future<RemoteFavoriteFolder> createFavoriteFolder(String title) async =>
      RemoteFavoriteFolder(id: title, title: title);

  @override
  Future<void> favoriteWebNovel({
    required String folderId,
    required String providerId,
    required String novelId,
  }) async {}

  @override
  Future<void> unfavoriteWebNovel({
    required String folderId,
    required String providerId,
    required String novelId,
  }) async {}

  @override
  Future<void> updateReadHistory({
    required String providerId,
    required String novelId,
    required String chapterId,
  }) async {}
}

// Include a cached predecessor to catch launches that accidentally choose the
// beginning of the loaded window instead of the selected downloaded chapter.
class _CachedJourneyCoordinator extends FixtureContentCoordinator
    implements NoveliaChapterCacheReader {
  _CachedJourneyCoordinator() : super(fixtureCatalogNovels);

  @override
  NovelChapter? cachedChapter(
    CatalogNovel novel, {
    required String chapterId,
  }) => novel.readerNovel?.chapters
      .where((chapter) => chapter.id == chapterId)
      .firstOrNull;
}

class _FixtureDownloadCoordinator implements NoveliaDownloadCoordinator {
  _FixtureDownloadCoordinator(this.repository, {this.chapterIds});

  final SqliteOfflineRepository repository;
  final List<String>? chapterIds;

  @override
  Future<NoveliaDownloadRun> synchronizeIntent(String intentId) async {
    final intent = repository.intentById(intentId);
    if (intent is! NovelDownloadIntent) {
      throw StateError('Unknown fixture download intent $intentId.');
    }
    final now = DateTime.utc(2026, 8, 18);
    final created = repository.reconcileIntent(
      intentId: intentId,
      knownChapterIds:
          chapterIds ?? fixtureNovel.chapters.map((chapter) => chapter.id),
      now: now,
    );
    for (final initialTask in created) {
      final chapter = fixtureNovel.chapters.firstWhere(
        (chapter) => chapter.id == initialTask.chapterId,
      );
      final originalBytes = chapter.blocks.fold<int>(
        0,
        (total, block) => total + utf8.encode(block.japanese).length,
      );
      final translationBytes =
          chapter.translationState(intent.translationSource) ==
              TranslationState.complete
          ? chapter.blocks.fold<int>(
              0,
              (total, block) =>
                  total +
                  utf8
                      .encode(
                        block.translations[intent.translationSource] ?? '',
                      )
                      .length,
            )
          : null;
      final totalBytes = originalBytes + (translationBytes ?? 0);
      var task = initialTask.beginFetching(now, expectedBytes: totalBytes);
      repository.saveTask(task);
      task = task.reportFetchProgress(now, bytesReceived: totalBytes);
      repository.saveTask(task);
      task = task.beginValidation(now);
      repository.saveTask(task);
      task = task.beginStoring(now);
      repository.saveTask(task);
      final payload = CachedChapterPayload(
        id: 'payload::${task.id}',
        novelId: task.novelId,
        chapterId: task.chapterId,
        index: chapter.index,
        chineseTitle: chapter.chineseTitle,
        japaneseTitle: chapter.japaneseTitle,
        previousChapterId: null,
        nextChapterId: null,
        publishedAt: chapter.publishedAt,
        japaneseBlocks: [for (final block in chapter.blocks) block.japanese],
        translations: {
          task.translationSource: CachedChapterTranslation(
            availability: translationBytes == null
                ? TranslationAvailability.pending
                : TranslationAvailability.complete,
            blocks: translationBytes == null
                ? []
                : [
                    for (final block in chapter.blocks)
                      block.translations[task.translationSource]!,
                  ],
          ),
        },
        fetchedAt: now,
        revision: 'fixture-v1',
      );
      repository.commitDownloadedChapter(
        taskId: task.id,
        payload: payload,
        copy: OfflineChapterCopy(
          id: 'copy::${task.id}',
          novelId: task.novelId,
          chapterId: task.chapterId,
          kind: OfflineCopyKind.offlineDownload,
          translationSource: task.translationSource,
          originalBytes: originalBytes,
          translationBytes: translationBytes,
          storedAt: now,
          intentId: task.intentId,
          payloadId: payload.id,
          revision: 'fixture-v1',
        ),
        now: now,
      );
    }
    final tasks = repository.listTasks(intentId: intentId);
    return NoveliaDownloadRun(
      intentId: intentId,
      availability: CatalogAvailability.available,
      usedCachedToc: false,
      knownChapterCount: fixtureNovel.chapters.length,
      createdTaskCount: created.length,
      refreshedCopyCount: 0,
      refreshFailureCount: 0,
      tasks: tasks,
    );
  }
}

StoredAccountSession _session(String username) {
  String segment(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  final token =
      '${segment({'alg': 'none', 'typ': 'JWT'})}.'
      '${segment({'sub': username, 'role': 'member', 'iat': 1788192000, 'crat': 1788105600, 'exp': 4102444800})}.signature';
  return StoredAccountSession(
    cookieHeader: 'refresh-token=fixture',
    accessToken: token,
  );
}
