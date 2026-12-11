part of 'sqlite_offline_repository.dart';

mixin _SqliteCatalogMixin on _SqliteRepositoryCore, _SqliteDownloadsMixin {
  List<CachedNovelOutline> listCachedNovels({Iterable<String>? novelIds}) {
    _checkOpen();
    final ids = novelIds?.toSet().toList();
    if (ids != null && ids.isEmpty) return const [];
    if (ids == null) {
      return List.unmodifiable(
        _database
            .select(
              'SELECT * FROM cached_novels ORDER BY fetched_at_us DESC, id;',
            )
            .map(_outlineFromRow),
      );
    }
    final collected = <CachedNovelOutline>[];
    for (var start = 0; start < ids.length; start += 400) {
      final chunk = ids.sublist(start, math.min(start + 400, ids.length));
      final placeholders = List.filled(chunk.length, '?').join(',');
      collected.addAll(
        _database
            .select(
              'SELECT * FROM cached_novels WHERE id IN ($placeholders);',
              chunk,
            )
            .map(_outlineFromRow),
      );
    }
    collected.sort((a, b) {
      final timeOrder = b.fetchedAt.compareTo(a.fetchedAt);
      return timeOrder != 0 ? timeOrder : a.id.compareTo(b.id);
    });
    return List.unmodifiable(collected);
  }

  CachedNovelOutline? cachedNovelOutline(String novelId) {
    _checkOpen();
    final rows = _database.select('SELECT * FROM cached_novels WHERE id = ?;', [
      novelId,
    ]);
    return rows.isEmpty ? null : _outlineFromRow(rows.single);
  }

  /// Shelf labels/progress do not need to hydrate every book's entire TOC.
  LocalChapterLocation? chapterLocation(String novelId, String chapterId) {
    _checkOpen();
    final rows = _database.select(
      'SELECT c.chinese_title, c.japanese_title, c.chapter_order, s.section_order '
      'FROM cached_toc_chapters c JOIN cached_toc_sections s '
      'ON c.novel_id = s.novel_id AND c.section_id = s.section_id '
      'WHERE c.novel_id = ? AND c.chapter_id = ?;',
      [novelId, chapterId],
    );
    final retained = _retainedChapterRows(novelId);
    final remoteCount = _int(
      _database.select(
        'SELECT COUNT(*) AS count FROM cached_toc_chapters WHERE novel_id = ?;',
        [novelId],
      ).single['count'],
    );
    if (rows.isEmpty) {
      final index = retained.indexWhere(
        (row) => row['chapter_id'] == chapterId,
      );
      if (index < 0) return null;
      return LocalChapterLocation(
        title: _chapterTitle(retained[index]),
        ordinal: remoteCount + index,
        chapterCount: remoteCount + retained.length,
      );
    }
    final row = rows.single;
    final ordinal = _int(
      _database.select(
        'SELECT COUNT(*) AS count FROM cached_toc_chapters c '
        'JOIN cached_toc_sections s '
        'ON c.novel_id = s.novel_id AND c.section_id = s.section_id '
        'WHERE c.novel_id = ? AND (s.section_order < ? '
        'OR (s.section_order = ? AND c.chapter_order < ?));',
        [
          novelId,
          row['section_order'],
          row['section_order'],
          row['chapter_order'],
        ],
      ).single['count'],
    );
    return LocalChapterLocation(
      title: _chapterTitle(row),
      ordinal: ordinal,
      chapterCount: remoteCount + retained.length,
    );
  }

  /// Orders just the chapters represented in a download group. No body or
  /// unrelated book's catalog is read. Chunking also supports older SQLite
  /// builds with a 999-variable limit.
  Map<String, int> chapterOrder(String novelId, Iterable<String> chapterIds) {
    _checkOpen();
    final ids = chapterIds.toSet().toList();
    final rows = <Row>[];
    for (var offset = 0; offset < ids.length; offset += 400) {
      final chunk = ids.skip(offset).take(400).toList();
      rows.addAll(
        _database.select(
          'SELECT c.chapter_id, c.chapter_order, s.section_order '
          'FROM cached_toc_chapters c JOIN cached_toc_sections s '
          'ON c.novel_id = s.novel_id AND c.section_id = s.section_id '
          'WHERE c.novel_id = ? '
          'AND c.chapter_id IN (${List.filled(chunk.length, '?').join(',')});',
          [novelId, ...chunk],
        ),
      );
    }
    rows.sort((a, b) {
      final section = _int(
        a['section_order'],
      ).compareTo(_int(b['section_order']));
      return section != 0
          ? section
          : _int(a['chapter_order']).compareTo(_int(b['chapter_order']));
    });
    final result = <String, int>{};
    for (final row in rows) {
      result[_string(row['chapter_id'])] = result.length;
    }
    if (result.length != ids.length) {
      final requested = ids.toSet();
      for (final row in _retainedChapterRows(novelId)) {
        final id = _string(row['chapter_id']);
        if (requested.contains(id)) result[id] = result.length;
      }
    }
    return result;
  }

  static String _chapterTitle(Row row) {
    final chinese = _string(row['chinese_title']);
    return chinese.isEmpty ? _string(row['japanese_title']) : chinese;
  }

  List<Row> _retainedChapterRows(String novelId) {
    final seen = <String>{};
    return _database
        .select(
          'SELECT p.chapter_id, p.chapter_index, p.chinese_title, p.japanese_title, '
          'p.published_at_us FROM cached_chapter_payloads p '
          'WHERE p.novel_id = ? AND EXISTS (SELECT 1 FROM offline_chapter_copies c '
          'WHERE c.payload_id = p.payload_id) AND NOT EXISTS '
          '(SELECT 1 FROM cached_toc_chapters t '
          'WHERE t.novel_id = p.novel_id AND t.chapter_id = p.chapter_id) '
          'ORDER BY p.chapter_index, p.fetched_at_us DESC;',
          [novelId],
        )
        .where((row) => seen.add(_string(row['chapter_id'])))
        .toList();
  }

  Set<String> payloadIdsMissingIllustrations({String? novelId}) {
    _checkOpen();
    return {
      for (final row in _database.select(
        'SELECT payload_id FROM cached_chapter_payloads WHERE illustrations_complete = 0 '
        '${novelId == null ? '' : 'AND novel_id = ?'};',
        novelId == null ? const [] : [novelId],
      ))
        row['payload_id'] as String,
    };
  }

  CachedNovelDetail? novelDetail(String novelId) {
    _checkOpen();
    final rows = _database.select('SELECT * FROM cached_novels WHERE id = ?;', [
      novelId,
    ]);
    if (rows.isEmpty || rows.single['synopsis'] == null) return null;
    final row = rows.single;
    final sectionRows = _database.select(
      'SELECT * FROM cached_toc_sections WHERE novel_id = ? '
      'ORDER BY section_order;',
      [novelId],
    );
    final chaptersBySection = <String, List<CachedTocChapter>>{};
    for (final chapterRow in _database.select(
      'SELECT * FROM cached_toc_chapters '
      'WHERE novel_id = ? ORDER BY chapter_order;',
      [novelId],
    )) {
      final sectionId = _string(chapterRow['section_id']);
      (chaptersBySection[sectionId] ??= <CachedTocChapter>[]).add(
        CachedTocChapter(
          id: _string(chapterRow['chapter_id']),
          index: _int(chapterRow['chapter_index']),
          chineseTitle: _string(chapterRow['chinese_title']),
          japaneseTitle: _string(chapterRow['japanese_title']),
          publishedAt: _nullableDateTime(chapterRow['published_at_us']),
        ),
      );
    }
    final sections = <CachedTocSection>[
      for (final sectionRow in sectionRows)
        CachedTocSection(
          id: _string(sectionRow['section_id']),
          title: _string(sectionRow['title']),
          chapters:
              chaptersBySection[_string(sectionRow['section_id'])] ?? const [],
        ),
    ];
    // A remote TOC can remove a chapter after it was downloaded. Keep a local
    // entry from the retained payload header, without decoding text or images.
    final retained = <CachedTocChapter>[];
    for (final saved in _retainedChapterRows(novelId)) {
      final id = _string(saved['chapter_id']);
      retained.add(
        CachedTocChapter(
          id: id,
          index: _int(saved['chapter_index']),
          chineseTitle: _string(saved['chinese_title']),
          japaneseTitle: _string(saved['japanese_title']),
          publishedAt: _nullableDateTime(saved['published_at_us']),
        ),
      );
    }
    if (retained.isNotEmpty) {
      sections.add(
        CachedTocSection(
          id: 'local-retained',
          title: '本地保存章节',
          chapters: retained,
        ),
      );
    }
    return CachedNovelDetail(
      outline: _outlineFromRow(row),
      synopsis: _string(row['synopsis']),
      points: _nullableInt(row['points']),
      views: _nullableInt(row['views']),
      originalUrl: row['original_url'] as String?,
      sections: sections,
    );
  }

  CachedChapterPayload? chapterPayload({
    required String novelId,
    required String chapterId,
  }) {
    _checkOpen();
    final rows = _database.select(
      'SELECT * FROM cached_chapter_payloads '
      'WHERE novel_id = ? AND chapter_id = ? '
      'ORDER BY fetched_at_us DESC, payload_id DESC LIMIT 1;',
      [novelId, chapterId],
    );
    return rows.isEmpty ? null : _payloadFromRow(rows.single);
  }

  CachedChapterPayload? chapterPayloadById(String payloadId) {
    _checkOpen();
    return _payloadById(payloadId);
  }

  /// Shelf progress needs the text length, not megabytes of illustration data.
  int chapterBlockCount(String novelId, String chapterId) {
    _checkOpen();
    final rows = _database.select(
      'SELECT json_array_length(japanese_blocks_json) AS block_count '
      'FROM cached_chapter_payloads '
      'WHERE novel_id = ? AND chapter_id = ? '
      'ORDER BY fetched_at_us DESC, payload_id DESC LIMIT 1;',
      [novelId, chapterId],
    );
    if (rows.isEmpty) return 0;
    final count = rows.single['block_count'];
    return count is int ? count : 0;
  }

  bool hasReadableChapterPayload(String payloadId) {
    _checkOpen();
    final rows = _database.select(
      'SELECT json_array_length(japanese_blocks_json) AS block_count '
      'FROM cached_chapter_payloads WHERE payload_id = ?;',
      [payloadId],
    );
    if (rows.isEmpty) return false;
    final count = rows.single['block_count'];
    return count is int && count > 0;
  }

  CachedChapterPayload? downloadedChapterPayload({
    required String novelId,
    required String chapterId,
    required TranslationSource translationSource,
  }) {
    _checkOpen();
    final rows = _database.select(
      'SELECT p.* FROM offline_chapter_copies c '
      'JOIN cached_chapter_payloads p ON p.payload_id = c.payload_id '
      'WHERE c.novel_id = ? AND c.chapter_id = ? AND c.translation_source = ? '
      'AND c.copy_kind = ? ORDER BY c.stored_at_us DESC, c.id DESC LIMIT 1;',
      [
        novelId,
        chapterId,
        translationSource.name,
        OfflineCopyKind.offlineDownload.name,
      ],
    );
    return rows.isEmpty ? null : _payloadFromRow(rows.single);
  }

  void upsertNovelOutline(CachedNovelOutline outline) {
    _checkOpen();
    _upsertNovelOutline(outline);
  }

  void upsertNovelOutlines(Iterable<CachedNovelOutline> outlines) {
    _checkOpen();
    _transaction(() {
      for (final outline in outlines) {
        _upsertNovelOutline(outline);
      }
    });
  }

  void upsertNovelDetail(CachedNovelDetail detail) {
    _checkOpen();
    _transaction(() {
      _upsertNovelOutline(detail.outline);
      _database.execute(
        'UPDATE cached_novels SET synopsis = ?, points = ?, views = ?, '
        'original_url = ? WHERE id = ?;',
        [
          detail.synopsis,
          detail.points,
          detail.views,
          detail.originalUrl,
          detail.outline.id,
        ],
      );
      // Foreground refresh and download resume often receive the same TOC.
      // Compare stored metadata, not novelDetail(), which also adds retained
      // offline chapters that are intentionally absent from the remote TOC.
      if (_tocMatches(detail)) return;
      _database.execute('DELETE FROM cached_toc_sections WHERE novel_id = ?;', [
        detail.outline.id,
      ]);
      final insertSection = _database.prepare(
        'INSERT INTO cached_toc_sections '
        '(novel_id, section_id, section_order, title) VALUES (?, ?, ?, ?);',
      );
      final insertChapter = _database.prepare(
        'INSERT INTO cached_toc_chapters '
        '(novel_id, chapter_id, section_id, chapter_order, chapter_index, '
        'chinese_title, japanese_title, published_at_us) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?);',
      );
      try {
        for (
          var sectionOrder = 0;
          sectionOrder < detail.sections.length;
          sectionOrder++
        ) {
          final section = detail.sections[sectionOrder];
          insertSection.execute([
            detail.outline.id,
            section.id,
            sectionOrder,
            section.title,
          ]);
          for (
            var chapterOrder = 0;
            chapterOrder < section.chapters.length;
            chapterOrder++
          ) {
            final chapter = section.chapters[chapterOrder];
            insertChapter.execute([
              detail.outline.id,
              chapter.id,
              section.id,
              chapterOrder,
              chapter.index,
              chapter.chineseTitle,
              chapter.japaneseTitle,
              chapter.publishedAt == null
                  ? null
                  : _timestamp(chapter.publishedAt!),
            ]);
          }
        }
      } finally {
        insertSection.close();
        insertChapter.close();
      }
    });
  }

  bool _tocMatches(CachedNovelDetail detail) {
    final sections = _database.select(
      'SELECT section_id, title FROM cached_toc_sections '
      'WHERE novel_id = ? ORDER BY section_order;',
      [detail.outline.id],
    );
    if (sections.length != detail.sections.length) return false;
    for (var i = 0; i < sections.length; i++) {
      if (sections[i]['section_id'] != detail.sections[i].id ||
          sections[i]['title'] != detail.sections[i].title) {
        return false;
      }
    }
    final chapters = _database.select(
      'SELECT c.* FROM cached_toc_chapters c JOIN cached_toc_sections s '
      'ON c.novel_id = s.novel_id AND c.section_id = s.section_id '
      'WHERE c.novel_id = ? ORDER BY s.section_order, c.chapter_order;',
      [detail.outline.id],
    );
    var index = 0;
    for (final section in detail.sections) {
      for (final chapter in section.chapters) {
        if (index >= chapters.length) return false;
        final row = chapters[index++];
        if (row['section_id'] != section.id ||
            row['chapter_id'] != chapter.id ||
            row['chapter_index'] != chapter.index ||
            row['chinese_title'] != chapter.chineseTitle ||
            row['japanese_title'] != chapter.japaneseTitle ||
            row['published_at_us'] !=
                chapter.publishedAt?.microsecondsSinceEpoch) {
          return false;
        }
      }
    }
    return index == chapters.length;
  }

  void cacheChapterPayload({
    required CachedChapterPayload payload,
    required OfflineChapterCopy copy,
  }) {
    _checkOpen();
    _transaction(() {
      _validatePayloadCopy(
        payload: payload,
        copy: copy,
        expectedKind: OfflineCopyKind.cacheCopy,
      );
      final existing = _copyById(copy.id);
      if (existing != null && existing.kind != OfflineCopyKind.cacheCopy) {
        throw StateError('A Cache Copy cannot replace a protected copy.');
      }
      if (existing != null &&
          (existing.novelId != copy.novelId ||
              existing.chapterId != copy.chapterId ||
              existing.translationSource != copy.translationSource)) {
        throw StateError('A Cache Copy ID cannot change content identity.');
      }
      if (_protectedCopyReferencesPayload(payload.id)) {
        _upsertChapterPayload(payload);
        _deleteCacheCopiesForPayload(payload.id);
        return;
      }
      final replacedPayloadIds = <String>{?existing?.payloadId};
      final duplicates = _database.select(
        'SELECT id, payload_id FROM offline_chapter_copies '
        'WHERE copy_kind = ? AND novel_id = ? AND chapter_id = ? '
        'AND translation_source = ? AND id <> ?;',
        [
          OfflineCopyKind.cacheCopy.name,
          copy.novelId,
          copy.chapterId,
          copy.translationSource.name,
          copy.id,
        ],
      );
      for (final duplicate in duplicates) {
        final payloadId = duplicate['payload_id'] as String?;
        if (payloadId != null) replacedPayloadIds.add(payloadId);
        _database.execute('DELETE FROM offline_chapter_copies WHERE id = ?;', [
          _string(duplicate['id']),
        ]);
      }
      _upsertChapterPayload(payload);
      _upsertCopy(copy);
      for (final oldPayloadId in replacedPayloadIds) {
        if (oldPayloadId != payload.id) {
          _deletePayloadIfUnreferenced(oldPayloadId);
        }
      }
    });
  }

  OfflineChapterCopy commitDownloadedChapter({
    required String taskId,
    required CachedChapterPayload payload,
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
      if (copy.intentId != task.intentId ||
          copy.novelId != task.novelId ||
          copy.chapterId != task.chapterId ||
          copy.translationSource != task.translationSource) {
        throw StateError('Stored copy does not match task $taskId.');
      }
      _validatePayloadCopy(
        payload: payload,
        copy: copy,
        expectedKind: OfflineCopyKind.offlineDownload,
      );
      if (_copyById(copy.id) != null) {
        throw StateError('Copy ${copy.id} already exists.');
      }

      final completed = task.markStored(now, copyId: copy.id);
      _upsertChapterPayload(payload);
      _insertCopy(copy);
      _updateTask(completed);
      return copy;
    });
  }

  OfflineChapterCopy refreshDownloadedChapter({
    required String taskId,
    required CachedChapterPayload payload,
    required OfflineChapterCopy copy,
  }) {
    _checkOpen();
    return _transaction(() {
      final task = _taskById(taskId);
      if (task == null) throw StateError('Unknown task $taskId.');
      if (task.state != DownloadTaskState.stored || task.storedCopyId == null) {
        throw StateError('Task $taskId has not stored a chapter download.');
      }
      final existing = _copyById(task.storedCopyId!);
      if (existing == null ||
          existing.kind != OfflineCopyKind.offlineDownload) {
        throw StateError('Task $taskId has no protected stored copy.');
      }
      if (copy.id != existing.id ||
          copy.kind != OfflineCopyKind.offlineDownload ||
          copy.intentId != existing.intentId ||
          copy.novelId != existing.novelId ||
          copy.chapterId != existing.chapterId ||
          copy.translationSource != existing.translationSource ||
          copy.intentId != task.intentId ||
          copy.novelId != task.novelId ||
          copy.chapterId != task.chapterId ||
          copy.translationSource != task.translationSource ||
          copy.storedAt.isBefore(existing.storedAt) ||
          copy.lastReadAt.isBefore(existing.lastReadAt)) {
        throw StateError('Refreshed copy does not match stored task $taskId.');
      }
      _validatePayloadCopy(
        payload: payload,
        copy: copy,
        expectedKind: OfflineCopyKind.offlineDownload,
      );

      final oldPayloadId = existing.payloadId;
      final oldPayload = oldPayloadId == null
          ? null
          : _payloadById(oldPayloadId);
      if (oldPayload != null &&
          payload.fetchedAt.isBefore(oldPayload.fetchedAt)) {
        throw StateError('A protected download cannot refresh to older data.');
      }
      _upsertChapterPayload(payload);
      _upsertCopy(copy);
      if (oldPayloadId != null && oldPayloadId != payload.id) {
        _deletePayloadIfUnreferenced(oldPayloadId);
      }
      return copy;
    });
  }

  void removeCachedNovel(String novelId) {
    _checkOpen();
    _transaction(() {
      final preserveManifest =
          _database.select(
            'SELECT EXISTS('
            'SELECT 1 FROM offline_chapter_copies '
            'WHERE novel_id = ? AND copy_kind = ?'
            ') OR EXISTS('
            'SELECT 1 FROM download_intents WHERE novel_id = ?'
            ') AS preserve_manifest;',
            [novelId, OfflineCopyKind.offlineDownload.name, novelId],
          ).single['preserve_manifest'] ==
          1;
      _database.execute(
        'DELETE FROM offline_chapter_copies '
        'WHERE novel_id = ? AND copy_kind = ?;',
        [novelId, OfflineCopyKind.cacheCopy.name],
      );
      if (!preserveManifest) {
        _database.execute('DELETE FROM cached_novels WHERE id = ?;', [novelId]);
      }
      _database.execute(
        'DELETE FROM cached_chapter_payloads AS payload '
        'WHERE payload.novel_id = ? AND NOT EXISTS ('
        'SELECT 1 FROM offline_chapter_copies AS copy '
        'WHERE copy.payload_id = payload.payload_id '
        'AND copy.copy_kind = ?);',
        [novelId, OfflineCopyKind.offlineDownload.name],
      );
    });
  }

  void _upsertNovelOutline(CachedNovelOutline outline) {
    _database.execute(
      '''
      INSERT INTO cached_novels (
        id, chinese_title, japanese_title, author, content_source,
        publication_state, chapter_count, word_count, updated_at_us, tags_json,
        coverage_json, synopsis, points, views, original_url, fetched_at_us,
        record_revision, etag
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, NULL, NULL, NULL, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET
        chinese_title = excluded.chinese_title,
        japanese_title = excluded.japanese_title,
        author = excluded.author,
        content_source = excluded.content_source,
        publication_state = excluded.publication_state,
        chapter_count = excluded.chapter_count,
        word_count = excluded.word_count,
        updated_at_us = excluded.updated_at_us,
        tags_json = excluded.tags_json,
        coverage_json = excluded.coverage_json,
        fetched_at_us = excluded.fetched_at_us,
        record_revision = excluded.record_revision,
        etag = excluded.etag;
      ''',
      [
        outline.id,
        outline.chineseTitle,
        outline.japaneseTitle,
        outline.author,
        outline.contentSource,
        outline.publicationState.name,
        outline.chapterCount,
        outline.wordCount,
        outline.updatedAt == null ? null : _timestamp(outline.updatedAt!),
        jsonEncode(outline.tags),
        _encodeCoverage(outline.translationCoverage),
        _timestamp(outline.fetchedAt),
        outline.revision,
        outline.etag,
      ],
    );
  }

  CachedNovelOutline _outlineFromRow(Row row) {
    return CachedNovelOutline(
      id: _string(row['id']),
      chineseTitle: _string(row['chinese_title']),
      japaneseTitle: _string(row['japanese_title']),
      author: _string(row['author']),
      contentSource: _string(row['content_source']),
      publicationState: _enumValue(
        CachedNovelState.values,
        row['publication_state'],
        'publication_state',
      ),
      chapterCount: _nullableInt(row['chapter_count']),
      wordCount: _nullableInt(row['word_count']),
      updatedAt: _nullableDateTime(row['updated_at_us']),
      tags: _decodeStringList(row['tags_json'], 'tags_json'),
      translationCoverage: _decodeCoverage(row['coverage_json']),
      fetchedAt: _dateTime(row['fetched_at_us']),
      revision: row['record_revision'] as String?,
      etag: row['etag'] as String?,
    );
  }

  void _upsertChapterPayload(CachedChapterPayload payload) {
    final existing = _payloadById(payload.id);
    if (existing != null &&
        (existing.novelId != payload.novelId ||
            existing.chapterId != payload.chapterId ||
            existing.revision != payload.revision ||
            existing.etag != payload.etag)) {
      throw StateError('Chapter payload ${payload.id} identity cannot change.');
    }
    _database.execute(
      '''
      INSERT INTO cached_chapter_payloads (
        payload_id, novel_id, chapter_id, chapter_index, chinese_title,
        japanese_title, previous_chapter_id, next_chapter_id, published_at_us,
        japanese_blocks_json, translations_json, fetched_at_us,
        chapter_revision, etag, illustrations_json, illustrations_complete
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(payload_id) DO UPDATE SET
        novel_id = excluded.novel_id,
        chapter_id = excluded.chapter_id,
        chapter_index = excluded.chapter_index,
        chinese_title = excluded.chinese_title,
        japanese_title = excluded.japanese_title,
        previous_chapter_id = excluded.previous_chapter_id,
        next_chapter_id = excluded.next_chapter_id,
        published_at_us = excluded.published_at_us,
        japanese_blocks_json = excluded.japanese_blocks_json,
        translations_json = excluded.translations_json,
        fetched_at_us = excluded.fetched_at_us,
        chapter_revision = excluded.chapter_revision,
        etag = excluded.etag,
        illustrations_json = excluded.illustrations_json,
        illustrations_complete = excluded.illustrations_complete;
      ''',
      [
        payload.id,
        payload.novelId,
        payload.chapterId,
        payload.index,
        payload.chineseTitle,
        payload.japaneseTitle,
        payload.previousChapterId,
        payload.nextChapterId,
        payload.publishedAt == null ? null : _timestamp(payload.publishedAt!),
        jsonEncode(payload.japaneseBlocks),
        _encodeTranslations(payload.translations),
        _timestamp(payload.fetchedAt),
        payload.revision,
        payload.etag,
        jsonEncode({
          for (final entry in {
            ...?existing?.illustrations,
            ...payload.illustrations,
          }.entries)
            entry.key: base64Encode(entry.value),
        }),
        payload.withIllustrations({
              ...?existing?.illustrations,
              ...payload.illustrations,
            }).illustrationsComplete
            ? 1
            : 0,
      ],
    );
  }

  CachedChapterPayload? _payloadById(String payloadId) {
    final rows = _database.select(
      'SELECT * FROM cached_chapter_payloads WHERE payload_id = ?;',
      [payloadId],
    );
    return rows.isEmpty ? null : _payloadFromRow(rows.single);
  }

  CachedChapterPayload _payloadFromRow(Row row) {
    return CachedChapterPayload(
      id: _string(row['payload_id']),
      novelId: _string(row['novel_id']),
      chapterId: _string(row['chapter_id']),
      index: _int(row['chapter_index']),
      chineseTitle: _string(row['chinese_title']),
      japaneseTitle: _string(row['japanese_title']),
      previousChapterId: row['previous_chapter_id'] as String?,
      nextChapterId: row['next_chapter_id'] as String?,
      publishedAt: _nullableDateTime(row['published_at_us']),
      japaneseBlocks: _decodeStringList(
        row['japanese_blocks_json'],
        'japanese_blocks_json',
      ),
      translations: _decodeTranslations(row['translations_json']),
      fetchedAt: _dateTime(row['fetched_at_us']),
      revision: row['chapter_revision'] as String?,
      etag: row['etag'] as String?,
      illustrations: {
        for (final entry
            in (jsonDecode(_string(row['illustrations_json']))
                    as Map<String, dynamic>)
                .entries)
          entry.key: base64Decode(entry.value as String),
      },
    );
  }

  @override
  void _validateCopyPayloadReference(OfflineChapterCopy copy) {
    final payloadId = copy.payloadId;
    if (payloadId == null) return;
    final payload = _payloadById(payloadId);
    if (payload == null) {
      throw StateError('Copy ${copy.id} references a missing chapter payload.');
    }
    _validatePayloadCopy(payload: payload, copy: copy, expectedKind: copy.kind);
  }

  static void _validatePayloadCopy({
    required CachedChapterPayload payload,
    required OfflineChapterCopy copy,
    required OfflineCopyKind expectedKind,
  }) {
    if (copy.kind != expectedKind ||
        copy.payloadId != payload.id ||
        copy.novelId != payload.novelId ||
        copy.chapterId != payload.chapterId ||
        copy.revision != payload.revision ||
        copy.etag != payload.etag) {
      throw StateError('Offline copy does not identify the supplied payload.');
    }
    final translation = payload.translationFor(copy.translationSource);
    final hasCompleteTranslation =
        translation?.availability == TranslationAvailability.complete;
    if (copy.hasTranslation != hasCompleteTranslation) {
      throw StateError(
        'Offline copy translation availability disagrees with its payload.',
      );
    }
  }

  @override
  void _deletePayloadIfUnreferenced(String payloadId) {
    _database.execute(
      'DELETE FROM cached_chapter_payloads AS payload '
      'WHERE payload.payload_id = ? AND NOT EXISTS ('
      'SELECT 1 FROM offline_chapter_copies AS copy '
      'WHERE copy.payload_id = payload.payload_id);',
      [payloadId],
    );
  }

  static String _encodeCoverage(List<CachedTranslationCoverage> coverage) {
    final sorted = [...coverage]
      ..sort((a, b) => a.source.index.compareTo(b.source.index));
    return jsonEncode([
      for (final item in sorted)
        {
          'source': item.source.name,
          'translatedChapters': item.translatedChapters,
          'totalChapters': item.totalChapters,
        },
    ]);
  }

  static List<CachedTranslationCoverage> _decodeCoverage(Object? stored) {
    final decoded = _decodeJson(stored, 'coverage_json');
    if (decoded is! List<Object?>) {
      throw StateError('Invalid coverage_json structure.');
    }
    final coverage = <CachedTranslationCoverage>[];
    for (final item in decoded) {
      if (item is! Map<String, Object?>) {
        throw StateError('Invalid coverage_json item.');
      }
      coverage.add(
        CachedTranslationCoverage(
          source: _enumValue(
            TranslationSource.values,
            item['source'],
            'coverage source',
          ),
          translatedChapters: _nullableInt(item['translatedChapters']),
          totalChapters: _nullableInt(item['totalChapters']),
        ),
      );
    }
    return coverage;
  }

  static String _encodeTranslations(
    Map<TranslationSource, CachedChapterTranslation> translations,
  ) {
    final sources = translations.keys.toList()
      ..sort((a, b) => a.index.compareTo(b.sourceIndex));
    return jsonEncode({
      for (final source in sources)
        source.name: {
          'availability': translations[source]!.availability.name,
          'blocks': translations[source]!.blocks,
        },
    });
  }

  static Map<TranslationSource, CachedChapterTranslation> _decodeTranslations(
    Object? stored,
  ) {
    final decoded = _decodeJson(stored, 'translations_json');
    if (decoded is! Map<String, Object?>) {
      throw StateError('Invalid translations_json structure.');
    }
    final translations = <TranslationSource, CachedChapterTranslation>{};
    for (final entry in decoded.entries) {
      final source = _enumValue(
        TranslationSource.values,
        entry.key,
        'translation source',
      );
      final value = entry.value;
      if (value is! Map<String, Object?>) {
        throw StateError('Invalid translations_json item.');
      }
      translations[source] = CachedChapterTranslation(
        availability: _enumValue(
          TranslationAvailability.values,
          value['availability'],
          'translation availability',
        ),
        blocks: _stringList(value['blocks'], 'translations_json blocks'),
      );
    }
    return translations;
  }

  static List<String> _decodeStringList(Object? stored, String column) {
    return _stringList(_decodeJson(stored, column), column);
  }

  static List<String> _stringList(Object? decoded, String column) {
    if (decoded is! List<Object?> || decoded.any((item) => item is! String)) {
      throw StateError('Invalid $column string array.');
    }
    return decoded.cast<String>();
  }

  static Object? _decodeJson(Object? stored, String column) {
    try {
      return jsonDecode(_string(stored));
    } on FormatException {
      throw StateError('Corrupt JSON in $column.');
    }
  }
}

extension on TranslationSource {
  int get sourceIndex => index;
}
