import 'dart:io';

import '../core/account/account_session_controller.dart';
import '../core/account/secure_session_store.dart';
import '../core/database/sqlite_offline_repository.dart';
import '../core/offline/offline_models.dart';
import '../core/platform/app_update.dart';
import '../core/platform/app_update_installer.dart';
import '../core/platform/app_version.dart';
import '../core/platform/external_link_launcher.dart';
import '../features/shell/local_library_snapshot.dart';
import '../features/wenku/wenku_epub_store.dart';
import '../gateway/novelia/http_novelia_account_gateway.dart';
import '../gateway/novelia/http_novelia_auth_gateway.dart';
import '../gateway/novelia/http_novelia_gateway.dart';
import '../gateway/novelia/http_novelia_wenku_gateway.dart';
import '../gateway/novelia/novelia_content_coordinator.dart';
import '../gateway/novelia/novelia_download_coordinator.dart';
import '../gateway/novelia/novelia_reader_cache.dart';

const defaultAppCacheLimitBytes = 256 * 1024 * 1024;

/// Production dependency graph constructed once during application startup.
final class NoveliaAppRuntime {
  NoveliaAppRuntime._(
    this._gateway,
    this._authGateway, {
    required this.appVersion,
    required this.repository,
    required this.initialLibrarySnapshot,
    required this.libraryPath,
    required this.accountSessionController,
    required this.accountGateway,
    required this.contentCoordinator,
    required this.wenkuGateway,
    required this.wenkuStore,
    required this.downloadCoordinator,
    required this.externalLinkLauncher,
    required this.updateChecker,
    required this.updateInstaller,
  });

  final AppVersion appVersion;
  final SqliteOfflineRepository repository;
  final LocalLibrarySnapshot initialLibrarySnapshot;
  final String libraryPath;
  final AccountSessionController accountSessionController;
  final HttpNoveliaAccountGateway accountGateway;
  final LiveFirstNoveliaContentCoordinator contentCoordinator;
  final HttpNoveliaWenkuGateway wenkuGateway;
  final WenkuEpubStore wenkuStore;
  final AsyncNoveliaDownloadCoordinator downloadCoordinator;
  final ExternalLinkLauncher externalLinkLauncher;
  final AppUpdateChecker? updateChecker;
  final AppUpdateInstaller? updateInstaller;
  final HttpNoveliaGateway _gateway;
  final HttpNoveliaAuthGateway _authGateway;

  NoveliaReaderCacheLoader get readerCacheLoader =>
      (novelId, chapterId, source) =>
          BackgroundReaderCache.load(libraryPath, novelId, chapterId, source);

  LibrarySnapshotLoader get librarySnapshotLoader =>
      (novels) =>
          LocalLibrarySnapshot.loadInBackground(libraryPath, knownNovels: novels);

  static Future<NoveliaAppRuntime> open() async {
    final appVersion = await const InstalledAppVersion().load();
    final repository = await SqliteOfflineRepository.openApplicationSupport();
    final authGateway = HttpNoveliaAuthGateway();
    final accountSessionController = AccountSessionController(
      gateway: authGateway,
      store: const MethodChannelAccountSessionStore(),
    );
    final gateway = HttpNoveliaGateway(
      accessTokenProvider: accountSessionController.accessToken,
    );
    final wenkuGateway = HttpNoveliaWenkuGateway(
      accessTokenProvider: accountSessionController.accessToken,
    );
    final accountGateway = HttpNoveliaAccountGateway(
      accessTokenProvider: accountSessionController.accessToken,
    );
    final contentCoordinator = LiveFirstNoveliaContentCoordinator(
      gateway: gateway,
      contentRepository: repository,
      canAccessRestrictedContent: () =>
          accountSessionController.snapshot.isSignedIn,
      onChapterCached: ({required novelId, required chapterId}) {
        final cacheLimit =
            repository.appSettings()?.cacheLimitBytes ??
            defaultAppCacheLimitBytes;
        repository.evictCacheTo(
          maxBytes: cacheLimit,
          protectedChapters: {
            ChapterRef(novelId: novelId, chapterId: chapterId),
          },
        );
      },
    );
    final downloadCoordinator = AsyncNoveliaDownloadCoordinator(
      gateway: gateway,
      contentRepository: repository,
      offlineRepository: repository,
      canAccessRestrictedContent: () =>
          accountSessionController.snapshot.isSignedIn,
    );
    repository.evictCacheTo(
      maxBytes:
          repository.appSettings()?.cacheLimitBytes ??
          defaultAppCacheLimitBytes,
    );
    final libraryPath = repository.databasePath!;
    final initialLibrary = await LocalLibrarySnapshot.loadInBackground(
      libraryPath,
    );
    return NoveliaAppRuntime._(
      gateway,
      authGateway,
      appVersion: appVersion,
      repository: repository,
      initialLibrarySnapshot: initialLibrary,
      libraryPath: libraryPath,
      accountSessionController: accountSessionController,
      accountGateway: accountGateway,
      contentCoordinator: contentCoordinator,
      wenkuGateway: wenkuGateway,
      wenkuStore: const WenkuEpubStore(),
      downloadCoordinator: downloadCoordinator,
      externalLinkLauncher: const MethodChannelExternalLinkLauncher(),
      updateChecker: Platform.operatingSystem == 'ohos'
          ? null
          : GitHubAppUpdateChecker(platform: AppUpdatePlatform.current()),
      updateInstaller: Platform.isAndroid
          ? AndroidAppUpdateInstaller()
          : Platform.isMacOS
          ? const MacOsSparkleUpdateInstaller()
          : null,
    );
  }

  void dispose() {
    accountSessionController.dispose();
    _gateway.close();
    _authGateway.close();
    accountGateway.close();
    wenkuGateway.close();
  }
}
