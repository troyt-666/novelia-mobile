import 'package:flutter/material.dart';

import '../../core/model/reader_models.dart';

export 'reader_catalog_sheet.dart';
export 'reader_settings_sheet.dart';

class ReaderPaletteColors {
  const ReaderPaletteColors({
    required this.background,
    required this.foreground,
    required this.chrome,
  });

  final Color background;
  final Color foreground;
  final Color chrome;

  static ReaderPaletteColors resolve(
    ReaderPalette palette,
    Brightness systemBrightness,
  ) {
    final effective = palette == ReaderPalette.automatic
        ? systemBrightness == Brightness.dark
              ? ReaderPalette.dark
              : ReaderPalette.paper
        : palette;
    return switch (effective) {
      ReaderPalette.automatic => throw StateError('Palette was not resolved.'),
      ReaderPalette.paper => const ReaderPaletteColors(
        background: Color(0xFFF5F2E8),
        foreground: Color(0xFF252925),
        chrome: Color(0xFFF9F7F0),
      ),
      ReaderPalette.sepia => const ReaderPaletteColors(
        background: Color(0xFFF0E1C2),
        foreground: Color(0xFF3B2D20),
        chrome: Color(0xFFF5E8CF),
      ),
      ReaderPalette.lowLight => const ReaderPaletteColors(
        background: Color(0xFF27302D),
        foreground: Color(0xFFD3D9D2),
        chrome: Color(0xFF303A36),
      ),
      ReaderPalette.dark => const ReaderPaletteColors(
        background: Color(0xFF171A18),
        foreground: Color(0xFFE8ECE8),
        chrome: Color(0xFF202421),
      ),
      ReaderPalette.black => const ReaderPaletteColors(
        background: Color(0xFF000000),
        foreground: Color(0xFFE8E8E8),
        chrome: Color(0xFF0D0D0D),
      ),
    };
  }
}

class ReaderTopChrome extends StatelessWidget {
  const ReaderTopChrome({
    super.key,
    required this.visible,
    required this.title,
    required this.chapterTitle,
    required this.onBack,
    required this.background,
    required this.foreground,
  });

  final bool visible;
  final String title;
  final String chapterTitle;
  final VoidCallback onBack;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 0,
      right: 0,
      top: 0,
      child: IgnorePointer(
        ignoring: !visible,
        child: AnimatedSlide(
          duration: const Duration(milliseconds: 180),
          offset: visible ? Offset.zero : const Offset(0, -1),
          child: AnimatedOpacity(
            key: const ValueKey('reader-top-chrome'),
            duration: const Duration(milliseconds: 140),
            opacity: visible ? 1 : 0,
            child: Material(
              elevation: 1,
              color: background.withValues(alpha: 0.97),
              child: IconTheme(
                data: IconThemeData(color: foreground),
                child: SafeArea(
                  bottom: false,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 64),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        children: [
                          IconButton(
                            key: const ValueKey('reader-back-button'),
                            tooltip: '返回',
                            onPressed: onBack,
                            icon: const Icon(Icons.arrow_back_rounded),
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ).copyWith(color: foreground),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  chapterTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: foreground.withValues(alpha: 0.68),
                                    fontSize: 12,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 16),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class ReaderBottomChrome extends StatefulWidget {
  const ReaderBottomChrome({
    super.key,
    required this.visible,
    required this.mode,
    required this.source,
    required this.bookmarked,
    required this.catalog,
    required this.activeChapterIndex,
    required this.chapterProgress,
    required this.onChapterSelected,
    required this.background,
    required this.foreground,
    required this.onCatalog,
    required this.onMode,
    required this.onSource,
    required this.onSettings,
    required this.onBookmark,
  });

  final bool visible;
  final ReadingMode mode;
  final TranslationSource source;
  final bool bookmarked;
  final List<ReaderChapterCatalogEntry> catalog;
  final int activeChapterIndex;
  final double chapterProgress;
  final ValueChanged<int> onChapterSelected;
  final Color background;
  final Color foreground;
  final VoidCallback onCatalog;
  final VoidCallback onMode;
  final VoidCallback onSource;
  final VoidCallback onSettings;
  final VoidCallback onBookmark;

  @override
  State<ReaderBottomChrome> createState() => _ReaderBottomChromeState();
}

class _ReaderBottomChromeState extends State<ReaderBottomChrome> {
  double? _previewIndex;

  @override
  void didUpdateWidget(ReaderBottomChrome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeChapterIndex != widget.activeChapterIndex ||
        oldWidget.catalog.length != widget.catalog.length) {
      _previewIndex = null;
    }
  }

  int get _displayIndex {
    if (widget.catalog.isEmpty) return 0;
    return (_previewIndex?.round() ?? widget.activeChapterIndex).clamp(
      0,
      widget.catalog.length - 1,
    );
  }

  String get _progressLabel {
    if (widget.catalog.isEmpty) return '暂无章节';
    if (_previewIndex != null) {
      final chapter = widget.catalog[_displayIndex];
      return '第 ${_displayIndex + 1} / ${widget.catalog.length} 章 · '
          '${chapter.chineseTitle}';
    }
    return '第 ${widget.activeChapterIndex + 1} / ${widget.catalog.length} 章 · '
        '本章 ${(widget.chapterProgress * 100).round()}%';
  }

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: IgnorePointer(
        ignoring: !widget.visible,
        child: AnimatedSlide(
          duration: const Duration(milliseconds: 180),
          offset: widget.visible ? Offset.zero : const Offset(0, 1),
          child: AnimatedOpacity(
            key: const ValueKey('reader-bottom-chrome'),
            duration: const Duration(milliseconds: 140),
            opacity: widget.visible ? 1 : 0,
            child: Material(
              elevation: 4,
              color: widget.background.withValues(alpha: 0.97),
              child: IconTheme(
                data: IconThemeData(color: widget.foreground),
                child: DefaultTextStyle.merge(
                  style: TextStyle(color: widget.foreground),
                  child: SafeArea(
                    top: false,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 128),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 52),
                              child: Row(
                              children: [
                                IconButton(
                                  key: const ValueKey(
                                    'previous-chapter-button',
                                  ),
                                  tooltip: '上一章',
                                  onPressed:
                                      widget.catalog.isNotEmpty &&
                                          _displayIndex > 0
                                      ? () => widget.onChapterSelected(
                                          _displayIndex - 1,
                                        )
                                      : null,
                                  icon: const Icon(Icons.skip_previous_rounded),
                                ),
                                Expanded(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Semantics(
                                        key: const ValueKey(
                                          'reader-progress-label',
                                        ),
                                        liveRegion: true,
                                        label: _progressLabel,
                                        child: Text(
                                          _progressLabel,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 11),
                                        ),
                                      ),
                                      if (widget.catalog.length > 1)
                                        SizedBox(
                                          height: 24,
                                          child: SliderTheme(
                                            data: SliderTheme.of(context).copyWith(
                                              trackHeight: 2,
                                              thumbShape:
                                                  const RoundSliderThumbShape(
                                                    enabledThumbRadius: 6,
                                                  ),
                                              overlayShape:
                                                  const RoundSliderOverlayShape(
                                                    overlayRadius: 14,
                                                  ),
                                            ),
                                            child: Slider(
                                              key: const ValueKey(
                                                'reader-chapter-scrubber',
                                              ),
                                              value:
                                                  (_previewIndex ??
                                                          _displayIndex
                                                              .toDouble())
                                                      .clamp(
                                                        0.0,
                                                        (widget.catalog.length -
                                                                1)
                                                            .toDouble(),
                                                      )
                                                      .toDouble(),
                                              min: 0,
                                              max: (widget.catalog.length - 1)
                                                  .toDouble(),
                                              divisions:
                                                  widget.catalog.length - 1,
                                              label: widget
                                                  .catalog[_displayIndex]
                                                  .chineseTitle,
                                              onChanged: (value) {
                                                setState(
                                                  () => _previewIndex = value,
                                                );
                                              },
                                              onChangeEnd: (value) {
                                                final target = value.round();
                                                setState(
                                                  () => _previewIndex = null,
                                                );
                                                if (target !=
                                                    widget.activeChapterIndex) {
                                                  widget.onChapterSelected(
                                                    target,
                                                  );
                                                }
                                              },
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                IconButton(
                                  key: const ValueKey('next-chapter-button'),
                                  tooltip: '下一章',
                                  onPressed:
                                      widget.catalog.isNotEmpty &&
                                          _displayIndex <
                                              widget.catalog.length - 1
                                      ? () => widget.onChapterSelected(
                                          _displayIndex + 1,
                                        )
                                      : null,
                                  icon: const Icon(Icons.skip_next_rounded),
                                ),
                              ],
                            ),
                          ),
                          ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 68),
                            child: Row(
                              children: [
                                _ChromeAction(
                                  key: const ValueKey('catalog-button'),
                                  icon: Icons.format_list_numbered_rounded,
                                  label: '目录',
                                  onTap: widget.onCatalog,
                                ),
                                _ChromeAction(
                                  key: const ValueKey('reading-mode-button'),
                                  icon: Icons.translate_rounded,
                                  label:
                                      widget.mode == ReadingMode.chineseJapanese
                                      ? '中日'
                                      : '中文',
                                  onTap: widget.onMode,
                                ),
                                _ChromeAction(
                                  key: const ValueKey(
                                    'translation-source-button',
                                  ),
                                  icon: Icons.hub_outlined,
                                  label: widget.source.label,
                                  onTap: widget.onSource,
                                ),
                                _ChromeAction(
                                  key: const ValueKey('reader-settings-button'),
                                  icon: Icons.text_fields_rounded,
                                  label: '样式',
                                  onTap: widget.onSettings,
                                ),
                                _ChromeAction(
                                  key: const ValueKey('bookmark-button'),
                                  icon: widget.bookmarked
                                      ? Icons.bookmark_rounded
                                      : Icons.bookmark_border_rounded,
                                  label: widget.bookmarked ? '已书签' : '书签',
                                  onTap: widget.onBookmark,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ChromeAction extends StatelessWidget {
  const _ChromeAction({
    required this.icon,
    required this.label,
    required this.onTap,
    super.key,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Semantics(
        button: true,
        label: label,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 23),
                const SizedBox(height: 4),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
