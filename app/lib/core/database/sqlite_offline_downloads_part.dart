part of 'sqlite_offline_repository.dart';

mixin _SqliteDownloadsMixin on _SqliteRepositoryCore {
  void saveIntent(DownloadIntent intent) {
    _checkOpen();
    if (intent.id.isEmpty || intent.novelId.isEmpty) {
      throw ArgumentError('Intent and novel IDs must be non-empty.');
    }
    final kind = intent is ChapterDownloadIntent ? 'chapter' : 'novel';
    final chapterId = switch (intent) {
      ChapterDownloadIntent(:final chapterId) => chapterId,
      NovelDownloadIntent() => null,
    };
    _database.execute(
      '''
      INSERT INTO download_intents (
        id, novel_id, intent_kind, chapter_id, translation_source,
        created_at_us, enabled
      ) VALUES (?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET
        novel_id = excluded.novel_id,
        intent_kind = excluded.intent_kind,
        chapter_id = excluded.chapter_id,
        translation_source = excluded.translation_source,
        created_at_us = excluded.created_at_us,
        enabled = excluded.enabled;
    ''',
      [
        intent.id,
        intent.novelId,
        kind,
        chapterId,
        intent.translationSource.name,
        _timestamp(intent.createdAt),
        _boolean(intent.enabled),
      ],
    );
  }

  DownloadIntent? intentById(String id) {
    _checkOpen();
    final rows = _database.select(
      'SELECT * FROM download_intents WHERE id = ?;',
      [id],
    );
    return rows.isEmpty ? null : _intentFromRow(rows.single);
  }

  List<DownloadIntent> listIntents() {
    _checkOpen();
    return List.unmodifiable(
      _database
          .select('SELECT * FROM download_intents ORDER BY id;')
          .map(_intentFromRow),
    );
  }

  List<DownloadTask> reconcileIntent({
    required String intentId,
    required Iterable<String> knownChapterIds,
    required DateTime now,
  }) {
    _checkOpen();
    return _transaction(() {
      final intent = _requireIntent(intentId);
      final created = <DownloadTask>[];
      final existingStates = <String, String>{
        for (final row in _database.select(
          'SELECT id, state FROM download_tasks WHERE intent_id = ?;',
          [intentId],
        ))
          row['id'] as String: row['state'] as String,
      };
      for (final chapterId in intent.targetChapterIds(knownChapterIds)) {
        final taskId = SqliteOfflineRepository._taskId(
          intentId: intent.id,
          chapterId: chapterId,
          sourceName: intent.translationSource.name,
        );
        final existingState = existingStates[taskId];
        if (existingState != null &&
            existingState != DownloadTaskState.removed.name) {
          continue;
        }
        existingStates[taskId] = DownloadTaskState.queued.name;
        if (existingState == DownloadTaskState.removed.name) {
          _database.execute('DELETE FROM download_tasks WHERE id = ?;', [
            taskId,
          ]);
        }
        final task = DownloadTask.queued(
          id: taskId,
          intentId: intent.id,
          novelId: intent.novelId,
          chapterId: chapterId,
          translationSource: intent.translationSource,
          now: now,
        );
        _insertTask(task);
        created.add(task);
      }
      return List.unmodifiable(created);
    });
  }

  List<DownloadTask> requeueInterruptedTasks({
    required String intentId,
    required DateTime now,
  }) {
    _checkOpen();
    return _transaction(() {
      final intent = _requireIntent(intentId);
      if (!intent.enabled) return const <DownloadTask>[];
      final replacements = <DownloadTask>[
        for (final row in _database.select(
          "SELECT * FROM download_tasks WHERE intent_id = ? AND "
          "(state IN ('fetching', 'validating', 'storing', 'paused') OR "
          "(state = 'failed' AND failure_retryable = 1)) ORDER BY id;",
          [intentId],
        ))
          _taskFromRow(row).requeueForRestart(now),
      ];
      for (final task in replacements) {
        _updateTask(task);
      }
      return List.unmodifiable(replacements);
    });
  }

  void pauseIntent(String intentId, DateTime now) {
    _checkOpen();
    _transaction(() {
      final intent = _requireIntent(intentId);
      _writeIntentEnabled(intent.withEnabled(false));
      for (final task in _listTasks(intentId: intentId)) {
        if (task.state == DownloadTaskState.queued || task.isActive) {
          _updateTask(task.pause(now));
        }
      }
    });
  }

  void resumeIntent(String intentId, DateTime now) {
    _checkOpen();
    _transaction(() {
      final intent = _requireIntent(intentId);
      _writeIntentEnabled(intent.withEnabled(true));
      for (final task in _listTasks(intentId: intentId)) {
        if (task.state == DownloadTaskState.paused) {
          _updateTask(task.resume(now));
        }
      }
    });
  }

  void removeIntent(String intentId, DateTime now) {
    _checkOpen();
    _transaction(() {
      _requireIntent(intentId);
      for (final task in _listTasks(intentId: intentId)) {
        if (task.state != DownloadTaskState.removed) {
          _updateTask(task.remove(now));
        }
      }

      final affectedPayloadIds = _database
          .select(
            'SELECT payload_id FROM offline_chapter_copies '
            'WHERE copy_kind = ? AND intent_id = ? AND payload_id IS NOT NULL;',
            [OfflineCopyKind.offlineDownload.name, intentId],
          )
          .map((row) => _string(row['payload_id']))
          .toList();
      _database.execute(
        'DELETE FROM offline_chapter_copies WHERE copy_kind = ? AND intent_id = ?;',
        [OfflineCopyKind.offlineDownload.name, intentId],
      );
      for (final payloadId in affectedPayloadIds) {
        _deletePayloadIfUnreferenced(payloadId);
      }
      _database.execute('DELETE FROM download_intents WHERE id = ?;', [
        intentId,
      ]);
    });
  }

  DownloadTask? taskById(String id) {
    _checkOpen();
    return _taskById(id);
  }

  DownloadTask? _taskById(String id) {
    final rows = _database.select(
      'SELECT * FROM download_tasks WHERE id = ?;',
      [id],
    );
    return rows.isEmpty ? null : _taskFromRow(rows.single);
  }

  List<DownloadTask> listTasks({String? intentId, String? novelId}) {
    _checkOpen();
    return _listTasks(intentId: intentId, novelId: novelId);
  }

  List<DownloadTask> _listTasks({String? intentId, String? novelId}) {
    final clauses = <String>[];
    final arguments = <Object?>[];
    if (intentId != null) {
      clauses.add('intent_id = ?');
      arguments.add(intentId);
    }
    if (novelId != null) {
      clauses.add('novel_id = ?');
      arguments.add(novelId);
    }
    final where = clauses.isEmpty ? '' : ' WHERE ${clauses.join(' AND ')}';
    return List.unmodifiable(
      _database
          .select('SELECT * FROM download_tasks$where ORDER BY id;', arguments)
          .map(_taskFromRow),
    );
  }

  void saveTask(DownloadTask task) {
    _checkOpen();
    _transaction(() {
      final intent = _requireIntent(task.intentId);
      if (intent.novelId != task.novelId) {
        throw StateError('Task ${task.id} targets a different novel.');
      }
      final existing = _taskById(task.id);
      if (existing == null) {
        if (task.state != DownloadTaskState.queued || task.revision != 0) {
          throw StateError('A new task must begin at queued revision 0.');
        }
        _insertTask(task);
      } else {
        _requireSameTaskIdentity(existing, task);
        if (task.revision != existing.revision + 1) {
          throw StateError(
            'Task ${task.id} has stale revision ${task.revision}; '
            'expected ${existing.revision + 1}.',
          );
        }
        _updateTask(task);
      }
    });
  }

  OfflineChapterCopy commitStoredTask({
    required String taskId,
    required OfflineChapterCopy copy,
    required DateTime now,
  }) {
    _checkOpen();
    return _transaction(() {
      final task = _taskById(taskId);
      if (task == null) throw StateError('Unknown task $taskId.');
      if (task.state != DownloadTaskState.storing) {
        throw StateError('Task $taskId is not ready to store.');
      }
      if (copy.kind != OfflineCopyKind.offlineDownload ||
          copy.intentId != task.intentId ||
          copy.novelId != task.novelId ||
          copy.chapterId != task.chapterId ||
          copy.translationSource != task.translationSource) {
        throw StateError('Stored copy does not match task $taskId.');
      }
      if (_copyById(copy.id) != null) {
        throw StateError('Copy ${copy.id} already exists.');
      }
      _validateCopyPayloadReference(copy);

      final completed = task.markStored(now, copyId: copy.id);
      _insertCopy(copy);
      _updateTask(completed);
      return copy;
    });
  }

  OfflineChapterCopy? copyById(String id) {
    _checkOpen();
    return _copyById(id);
  }

  OfflineChapterCopy? _copyById(String id) {
    final rows = _database.select(
      'SELECT * FROM offline_chapter_copies WHERE id = ?;',
      [id],
    );
    return rows.isEmpty ? null : _copyFromRow(rows.single);
  }

  bool _protectedCopyReferencesPayload(String payloadId) {
    final rows = _database.select(
      'SELECT 1 FROM offline_chapter_copies '
      'WHERE copy_kind = ? AND payload_id = ? LIMIT 1;',
      [OfflineCopyKind.offlineDownload.name, payloadId],
    );
    return rows.isNotEmpty;
  }

  void _deleteCacheCopiesForPayload(String payloadId) {
    _database.execute(
      'DELETE FROM offline_chapter_copies '
      'WHERE copy_kind = ? AND payload_id = ?;',
      [OfflineCopyKind.cacheCopy.name, payloadId],
    );
  }

  List<OfflineChapterCopy> listCopies({
    String? novelId,
    OfflineCopyKind? kind,
  }) {
    _checkOpen();
    final clauses = <String>[];
    final arguments = <Object?>[];
    if (novelId != null) {
      clauses.add('novel_id = ?');
      arguments.add(novelId);
    }
    if (kind != null) {
      clauses.add('copy_kind = ?');
      arguments.add(kind.name);
    }
    final where = clauses.isEmpty ? '' : ' WHERE ${clauses.join(' AND ')}';
    return List.unmodifiable(
      _database
          .select(
            'SELECT * FROM offline_chapter_copies$where ORDER BY id;',
            arguments,
          )
          .map(_copyFromRow),
    );
  }

  void touchCopy(String id, DateTime readAt) {
    _checkOpen();
    final copy = _copyById(id);
    if (copy == null) throw StateError('Unknown copy $id.');
    if (readAt.isBefore(copy.lastReadAt)) {
      throw ArgumentError.value(
        readAt,
        'readAt',
        'Last-read time cannot move backwards.',
      );
    }
    _database.execute(
      'UPDATE offline_chapter_copies SET last_read_at_us = ? WHERE id = ?;',
      [_timestamp(readAt), id],
    );
  }

  @override
  void touchChapterCopies(String novelId, String chapterId, DateTime readAt) {
    _checkOpen();
    final timestamp = _timestamp(readAt);
    _database.execute(
      'UPDATE offline_chapter_copies SET last_read_at_us = ? '
      'WHERE novel_id = ? AND chapter_id = ? AND last_read_at_us < ?;',
      [timestamp, novelId, chapterId, timestamp],
    );
  }

  List<OfflineChapterCopy> evictCacheTo({
    required int maxBytes,
    Set<ChapterRef> protectedChapters = const {},
  }) {
    _checkOpen();
    if (maxBytes < 0) throw ArgumentError.value(maxBytes, 'maxBytes');
    return _transaction(() {
      var cacheBytes = _int(
        _database.select(
          'SELECT COALESCE(SUM(original_bytes + COALESCE(translation_bytes, 0)), 0) '
          'AS bytes FROM offline_chapter_copies WHERE copy_kind = ?;',
          [OfflineCopyKind.cacheCopy.name],
        ).single['bytes'],
      );
      if (cacheBytes <= maxBytes) return const <OfflineChapterCopy>[];
      final candidates = _database
          .select(
            'SELECT * FROM offline_chapter_copies WHERE copy_kind = ? '
            'ORDER BY last_read_at_us, stored_at_us, id;',
            [OfflineCopyKind.cacheCopy.name],
          )
          .map(_copyFromRow)
          .where((copy) => !protectedChapters.contains(copy.chapter));

      final evicted = <OfflineChapterCopy>[];
      for (final copy in candidates) {
        if (cacheBytes <= maxBytes) break;
        _database.execute('DELETE FROM offline_chapter_copies WHERE id = ?;', [
          copy.id,
        ]);
        if (copy.payloadId case final payloadId?) {
          _deletePayloadIfUnreferenced(payloadId);
        }
        cacheBytes -= copy.totalBytes;
        evicted.add(copy);
      }
      return List.unmodifiable(evicted);
    });
  }

  OfflineStorageSummary storageSummary() {
    _checkOpen();
    final rows = _database.select(
      'SELECT novel_id, copy_kind, '
      'COALESCE(SUM(original_bytes + COALESCE(translation_bytes, 0)), 0) AS bytes, '
      'COUNT(DISTINCT chapter_id) AS chapter_count '
      'FROM offline_chapter_copies '
      'GROUP BY novel_id, copy_kind '
      'ORDER BY novel_id;',
    );
    if (rows.isEmpty) {
      return const OfflineStorageSummary(
        cacheBytes: 0,
        offlineDownloadBytes: 0,
        cacheChapterCount: 0,
        offlineDownloadChapterCount: 0,
        perNovel: [],
      );
    }
    final sourceRows = _database.select(
      'SELECT DISTINCT novel_id, translation_source '
      'FROM offline_chapter_copies;',
    );
    final sourcesByNovel = <String, Set<TranslationSource>>{};
    for (final row in sourceRows) {
      final novelId = _string(row['novel_id']);
      (sourcesByNovel[novelId] ??= <TranslationSource>{}).add(
        _enumValue(
          TranslationSource.values,
          row['translation_source'],
          'translation_source',
        ),
      );
    }
    final statsByNovel =
        <
          String,
          ({
            int cacheBytes,
            int downloadBytes,
            int cacheChapters,
            int downloadChapters,
          })
        >{};
    for (final row in rows) {
      final novelId = _string(row['novel_id']);
      final kind = _enumValue(
        OfflineCopyKind.values,
        row['copy_kind'],
        'copy_kind',
      );
      final bytes = _int(row['bytes']);
      final count = _int(row['chapter_count']);
      final prev =
          statsByNovel[novelId] ??
          (
            cacheBytes: 0,
            downloadBytes: 0,
            cacheChapters: 0,
            downloadChapters: 0,
          );
      statsByNovel[novelId] = switch (kind) {
        OfflineCopyKind.cacheCopy => (
          cacheBytes: prev.cacheBytes + bytes,
          downloadBytes: prev.downloadBytes,
          cacheChapters: count,
          downloadChapters: prev.downloadChapters,
        ),
        OfflineCopyKind.offlineDownload => (
          cacheBytes: prev.cacheBytes,
          downloadBytes: prev.downloadBytes + bytes,
          cacheChapters: prev.cacheChapters,
          downloadChapters: count,
        ),
      };
    }
    final sortedIds = statsByNovel.keys.toList()..sort();
    var totalCacheBytes = 0;
    var totalDownloadBytes = 0;
    var totalCacheChapters = 0;
    var totalDownloadChapters = 0;
    final perNovel = <NovelStorageSummary>[];
    for (final novelId in sortedIds) {
      final stat = statsByNovel[novelId]!;
      totalCacheBytes += stat.cacheBytes;
      totalDownloadBytes += stat.downloadBytes;
      totalCacheChapters += stat.cacheChapters;
      totalDownloadChapters += stat.downloadChapters;
      perNovel.add(
        NovelStorageSummary(
          novelId: novelId,
          cacheBytes: stat.cacheBytes,
          offlineDownloadBytes: stat.downloadBytes,
          cacheChapterCount: stat.cacheChapters,
          offlineDownloadChapterCount: stat.downloadChapters,
          translationSources: Set.unmodifiable(
            sourcesByNovel[novelId] ?? const <TranslationSource>{},
          ),
        ),
      );
    }
    return OfflineStorageSummary(
      cacheBytes: totalCacheBytes,
      offlineDownloadBytes: totalDownloadBytes,
      cacheChapterCount: totalCacheChapters,
      offlineDownloadChapterCount: totalDownloadChapters,
      perNovel: List.unmodifiable(perNovel),
    );
  }

  void _insertTask(DownloadTask task) {
    _database.execute('''
      INSERT INTO download_tasks (
        id, intent_id, novel_id, chapter_id, translation_source, state,
        created_at_us, updated_at_us, task_revision, attempt_count,
        bytes_received, total_bytes, failure_kind, failure_message,
        failure_retryable, failure_required_bytes, failure_available_bytes,
        stored_copy_id
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
    ''', _taskArguments(task));
  }

  void _updateTask(DownloadTask task) {
    _database.execute(
      '''
      UPDATE download_tasks SET
        intent_id = ?, novel_id = ?, chapter_id = ?, translation_source = ?,
        state = ?, created_at_us = ?, updated_at_us = ?, task_revision = ?,
        attempt_count = ?, bytes_received = ?, total_bytes = ?,
        failure_kind = ?, failure_message = ?, failure_retryable = ?,
        failure_required_bytes = ?, failure_available_bytes = ?,
        stored_copy_id = ?
      WHERE id = ?;
    ''',
      [..._taskArguments(task).skip(1), task.id],
    );
    if (_database.updatedRows != 1) {
      throw StateError('Task ${task.id} no longer exists.');
    }
  }

  List<Object?> _taskArguments(DownloadTask task) {
    return [
      task.id,
      task.intentId,
      task.novelId,
      task.chapterId,
      task.translationSource.name,
      task.state.name,
      _timestamp(task.createdAt),
      _timestamp(task.updatedAt),
      task.revision,
      task.attemptCount,
      task.bytesReceived,
      task.totalBytes,
      task.failure?.kind.name,
      task.failure?.message,
      task.failure == null ? null : _boolean(task.failure!.retryable),
      task.failure?.requiredBytes,
      task.failure?.availableBytes,
      task.storedCopyId,
    ];
  }

  DownloadTask _taskFromRow(Row row) {
    final failureKind = row['failure_kind'] as String?;
    return DownloadTask.restore(
      id: _string(row['id']),
      intentId: _string(row['intent_id']),
      novelId: _string(row['novel_id']),
      chapterId: _string(row['chapter_id']),
      translationSource: _enumValue(
        TranslationSource.values,
        row['translation_source'],
        'translation_source',
      ),
      state: _enumValue(DownloadTaskState.values, row['state'], 'state'),
      createdAt: _dateTime(row['created_at_us']),
      updatedAt: _dateTime(row['updated_at_us']),
      revision: _int(row['task_revision']),
      attemptCount: _int(row['attempt_count']),
      bytesReceived: _int(row['bytes_received']),
      totalBytes: _nullableInt(row['total_bytes']),
      failure: failureKind == null
          ? null
          : DownloadFailure(
              kind: _enumValue(
                DownloadFailureKind.values,
                failureKind,
                'failure_kind',
              ),
              message: _string(row['failure_message']),
              retryable: _int(row['failure_retryable']) == 1,
              requiredBytes: _nullableInt(row['failure_required_bytes']),
              availableBytes: _nullableInt(row['failure_available_bytes']),
            ),
      storedCopyId: row['stored_copy_id'] as String?,
    );
  }

  void _insertCopy(OfflineChapterCopy copy) {
    _database.execute('''
      INSERT INTO offline_chapter_copies (
        id, novel_id, chapter_id, copy_kind, translation_source,
        original_bytes, translation_bytes, stored_at_us, last_read_at_us,
        intent_id, payload_id, chapter_revision, etag
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
    ''', _copyArguments(copy));
  }

  void _upsertCopy(OfflineChapterCopy copy) {
    _database.execute('''
      INSERT INTO offline_chapter_copies (
        id, novel_id, chapter_id, copy_kind, translation_source,
        original_bytes, translation_bytes, stored_at_us, last_read_at_us,
        intent_id, payload_id, chapter_revision, etag
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET
        novel_id = excluded.novel_id,
        chapter_id = excluded.chapter_id,
        copy_kind = excluded.copy_kind,
        translation_source = excluded.translation_source,
        original_bytes = excluded.original_bytes,
        translation_bytes = excluded.translation_bytes,
        stored_at_us = excluded.stored_at_us,
        last_read_at_us = excluded.last_read_at_us,
        intent_id = excluded.intent_id,
        payload_id = excluded.payload_id,
        chapter_revision = excluded.chapter_revision,
        etag = excluded.etag;
    ''', _copyArguments(copy));
  }

  List<Object?> _copyArguments(OfflineChapterCopy copy) {
    return [
      copy.id,
      copy.novelId,
      copy.chapterId,
      copy.kind.name,
      copy.translationSource.name,
      copy.originalBytes,
      copy.translationBytes,
      _timestamp(copy.storedAt),
      _timestamp(copy.lastReadAt),
      copy.intentId,
      copy.payloadId,
      copy.revision,
      copy.etag,
    ];
  }

  OfflineChapterCopy _copyFromRow(Row row) {
    return OfflineChapterCopy(
      id: _string(row['id']),
      novelId: _string(row['novel_id']),
      chapterId: _string(row['chapter_id']),
      kind: _enumValue(OfflineCopyKind.values, row['copy_kind'], 'copy_kind'),
      translationSource: _enumValue(
        TranslationSource.values,
        row['translation_source'],
        'translation_source',
      ),
      originalBytes: _int(row['original_bytes']),
      translationBytes: _nullableInt(row['translation_bytes']),
      storedAt: _dateTime(row['stored_at_us']),
      lastReadAt: _dateTime(row['last_read_at_us']),
      intentId: row['intent_id'] as String?,
      payloadId: row['payload_id'] as String?,
      revision: row['chapter_revision'] as String?,
      etag: row['etag'] as String?,
    );
  }

  DownloadIntent _intentFromRow(Row row) {
    final commonSource = _enumValue(
      TranslationSource.values,
      row['translation_source'],
      'translation_source',
    );
    return switch (_string(row['intent_kind'])) {
      'chapter' => ChapterDownloadIntent(
        id: _string(row['id']),
        novelId: _string(row['novel_id']),
        chapterId: _string(row['chapter_id']),
        translationSource: commonSource,
        createdAt: _dateTime(row['created_at_us']),
        enabled: _int(row['enabled']) == 1,
      ),
      'novel' => NovelDownloadIntent(
        id: _string(row['id']),
        novelId: _string(row['novel_id']),
        translationSource: commonSource,
        createdAt: _dateTime(row['created_at_us']),
        enabled: _int(row['enabled']) == 1,
      ),
      final kind => throw StateError('Unknown persisted intent kind $kind.'),
    };
  }

  DownloadIntent _requireIntent(String id) {
    final intent = intentById(id);
    if (intent == null) throw StateError('Unknown download intent $id.');
    return intent;
  }

  void _writeIntentEnabled(DownloadIntent intent) {
    _database.execute('UPDATE download_intents SET enabled = ? WHERE id = ?;', [
      _boolean(intent.enabled),
      intent.id,
    ]);
    if (_database.updatedRows != 1) {
      throw StateError('Download intent ${intent.id} no longer exists.');
    }
  }

  static void _requireSameTaskIdentity(
    DownloadTask existing,
    DownloadTask replacement,
  ) {
    if (existing.intentId != replacement.intentId ||
        existing.novelId != replacement.novelId ||
        existing.chapterId != replacement.chapterId ||
        existing.translationSource != replacement.translationSource ||
        existing.createdAt != replacement.createdAt) {
      throw StateError('Task ${existing.id} identity cannot change.');
    }
  }
}
