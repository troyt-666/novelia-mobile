part of 'sqlite_offline_repository.dart';

mixin _SqliteStateMixin on _SqliteRepositoryCore {
  /// Device-local, credential-free views. Session changes never clear these.
  Map<String, dynamic>? remoteListSnapshot(String key) {
    _checkOpen();
    final rows = _database.select(
      'SELECT body_json FROM remote_list_snapshots WHERE snapshot_key = ?;',
      [key],
    );
    if (rows.isEmpty) return null;
    try {
      return jsonDecode(rows.single['body_json'] as String)
          as Map<String, dynamic>;
    } on Object {
      return null;
    }
  }

  void saveRemoteListSnapshot(String key, Map<String, Object?> body) {
    _checkOpen();
    _database.execute(
      'INSERT INTO remote_list_snapshots (snapshot_key, body_json) VALUES (?, ?) '
      'ON CONFLICT(snapshot_key) DO UPDATE SET body_json = excluded.body_json;',
      [key, jsonEncode(body)],
    );
  }

  void saveReadingProgress(LocalReadingProgress progress) {
    _checkOpen();
    SqliteOfflineRepository._validatePosition(
      progress.novelId,
      progress.position,
    );
    _database.execute(
      '''
      INSERT INTO reading_progress (
        novel_id, chapter_id, block_id, intra_block_offset, updated_at_us
      ) VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(novel_id) DO UPDATE SET
        chapter_id = excluded.chapter_id,
        block_id = excluded.block_id,
        intra_block_offset = excluded.intra_block_offset,
        updated_at_us = excluded.updated_at_us;
    ''',
      [
        progress.novelId,
        progress.position.chapterId,
        progress.position.blockId,
        progress.position.intraBlockOffset,
        _timestamp(progress.updatedAt),
      ],
    );
  }

  /// Persist a reader stop with one commit and one consistent restore point.
  void saveReaderPosition(
    LocalReadingProgress progress, {
    bool restoreRoute = true,
  }) {
    _checkOpen();
    _transaction(() {
      saveReadingProgress(progress);
      touchChapterCopies(
        progress.novelId,
        progress.position.chapterId,
        progress.updatedAt,
      );
      if (restoreRoute) {
        saveLastRoute(
          LastRouteState(
            routeName: '/reader',
            novelId: progress.novelId,
            position: progress.position,
            updatedAt: progress.updatedAt,
          ),
        );
      }
    });
  }

  void queueRemoteHistory(RemoteHistoryOutboxEntry entry) {
    _checkOpen();
    _database.execute(
      '''
      INSERT INTO remote_history_outbox (
        novel_id, provider_id, service_novel_id, chapter_id, occurred_at_us
      ) VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(novel_id) DO UPDATE SET
        provider_id = excluded.provider_id,
        service_novel_id = excluded.service_novel_id,
        chapter_id = excluded.chapter_id,
        occurred_at_us = excluded.occurred_at_us
      WHERE excluded.occurred_at_us >= remote_history_outbox.occurred_at_us;
      ''',
      [
        entry.novelId,
        entry.providerId,
        entry.serviceNovelId,
        entry.chapterId,
        _timestamp(entry.occurredAt),
      ],
    );
  }

  List<RemoteHistoryOutboxEntry> listRemoteHistoryOutbox() {
    _checkOpen();
    return List.unmodifiable(
      _database
          .select(
            'SELECT * FROM remote_history_outbox '
            'ORDER BY occurred_at_us, novel_id;',
          )
          .map(
            (row) => RemoteHistoryOutboxEntry(
              novelId: _string(row['novel_id']),
              providerId: _string(row['provider_id']),
              serviceNovelId: _string(row['service_novel_id']),
              chapterId: _string(row['chapter_id']),
              occurredAt: _dateTime(row['occurred_at_us']),
            ),
          ),
    );
  }

  bool removeRemoteHistoryIfUnchanged(RemoteHistoryOutboxEntry entry) {
    _checkOpen();
    _database.execute(
      'DELETE FROM remote_history_outbox '
      'WHERE novel_id = ? AND provider_id = ? AND service_novel_id = ? '
      'AND chapter_id = ? AND occurred_at_us = ?;',
      [
        entry.novelId,
        entry.providerId,
        entry.serviceNovelId,
        entry.chapterId,
        _timestamp(entry.occurredAt),
      ],
    );
    return _database.updatedRows == 1;
  }

  void clearRemoteHistoryOutbox() {
    _checkOpen();
    _database.execute('DELETE FROM remote_history_outbox;');
  }

  LocalReadingProgress? readingProgressFor(String novelId) {
    _checkOpen();
    final rows = _database.select(
      'SELECT * FROM reading_progress WHERE novel_id = ?;',
      [novelId],
    );
    return rows.isEmpty ? null : _progressFromRow(rows.single);
  }

  List<LocalReadingProgress> listReadingProgress() {
    _checkOpen();
    return List.unmodifiable(
      _database
          .select(
            'SELECT * FROM reading_progress '
            'ORDER BY updated_at_us DESC, novel_id;',
          )
          .map(_progressFromRow),
    );
  }

  void saveBookmark(LocalBookmark bookmark) {
    _checkOpen();
    if (bookmark.id.isEmpty) throw ArgumentError.value(bookmark.id, 'id');
    SqliteOfflineRepository._validatePosition(
      bookmark.novelId,
      bookmark.position,
    );
    _database.execute(
      '''
      INSERT INTO bookmarks (
        id, novel_id, chapter_id, block_id, intra_block_offset, created_at_us
      ) VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET
        novel_id = excluded.novel_id,
        chapter_id = excluded.chapter_id,
        block_id = excluded.block_id,
        intra_block_offset = excluded.intra_block_offset,
        created_at_us = excluded.created_at_us;
    ''',
      [
        bookmark.id,
        bookmark.novelId,
        bookmark.position.chapterId,
        bookmark.position.blockId,
        bookmark.position.intraBlockOffset,
        _timestamp(bookmark.createdAt),
      ],
    );
  }

  List<LocalBookmark> listBookmarks({String? novelId}) {
    _checkOpen();
    final where = novelId == null ? '' : ' WHERE novel_id = ?';
    return List.unmodifiable(
      _database
          .select(
            'SELECT * FROM bookmarks$where '
            'ORDER BY created_at_us DESC, id;',
            novelId == null ? const [] : [novelId],
          )
          .map(_bookmarkFromRow),
    );
  }

  void removeBookmark(String id) {
    _checkOpen();
    _database.execute('DELETE FROM bookmarks WHERE id = ?;', [id]);
  }

  void saveLastRoute(LastRouteState state) {
    _checkOpen();
    _database.execute(
      '''
      INSERT INTO last_route_state (
        singleton_id, route_name, novel_id, chapter_id, block_id,
        intra_block_offset, updated_at_us
      ) VALUES (1, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(singleton_id) DO UPDATE SET
        route_name = excluded.route_name,
        novel_id = excluded.novel_id,
        chapter_id = excluded.chapter_id,
        block_id = excluded.block_id,
        intra_block_offset = excluded.intra_block_offset,
        updated_at_us = excluded.updated_at_us;
    ''',
      [
        state.routeName,
        state.novelId,
        state.position?.chapterId,
        state.position?.blockId,
        state.position?.intraBlockOffset,
        _timestamp(state.updatedAt),
      ],
    );
  }

  LastRouteState? lastRoute() {
    _checkOpen();
    final rows = _database.select(
      'SELECT * FROM last_route_state WHERE singleton_id = 1;',
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    final novelId = row['novel_id'] as String?;
    return LastRouteState(
      routeName: _string(row['route_name']),
      novelId: novelId,
      position: novelId == null
          ? null
          : ReadingPosition(
              chapterId: _string(row['chapter_id']),
              blockId: _string(row['block_id']),
              intraBlockOffset: _int(row['intra_block_offset']),
            ),
      updatedAt: _dateTime(row['updated_at_us']),
    );
  }

  void saveRecentSearches(List<String> queries) {
    _checkOpen();
    final normalized = <String>[];
    for (final query in queries) {
      final trimmed = query.trim();
      if (trimmed.isEmpty || normalized.contains(trimmed)) continue;
      normalized.add(trimmed);
      if (normalized.length == 8) break;
    }
    final now = DateTime.now().toUtc().microsecondsSinceEpoch;
    _transaction(() {
      _database.execute('DELETE FROM recent_searches;');
      for (var index = 0; index < normalized.length; index++) {
        _database.execute(
          'INSERT INTO recent_searches '
          '(query, display_order, updated_at_us) VALUES (?, ?, ?);',
          [normalized[index], index, now],
        );
      }
    });
  }

  List<String> recentSearches() {
    _checkOpen();
    return List.unmodifiable(
      _database
          .select(
            'SELECT query FROM recent_searches '
            'ORDER BY display_order ASC LIMIT 8;',
          )
          .map((row) => _string(row['query'])),
    );
  }

  void saveAppSettings(LocalAppSettings settings) {
    _checkOpen();
    final reader = settings.readerSettings;
    _database.execute(
      '''
      INSERT INTO app_settings (
        singleton_id, reading_mode, translation_source, layout_mode,
        reader_palette, font_family, body_bold, chinese_font_size,
        japanese_font_size, line_height, paragraph_spacing, japanese_opacity,
        page_margin, reading_width, column_layout, orientation_preference,
        text_selection_enabled, tap_page_turn_enabled, one_handed_mode,
        theme_preference, notify_new_chapters, cache_limit_bytes, updated_at_us
      ) VALUES (1, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(singleton_id) DO UPDATE SET
        reading_mode = excluded.reading_mode,
        translation_source = excluded.translation_source,
        layout_mode = excluded.layout_mode,
        reader_palette = excluded.reader_palette,
        font_family = excluded.font_family,
        body_bold = excluded.body_bold,
        chinese_font_size = excluded.chinese_font_size,
        japanese_font_size = excluded.japanese_font_size,
        line_height = excluded.line_height,
        paragraph_spacing = excluded.paragraph_spacing,
        japanese_opacity = excluded.japanese_opacity,
        page_margin = excluded.page_margin,
        reading_width = excluded.reading_width,
        column_layout = excluded.column_layout,
        orientation_preference = excluded.orientation_preference,
        text_selection_enabled = excluded.text_selection_enabled,
        tap_page_turn_enabled = excluded.tap_page_turn_enabled,
        one_handed_mode = excluded.one_handed_mode,
        theme_preference = excluded.theme_preference,
        notify_new_chapters = excluded.notify_new_chapters,
        cache_limit_bytes = excluded.cache_limit_bytes,
        updated_at_us = excluded.updated_at_us;
    ''',
      [
        reader.readingMode.name,
        reader.translationSource.name,
        reader.layoutMode.name,
        reader.palette.name,
        reader.fontFamily.name,
        _boolean(reader.bodyBold),
        reader.chineseFontSize,
        reader.japaneseFontSize,
        reader.lineHeight,
        reader.paragraphSpacing,
        reader.japaneseOpacity,
        reader.pageMargin,
        reader.readingWidth,
        reader.columnLayout.name,
        reader.orientationPreference.name,
        _boolean(reader.textSelectionEnabled),
        _boolean(reader.tapPageTurnEnabled),
        _boolean(reader.oneHandedMode),
        settings.themePreference.name,
        0,
        settings.cacheLimitBytes,
        _timestamp(settings.updatedAt),
      ],
    );
  }

  LocalAppSettings? appSettings() {
    _checkOpen();
    final rows = _database.select(
      'SELECT * FROM app_settings WHERE singleton_id = 1;',
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    return LocalAppSettings(
      readerSettings: ReaderSettings(
        readingMode: _enumValue(
          ReadingMode.values,
          row['reading_mode'],
          'reading_mode',
        ),
        translationSource: _enumValue(
          TranslationSource.values,
          row['translation_source'],
          'translation_source',
        ),
        layoutMode: _enumValue(
          ReaderLayoutMode.values,
          row['layout_mode'],
          'layout_mode',
        ),
        palette: _enumValue(
          ReaderPalette.values,
          row['reader_palette'],
          'reader_palette',
        ),
        fontFamily: _enumValue(
          ReaderFontFamily.values,
          row['font_family'],
          'font_family',
        ),
        bodyBold: _int(row['body_bold']) == 1,
        chineseFontSize: _double(row['chinese_font_size']),
        japaneseFontSize: _double(row['japanese_font_size']),
        lineHeight: _double(row['line_height']),
        paragraphSpacing: _double(row['paragraph_spacing']),
        japaneseOpacity: _double(row['japanese_opacity']),
        pageMargin: _double(row['page_margin']),
        readingWidth: _double(row['reading_width']),
        columnLayout: _enumValue(
          ReaderColumnLayout.values,
          row['column_layout'],
          'column_layout',
        ),
        orientationPreference: _enumValue(
          ReaderOrientationPreference.values,
          row['orientation_preference'],
          'orientation_preference',
        ),
        textSelectionEnabled: _int(row['text_selection_enabled']) == 1,
        tapPageTurnEnabled: _int(row['tap_page_turn_enabled']) == 1,
        oneHandedMode: _int(row['one_handed_mode']) == 1,
      ),
      themePreference: _enumValue(
        ThemePreference.values,
        row['theme_preference'],
        'theme_preference',
      ),
      cacheLimitBytes: _int(row['cache_limit_bytes']),
      updatedAt: _dateTime(row['updated_at_us']),
    );
  }

  LocalReadingProgress _progressFromRow(Row row) {
    return LocalReadingProgress(
      novelId: _string(row['novel_id']),
      position: ReadingPosition(
        chapterId: _string(row['chapter_id']),
        blockId: _string(row['block_id']),
        intraBlockOffset: _int(row['intra_block_offset']),
      ),
      updatedAt: _dateTime(row['updated_at_us']),
    );
  }

  LocalBookmark _bookmarkFromRow(Row row) {
    return LocalBookmark(
      id: _string(row['id']),
      novelId: _string(row['novel_id']),
      position: ReadingPosition(
        chapterId: _string(row['chapter_id']),
        blockId: _string(row['block_id']),
        intraBlockOffset: _int(row['intra_block_offset']),
      ),
      createdAt: _dateTime(row['created_at_us']),
    );
  }
}
