import 'package:flutter/material.dart';

import '../../core/model/reader_models.dart';

class ReaderNavigationTarget {
  const ReaderNavigationTarget({required this.chapter, this.position});

  final ReaderChapterCatalogEntry chapter;
  final ReadingPosition? position;
}

class ReaderChapterCatalogSheet extends StatefulWidget {
  const ReaderChapterCatalogSheet({
    super.key,
    required this.catalog,
    required this.activeChapterId,
    required this.loadedChapterIds,
    required this.loadedChapters,
    required this.bookmarks,
    required this.settings,
    required this.onBookmarkRemoved,
  });

  final List<ReaderChapterCatalogEntry> catalog;
  final String? activeChapterId;
  final Set<String> loadedChapterIds;
  final List<NovelChapter> loadedChapters;
  final List<ReadingPosition> bookmarks;
  final ReaderSettings settings;
  final ValueChanged<ReadingPosition> onBookmarkRemoved;

  @override
  State<ReaderChapterCatalogSheet> createState() => _ChapterCatalogSheetState();
}

class _ChapterCatalogSheetState extends State<ReaderChapterCatalogSheet> {
  static final _whitespace = RegExp(r'\s+');
  late List<ReadingPosition> _bookmarks;
  late List<({String? title, ReaderChapterCatalogEntry? chapter})> _catalogRows;
  late List<
    ({
      ReadingPosition position,
      ReaderChapterCatalogEntry chapter,
      String excerpt,
    })
  >
  _bookmarkRows;

  @override
  void initState() {
    super.initState();
    _bookmarks = List.of(widget.bookmarks);
    _catalogRows = _buildRows();
    _bookmarkRows = _buildBookmarkRows();
  }

  @override
  void didUpdateWidget(covariant ReaderChapterCatalogSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    final catalogChanged = !identical(oldWidget.catalog, widget.catalog);
    final bookmarksChanged = !identical(oldWidget.bookmarks, widget.bookmarks);
    final chaptersChanged = !identical(
      oldWidget.loadedChapters,
      widget.loadedChapters,
    );
    final sourceChanged =
        oldWidget.settings.translationSource !=
        widget.settings.translationSource;
    if (catalogChanged) {
      _catalogRows = _buildRows();
    }
    if (bookmarksChanged) {
      _bookmarks = List.of(widget.bookmarks);
    }
    if (catalogChanged ||
        bookmarksChanged ||
        chaptersChanged ||
        sourceChanged) {
      _bookmarkRows = _buildBookmarkRows();
    }
  }

  List<({String? title, ReaderChapterCatalogEntry? chapter})> _buildRows() {
    final grouped = widget.catalog.any(
      (entry) => entry.sectionTitle != null && entry.sectionTitle!.isNotEmpty,
    );
    if (!grouped) {
      return [
        for (final chapter in widget.catalog) (title: null, chapter: chapter),
      ];
    }
    final rows = <({String? title, ReaderChapterCatalogEntry? chapter})>[];
    String? current;
    for (final chapter in widget.catalog) {
      final title =
          (chapter.sectionTitle == null || chapter.sectionTitle!.isEmpty)
          ? '章节'
          : chapter.sectionTitle!;
      if (title != current) {
        current = title;
        rows.add((title: title, chapter: null));
      }
      rows.add((title: null, chapter: chapter));
    }
    return rows;
  }

  List<
    ({
      ReadingPosition position,
      ReaderChapterCatalogEntry chapter,
      String excerpt,
    })
  >
  _buildBookmarkRows() {
    if (_bookmarks.isEmpty) return const [];
    final chaptersById = {
      for (final chapter in widget.loadedChapters) chapter.id: chapter,
    };
    final catalogById = {
      for (final chapter in widget.catalog) chapter.id: chapter,
    };
    return [
      for (final position in _bookmarks)
        if (catalogById[position.chapterId] case final catalogChapter?)
          (
            position: position,
            chapter: catalogChapter,
            excerpt: _bookmarkExcerpt(
              chaptersById[position.chapterId],
              position,
            ),
          ),
    ];
  }

  String _bookmarkExcerpt(NovelChapter? chapter, ReadingPosition position) {
    final block = chapter?.blocks
        .where((block) => block.id == position.blockId)
        .firstOrNull;
    if (block == null) return '打开后加载已保存段落';
    final translation =
        chapter!.translationState(widget.settings.translationSource) ==
            TranslationState.complete
        ? block.translationFor(widget.settings.translationSource)
        : null;
    final text = (translation ?? block.japanese).replaceAll(_whitespace, ' ');
    return text.length <= 72 ? text : '${text.substring(0, 72)}…';
  }

  @override
  Widget build(BuildContext context) {
    final rows = _catalogRows;
    final bookmarkRows = _bookmarkRows;
    final activeRow = rows
        .indexWhere((row) => row.chapter?.id == widget.activeChapterId)
        .clamp(0, rows.length);
    Widget buildRow(int index) {
      final row = rows[index];
      final chapter = row.chapter;
      if (chapter == null) {
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
          child: Text(
            row.title!,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
        );
      }
      final active = chapter.id == widget.activeChapterId;
      final loaded = widget.loadedChapterIds.contains(chapter.id);
      return ListTile(
        key: ValueKey('catalog-chapter-${chapter.id}'),
        selected: active,
        leading: CircleAvatar(child: Text('${chapter.index}')),
        title: Text(chapter.chineseTitle),
        subtitle: Text(chapter.japaneseTitle, locale: const Locale('ja', 'JP')),
        trailing: active
            ? const Icon(Icons.menu_book_rounded)
            : Icon(
                loaded
                    ? Icons.check_circle_outline_rounded
                    : Icons.cloud_download_outlined,
                semanticLabel: loaded ? '正文已加载' : '点击后加载正文',
              ),
        onTap: () =>
            Navigator.pop(context, ReaderNavigationTarget(chapter: chapter)),
      );
    }

    return DefaultTabController(
      length: 2,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.76,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      '阅读导航',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  Text('${widget.catalog.length} 章 · ${_bookmarks.length} 书签'),
                ],
              ),
            ),
            const TabBar(
              tabs: [
                Tab(key: ValueKey('reader-navigation-chapters'), text: '目录'),
                Tab(key: ValueKey('reader-navigation-bookmarks'), text: '书签'),
              ],
            ),
            const Divider(height: 1),
            Expanded(
              child: TabBarView(
                children: [
                  CustomScrollView(
                    key: const ValueKey('chapter-catalog-list'),
                    center: const ValueKey('catalog-current-chapter'),
                    anchor: activeRow == 0 ? 0 : 0.2,
                    slivers: [
                      SliverList.builder(
                        itemCount: activeRow,
                        itemBuilder: (context, index) =>
                            buildRow(activeRow - index - 1),
                      ),
                      SliverList.builder(
                        key: const ValueKey('catalog-current-chapter'),
                        itemCount: rows.length - activeRow,
                        itemBuilder: (context, index) =>
                            buildRow(activeRow + index),
                      ),
                    ],
                  ),
                  bookmarkRows.isEmpty
                      ? const Center(
                          child: Text(
                            '还没有书签',
                            key: ValueKey('reader-bookmarks-empty'),
                          ),
                        )
                      : ListView.builder(
                          key: const ValueKey('reader-bookmarks-list'),
                          itemCount: bookmarkRows.length,
                          itemBuilder: (context, index) {
                            final bookmark = bookmarkRows[index];
                            return ListTile(
                              key: ValueKey(
                                'reader-bookmark-${bookmark.position.blockId}',
                              ),
                              leading: const Icon(Icons.bookmark_rounded),
                              title: Text(bookmark.chapter.chineseTitle),
                              subtitle: Text(
                                bookmark.excerpt,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: IconButton(
                                key: ValueKey(
                                  'remove-reader-bookmark-'
                                  '${bookmark.position.blockId}',
                                ),
                                tooltip: '删除书签',
                                onPressed: () {
                                  setState(() {
                                    _bookmarks.removeWhere(
                                      (position) =>
                                          position.blockId ==
                                          bookmark.position.blockId,
                                    );
                                    _bookmarkRows = _buildBookmarkRows();
                                  });
                                  widget.onBookmarkRemoved(bookmark.position);
                                },
                                icon: const Icon(Icons.delete_outline_rounded),
                              ),
                              onTap: () => Navigator.pop(
                                context,
                                ReaderNavigationTarget(
                                  chapter: bookmark.chapter,
                                  position: bookmark.position,
                                ),
                              ),
                            );
                          },
                        ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class ReaderTranslationSourceSheet extends StatelessWidget {
  const ReaderTranslationSourceSheet({super.key, required this.selectedSource});

  final TranslationSource selectedSource;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: Text(
              '翻译源',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
          ),
          RadioGroup<TranslationSource>(
            groupValue: selectedSource,
            onChanged: (value) => Navigator.pop(context, value),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final source in TranslationSource.values)
                  RadioListTile<TranslationSource>(
                    key: ValueKey('source-${source.name}'),
                    value: source,
                    title: Text(source.label),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
