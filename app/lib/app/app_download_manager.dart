import 'dart:async';

import '../core/database/sqlite_offline_repository.dart';
import '../core/model/reader_models.dart';
import '../core/offline/offline_models.dart';
import '../features/discover/catalog_models.dart';
import '../features/shell/download_management_screen.dart';
import '../features/shell/shell_view_models.dart';
import '../gateway/novelia/novelia_download_coordinator.dart';

/// Coordinates protected web-novel downloads, intent resume sweeps, and
/// download management actions.
final class NoveliaAppDownloadManager {
  NoveliaAppDownloadManager({
    required this.repository,
    required this.downloadCoordinator,
    required this.isMounted,
    required this.translationSource,
    required this.onRefreshLibrary,
    required this.onFlushLibrary,
    required this.currentDownloads,
    required this.onResumeCompleted,
  });

  final SqliteOfflineRepository repository;
  final NoveliaDownloadCoordinator? downloadCoordinator;
  final bool Function() isMounted;
  final TranslationSource Function() translationSource;
  final void Function() onRefreshLibrary;
  final Future<void> Function() onFlushLibrary;
  final List<LibraryProtectedDownload> Function() currentDownloads;
  final void Function() onResumeCompleted;

  Future<void>? _downloadResume;
  final Set<String> _activeDownloadSyncs = <String>{};
  final Set<String> _pendingDownloadSyncs = <String>{};

  bool get isResuming => _downloadResume != null;

  Future<void> resumeDownloadIntents() {
    final active = _downloadResume;
    if (active != null) return active;
    late final Future<void> resume;
    resume = _runDownloadResume().whenComplete(() {
      if (identical(_downloadResume, resume)) _downloadResume = null;
      // A sweep may change many books. Publish one shelf after the sweep,
      // or keep it dirty until the reader has left the foreground.
      onResumeCompleted();
    });
    _downloadResume = resume;
    return resume;
  }

  Future<void> _runDownloadResume() async {
    final coordinator = downloadCoordinator;
    if (coordinator == null) return;
    for (final intent in repository.listIntents()) {
      if (!isMounted()) return;
      // Explicit actions already in flight satisfy an automatic resume. They
      // must not be queued again just because the app became active.
      if (repository.intentById(intent.id)?.enabled != true ||
          _activeDownloadSyncs.contains(intent.id)) {
        continue;
      }
      await synchronizeIntent(intent.id, retryFailures: true);
    }
  }

  Future<NoveliaDownloadRun?> synchronizeIntent(
    String intentId, {
    bool retryFailures = false,
  }) async {
    final coordinator = downloadCoordinator;
    if (coordinator == null) return null;
    if (!_activeDownloadSyncs.add(intentId)) {
      _pendingDownloadSyncs.add(intentId);
      return null;
    }
    _pendingDownloadSyncs.remove(intentId);
    NoveliaDownloadRun? run;
    try {
      if (retryFailures) {
        final now = DateTime.now().toUtc();
        repository.requeueInterruptedTasks(intentId: intentId, now: now);
      }
      run = await coordinator.synchronizeIntent(intentId);
    } on Object {
      run = null;
    } finally {
      _activeDownloadSyncs.remove(intentId);
      onRefreshLibrary();
    }
    if (isMounted() && _pendingDownloadSyncs.remove(intentId)) {
      unawaited(synchronizeIntent(intentId, retryFailures: true));
    }
    return run;
  }

  Future<void> downloadNovel(CatalogNovel novel) async {
    final source = translationSource();
    NovelDownloadIntent? intent;
    for (final candidate in repository.listIntents()) {
      if (candidate is NovelDownloadIntent &&
          candidate.novelId == novel.id &&
          candidate.translationSource == source) {
        intent = candidate;
        break;
      }
    }
    final now = DateTime.now().toUtc();
    if (intent == null) {
      intent = NovelDownloadIntent(
        id: [
          'novel',
          novel.id,
          source.name,
          '${now.microsecondsSinceEpoch}',
        ].map(Uri.encodeComponent).join('::'),
        novelId: novel.id,
        translationSource: source,
        createdAt: now,
      );
      repository.saveIntent(intent);
    } else if (!intent.enabled) {
      repository.resumeIntent(intent.id, now);
      intent = intent.withEnabled(true);
    }
    // Registering a protected download is the user action. Hydrating the TOC
    // and fetching every chapter can take minutes, so chapter-level failures
    // belong in Download Management instead of turning a valid creation into
    // a misleading "creation failed" toast.
    unawaited(synchronizeIntent(intent.id, retryFailures: true));
    onRefreshLibrary();
  }

  Future<LibraryProtectedDownload?> manageDownload(
    DownloadManagementAction action,
    LibraryProtectedDownload download,
  ) async {
    if (download.intentIds.isEmpty) {
      throw StateError('The protected download has no owning intent.');
    }
    final now = DateTime.now().toUtc();
    final existingIntentIds = [
      for (final intentId in download.intentIds)
        if (repository.intentById(intentId) != null) intentId,
    ];
    if (existingIntentIds.isEmpty) {
      throw StateError('The protected download intent no longer exists.');
    }

    switch (action) {
      case DownloadManagementAction.pause:
        for (final intentId in existingIntentIds) {
          final intent = repository.intentById(intentId)!;
          if (intent.enabled) repository.pauseIntent(intentId, now);
        }
        break;
      case DownloadManagementAction.resume:
      case DownloadManagementAction.retry:
        for (final intentId in existingIntentIds) {
          final intent = repository.intentById(intentId)!;
          if (!intent.enabled) repository.resumeIntent(intentId, now);
          unawaited(synchronizeIntent(intentId, retryFailures: true));
        }
        break;
      case DownloadManagementAction.remove:
        for (final intentId in existingIntentIds) {
          repository.removeIntent(intentId, now);
        }
        break;
    }

    onRefreshLibrary();
    if (action == DownloadManagementAction.remove) return null;
    await onFlushLibrary();
    if (!isMounted()) return null;
    return currentDownloads()
        .where((candidate) => candidate.groupKey == download.groupKey)
        .firstOrNull;
  }
}
