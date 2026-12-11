import 'package:flutter/material.dart';

import '../../core/model/reader_models.dart';

class ReaderSettingsSheet extends StatefulWidget {
  const ReaderSettingsSheet({
    super.key,
    required this.settings,
    required this.onPreview,
  });

  final ReaderSettings settings;
  final ValueChanged<ReaderSettings> onPreview;

  @override
  State<ReaderSettingsSheet> createState() => _ReaderSettingsSheetState();
}

class _ReaderSettingsSheetState extends State<ReaderSettingsSheet> {
  late ReaderSettings _draft;

  @override
  void initState() {
    super.initState();
    _draft = widget.settings;
  }

  void _update(ReaderSettings settings) {
    setState(() => _draft = settings);
    widget.onPreview(settings);
  }

  void _resetAppearance() {
    _update(
      _draft.copyWith(
        palette: ReaderPalette.automatic,
        fontFamily: ReaderFontFamily.systemSans,
        bodyBold: false,
        chineseFontSize: 22,
        japaneseFontSize: 16,
        lineHeight: 1.8,
        paragraphSpacing: 15,
        japaneseOpacity: 0.56,
        pageMargin: 24,
        readingWidth: 720,
        columnLayout: ReaderColumnLayout.automatic,
        orientationPreference: ReaderOrientationPreference.followDevice,
      ),
    );
  }

  String _paletteLabel(ReaderPalette palette) {
    return switch (palette) {
      ReaderPalette.automatic => '自动',
      ReaderPalette.paper => '纸张',
      ReaderPalette.sepia => '棕褐',
      ReaderPalette.lowLight => '低光',
      ReaderPalette.dark => '深色',
      ReaderPalette.black => '纯黑',
    };
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.72,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 12, 10),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    '阅读样式',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                  ),
                ),
                TextButton(
                  key: const ValueKey('settings-reset-appearance'),
                  onPressed: _resetAppearance,
                  child: const Text('重置'),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
              children: [
                const _SectionLabel('内容'),
                const SizedBox(height: 10),
                SegmentedButton<ReadingMode>(
                  key: const ValueKey('settings-reading-mode'),
                  segments: [
                    for (final mode in ReadingMode.values)
                      ButtonSegment(value: mode, label: Text(mode.label)),
                  ],
                  selected: {_draft.readingMode},
                  onSelectionChanged: (selection) {
                    _update(_draft.copyWith(readingMode: selection.single));
                  },
                ),
                const SizedBox(height: 22),
                const _SectionLabel('布局'),
                const SizedBox(height: 10),
                SegmentedButton<ReaderLayoutMode>(
                  key: const ValueKey('settings-layout-mode'),
                  segments: const [
                    ButtonSegment(
                      value: ReaderLayoutMode.scroll,
                      icon: Icon(Icons.swap_vert_rounded),
                      label: Text('滚动'),
                    ),
                    ButtonSegment(
                      value: ReaderLayoutMode.pages,
                      icon: Icon(Icons.menu_book_rounded),
                      label: Text('翻页'),
                    ),
                  ],
                  selected: {_draft.layoutMode},
                  onSelectionChanged: (selection) {
                    _update(_draft.copyWith(layoutMode: selection.single));
                  },
                ),
                const SizedBox(height: 22),
                const _SectionLabel('交互'),
                SwitchListTile(
                  key: const ValueKey('settings-text-selection'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('允许选择文本'),
                  subtitle: const Text('关闭后，长按或拖动不会选中文字'),
                  value: _draft.textSelectionEnabled,
                  onChanged: (value) {
                    _update(_draft.copyWith(textSelectionEnabled: value));
                  },
                ),
                SwitchListTile(
                  key: const ValueKey('settings-tap-page-turn'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('点击两侧翻页'),
                  subtitle: const Text('关闭后仍可滑动、拖动或使用键盘翻页'),
                  value: _draft.tapPageTurnEnabled,
                  onChanged: (value) {
                    _update(_draft.copyWith(tapPageTurnEnabled: value));
                  },
                ),
                SwitchListTile(
                  key: const ValueKey('settings-one-handed-mode'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('单手模式'),
                  subtitle: const Text('点击左侧或右侧都翻到下一页，中间仍打开菜单'),
                  value: _draft.oneHandedMode,
                  onChanged: _draft.tapPageTurnEnabled
                      ? (value) =>
                            _update(_draft.copyWith(oneHandedMode: value))
                      : null,
                ),
                const SizedBox(height: 10),
                const _SectionLabel('页面配色'),
                const SizedBox(height: 10),
                Wrap(
                  key: const ValueKey('settings-reader-palette'),
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    for (final palette in ReaderPalette.values)
                      ChoiceChip(
                        key: ValueKey('reader-palette-${palette.name}'),
                        label: Text(_paletteLabel(palette)),
                        selected: _draft.palette == palette,
                        onSelected: (_) {
                          _update(_draft.copyWith(palette: palette));
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 22),
                const _SectionLabel('字体'),
                const SizedBox(height: 10),
                SegmentedButton<ReaderFontFamily>(
                  key: const ValueKey('settings-font-family'),
                  segments: const [
                    ButtonSegment(
                      value: ReaderFontFamily.systemSans,
                      label: Text('无衬线'),
                    ),
                    ButtonSegment(
                      value: ReaderFontFamily.systemSerif,
                      label: Text('衬线'),
                    ),
                  ],
                  selected: {_draft.fontFamily},
                  onSelectionChanged: (selection) {
                    _update(_draft.copyWith(fontFamily: selection.single));
                  },
                ),
                SwitchListTile(
                  key: const ValueKey('settings-body-bold'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('加粗正文'),
                  value: _draft.bodyBold,
                  onChanged: (value) {
                    _update(_draft.copyWith(bodyBold: value));
                  },
                ),
                _ReaderSlider(
                  label: '中文字号',
                  valueLabel: _draft.chineseFontSize.round().toString(),
                  value: _draft.chineseFontSize,
                  min: 17,
                  max: 30,
                  divisions: 13,
                  onChanged: (value) {
                    _update(_draft.copyWith(chineseFontSize: value));
                  },
                ),
                _ReaderSlider(
                  label: '日文字号',
                  valueLabel: _draft.japaneseFontSize.round().toString(),
                  value: _draft.japaneseFontSize,
                  min: 12,
                  max: 24,
                  divisions: 12,
                  onChanged: (value) {
                    _update(_draft.copyWith(japaneseFontSize: value));
                  },
                ),
                _ReaderSlider(
                  label: '行距',
                  valueLabel: _draft.lineHeight.toStringAsFixed(1),
                  value: _draft.lineHeight,
                  min: 1.4,
                  max: 2.2,
                  divisions: 8,
                  onChanged: (value) {
                    _update(_draft.copyWith(lineHeight: value));
                  },
                ),
                _ReaderSlider(
                  label: '段落间距',
                  valueLabel: _draft.paragraphSpacing.round().toString(),
                  value: _draft.paragraphSpacing,
                  min: 8,
                  max: 28,
                  divisions: 10,
                  onChanged: (value) {
                    _update(_draft.copyWith(paragraphSpacing: value));
                  },
                ),
                _ReaderSlider(
                  label: '日文透明度',
                  valueLabel: '${(_draft.japaneseOpacity * 100).round()}%',
                  value: _draft.japaneseOpacity,
                  min: 0.3,
                  max: 0.85,
                  divisions: 11,
                  onChanged: (value) {
                    _update(_draft.copyWith(japaneseOpacity: value));
                  },
                ),
                _ReaderSlider(
                  label: '页面边距',
                  valueLabel: _draft.pageMargin.round().toString(),
                  value: _draft.pageMargin,
                  min: 12,
                  max: 48,
                  divisions: 12,
                  onChanged: (value) {
                    _update(_draft.copyWith(pageMargin: value));
                  },
                ),
                _ReaderSlider(
                  label: '正文宽度',
                  valueLabel: '${_draft.readingWidth.round()} px',
                  value: _draft.readingWidth,
                  min: 480,
                  max: 1200,
                  divisions: 24,
                  onChanged: (value) {
                    _update(_draft.copyWith(readingWidth: value));
                  },
                ),
                const SizedBox(height: 10),
                const _SectionLabel('宽屏对照'),
                const SizedBox(height: 10),
                SegmentedButton<ReaderColumnLayout>(
                  key: const ValueKey('settings-column-layout'),
                  segments: const [
                    ButtonSegment(
                      value: ReaderColumnLayout.automatic,
                      label: Text('自动'),
                    ),
                    ButtonSegment(
                      value: ReaderColumnLayout.singleColumn,
                      label: Text('单栏'),
                    ),
                    ButtonSegment(
                      value: ReaderColumnLayout.twoColumns,
                      label: Text('对照双栏'),
                    ),
                  ],
                  selected: {_draft.columnLayout},
                  onSelectionChanged: (selection) {
                    _update(_draft.copyWith(columnLayout: selection.single));
                  },
                ),
                const SizedBox(height: 22),
                const _SectionLabel('屏幕方向'),
                const SizedBox(height: 10),
                SegmentedButton<ReaderOrientationPreference>(
                  key: const ValueKey('settings-orientation'),
                  segments: const [
                    ButtonSegment(
                      value: ReaderOrientationPreference.followDevice,
                      label: Text('跟随'),
                    ),
                    ButtonSegment(
                      value: ReaderOrientationPreference.portrait,
                      label: Text('竖屏'),
                    ),
                    ButtonSegment(
                      value: ReaderOrientationPreference.landscape,
                      label: Text('横屏'),
                    ),
                  ],
                  selected: {_draft.orientationPreference},
                  onSelectionChanged: (selection) {
                    _update(
                      _draft.copyWith(orientationPreference: selection.single),
                    );
                  },
                ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      key: const ValueKey('settings-cancel'),
                      onPressed: () => Navigator.pop(context),
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      key: const ValueKey('settings-apply'),
                      onPressed: () => Navigator.pop(context, _draft),
                      child: const Text('完成'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        color: Theme.of(context).colorScheme.primary,
        fontWeight: FontWeight.w700,
      ),
    );
  }
}

class _ReaderSlider extends StatelessWidget {
  const _ReaderSlider({
    required this.label,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.onChanged,
  });

  final String label;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: Text(label)),
              Text(
                valueLabel,
                style: TextStyle(color: Theme.of(context).colorScheme.primary),
              ),
            ],
          ),
          Slider(
            value: value,
            min: min,
            max: max,
            divisions: divisions,
            label: valueLabel,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}
