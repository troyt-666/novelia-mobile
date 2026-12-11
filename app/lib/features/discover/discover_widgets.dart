import 'package:flutter/material.dart';

import '../../core/model/reader_models.dart';
import 'catalog_models.dart';

class CatalogPageFooter extends StatelessWidget {
  const CatalogPageFooter({
    super.key,
    required this.loading,
    required this.failed,
    required this.onRetry,
  });

  final bool loading;
  final bool failed;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(12),
          child: CircularProgressIndicator(
            key: ValueKey('catalog-load-more-progress'),
          ),
        ),
      );
    }
    return Center(
      child: OutlinedButton.icon(
        key: ValueKey(failed ? 'retry-catalog-page' : 'load-next-catalog-page'),
        onPressed: onRetry,
        icon: Icon(failed ? Icons.refresh : Icons.expand_more),
        label: Text(failed ? '加载失败，重试' : '加载更多'),
      ),
    );
  }
}

class DiscoverSectionHeader extends StatelessWidget {
  const DiscoverSectionHeader({
    super.key,
    required this.title,
    this.topPadding = 22,
  });

  final String title;
  final double topPadding;

  @override
  Widget build(BuildContext context) {
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(20, topPadding, 20, 10),
      sliver: SliverToBoxAdapter(
        child: Text(
          title,
          style: Theme.of(
            context,
          ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}

class DiscoverSearchControls extends StatelessWidget {
  const DiscoverSearchControls({
    super.key,
    required this.searchController,
    required this.query,
    required this.recentSearches,
    required this.showFilters,
    required this.sort,
    required this.selectedSources,
    required this.selectedState,
    required this.selectedContentLevel,
    required this.selectedTranslationSource,
    required this.exactTag,
    required this.resultCountLabel,
    required this.onQueryChanged,
    required this.onQuerySubmitted,
    required this.onToggleFilters,
    required this.onSortSelected,
    required this.onSourceToggled,
    required this.onStateSelected,
    required this.onContentLevelSelected,
    required this.onTranslationSelected,
    required this.onClearFilters,
  });

  final TextEditingController searchController;
  final String query;
  final List<String> recentSearches;
  final bool showFilters;
  final CatalogSort sort;
  final Set<String> selectedSources;
  final NovelPublicationState? selectedState;
  final CatalogContentLevel selectedContentLevel;
  final String? selectedTranslationSource;
  final String? exactTag;
  final String resultCountLabel;
  final ValueChanged<String> onQueryChanged;
  final ValueChanged<String> onQuerySubmitted;
  final VoidCallback onToggleFilters;
  final ValueChanged<CatalogSort> onSortSelected;
  final void Function(String source, bool selected) onSourceToggled;
  final ValueChanged<NovelPublicationState?> onStateSelected;
  final ValueChanged<CatalogContentLevel> onContentLevelSelected;
  final ValueChanged<String?> onTranslationSelected;
  final VoidCallback onClearFilters;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SearchBar(
          key: const ValueKey('discover-search-field'),
          controller: searchController,
          hintText: '搜索中日文书名或作者',
          elevation: const WidgetStatePropertyAll(0),
          backgroundColor: WidgetStatePropertyAll(
            Theme.of(context).colorScheme.surfaceContainerLow,
          ),
          side: WidgetStatePropertyAll(
            BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
          ),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          constraints: const BoxConstraints.tightFor(height: 48),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 14),
          ),
          leading: const Icon(Icons.search),
          trailing: [
            if (query.isNotEmpty)
              IconButton(
                key: const ValueKey('clear-discover-search'),
                tooltip: '清除搜索',
                onPressed: () {
                  searchController.clear();
                  onQuerySubmitted('');
                },
                icon: const Icon(Icons.close),
              ),
          ],
          onChanged: onQueryChanged,
          onSubmitted: onQuerySubmitted,
        ),
        if (recentSearches.isNotEmpty && query.isEmpty) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final item in recentSearches.take(4))
                InputChip(
                  key: ValueKey('recent-search-$item'),
                  avatar: const Icon(Icons.history, size: 16),
                  label: Text(item),
                  onPressed: () {
                    searchController.text = item;
                    onQuerySubmitted(item);
                  },
                ),
            ],
          ),
        ],
        const SizedBox(height: 10),
        Row(
          children: [
            OutlinedButton.icon(
              key: const ValueKey('discover-filters-button'),
              onPressed: onToggleFilters,
              icon: const Icon(Icons.tune),
              label: Text(showFilters ? '收起筛选' : '筛选'),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: DropdownButtonFormField<CatalogSort>(
                key: const ValueKey('catalog-sort-dropdown'),
                initialValue: sort,
                decoration: const InputDecoration(
                  labelText: '排序',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: [
                  for (final option in CatalogSort.values)
                    DropdownMenuItem(value: option, child: Text(option.label)),
                ],
                onChanged: (value) {
                  if (value != null) onSortSelected(value);
                },
              ),
            ),
          ],
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 180),
          alignment: Alignment.topCenter,
          child: showFilters
              ? Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: CatalogFiltersPanel(
                    selectedSources: selectedSources,
                    selectedState: selectedState,
                    selectedContentLevel: selectedContentLevel,
                    selectedTranslationSource: selectedTranslationSource,
                    exactTag: exactTag,
                    onSourceToggled: onSourceToggled,
                    onStateSelected: onStateSelected,
                    onContentLevelSelected: onContentLevelSelected,
                    onTranslationSelected: onTranslationSelected,
                    onClear: onClearFilters,
                  ),
                )
              : const SizedBox.shrink(),
        ),
        const SizedBox(height: 16),
        Text(
          resultCountLabel,
          key: const ValueKey('catalog-result-count'),
          style: Theme.of(context).textTheme.labelLarge,
        ),
      ],
    );
  }
}

class _CatalogFilterOption {
  const _CatalogFilterOption(this.value, this.label);

  final String value;
  final String label;
}

const _officialSourceOptions = <_CatalogFilterOption>[
  _CatalogFilterOption('Kakuyomu', 'Kakuyomu'),
  _CatalogFilterOption('Syosetu', '成为小说家吧'),
  _CatalogFilterOption('Novelup', 'Novelup'),
  _CatalogFilterOption('Hameln', 'Hameln'),
  _CatalogFilterOption('Pixiv', 'Pixiv'),
  _CatalogFilterOption('Alphapolis', 'Alphapolis'),
];

class CatalogFiltersPanel extends StatelessWidget {
  const CatalogFiltersPanel({
    super.key,
    required this.selectedSources,
    required this.selectedState,
    required this.selectedContentLevel,
    required this.selectedTranslationSource,
    required this.onSourceToggled,
    required this.onStateSelected,
    required this.onContentLevelSelected,
    required this.onTranslationSelected,
    required this.onClear,
    this.exactTag,
  });

  final Set<String> selectedSources;
  final NovelPublicationState? selectedState;
  final CatalogContentLevel selectedContentLevel;
  final String? selectedTranslationSource;
  final String? exactTag;
  final void Function(String source, bool selected) onSourceToggled;
  final ValueChanged<NovelPublicationState?> onStateSelected;
  final ValueChanged<CatalogContentLevel> onContentLevelSelected;
  final ValueChanged<String?> onTranslationSelected;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _FilterLabel(label: '来源'),
            Wrap(
              spacing: 7,
              children: [
                for (final source in _officialSourceOptions)
                  FilterChip(
                    key: ValueKey('filter-source-${source.value}'),
                    label: Text(source.label),
                    selected: selectedSources.contains(source.value),
                    onSelected: (selected) =>
                        onSourceToggled(source.value, selected),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            const _FilterLabel(label: '类型'),
            Wrap(
              spacing: 7,
              children: [
                ChoiceChip(
                  label: const Text('全部'),
                  selected: selectedState == null,
                  onSelected: (_) => onStateSelected(null),
                ),
                for (final state in const [
                  NovelPublicationState.ongoing,
                  NovelPublicationState.completed,
                  NovelPublicationState.shortStory,
                ])
                  ChoiceChip(
                    key: ValueKey('filter-state-${state.name}'),
                    label: Text(state.label),
                    selected: selectedState == state,
                    onSelected: (selected) =>
                        onStateSelected(selected ? state : null),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            const _FilterLabel(label: '分级'),
            Wrap(
              spacing: 7,
              children: [
                for (final level in CatalogContentLevel.values)
                  ChoiceChip(
                    key: ValueKey('filter-level-${level.name}'),
                    label: Text(level.label),
                    selected: selectedContentLevel == level,
                    onSelected: (_) => onContentLevelSelected(level),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            const _FilterLabel(label: '翻译'),
            Wrap(
              spacing: 7,
              children: [
                ChoiceChip(
                  label: const Text('全部'),
                  selected: selectedTranslationSource == null,
                  onSelected: (_) => onTranslationSelected(null),
                ),
                for (final source in TranslationSource.values)
                  ChoiceChip(
                    key: ValueKey('filter-translation-${source.label}'),
                    label: Text(source.label),
                    selected: selectedTranslationSource == source.label,
                    onSelected: (selected) =>
                        onTranslationSelected(selected ? source.label : null),
                  ),
              ],
            ),
            if (exactTag != null) ...[
              const SizedBox(height: 8),
              Text('精确标签：$exactTag'),
            ],
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                key: const ValueKey('clear-catalog-filters'),
                onPressed: onClear,
                icon: const Icon(Icons.restart_alt),
                label: const Text('重置筛选'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FilterLabel extends StatelessWidget {
  const _FilterLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(label, style: Theme.of(context).textTheme.labelLarge),
    );
  }
}

class EmptyCatalogNotice extends StatelessWidget {
  const EmptyCatalogNotice({super.key});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.search_off,
              size: 48,
              color: Theme.of(context).colorScheme.outline,
            ),
            const SizedBox(height: 12),
            Text('没有匹配的小说', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            const Text('请尝试其他关键词或减少筛选条件。'),
          ],
        ),
      ),
    );
  }
}

class CatalogLoadingNotice extends StatelessWidget {
  const CatalogLoadingNotice({super.key});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Semantics(
        liveRegion: true,
        label: '正在搜索小说',
        child: const Column(
          key: ValueKey('catalog-search-loading'),
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 14),
            Text('正在搜索小说…'),
          ],
        ),
      ),
    );
  }
}

class EmptyDiscoveryNotice extends StatelessWidget {
  const EmptyDiscoveryNotice({super.key});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.menu_book_outlined,
              size: 48,
              color: Theme.of(context).colorScheme.outline,
            ),
            const SizedBox(height: 12),
            Text('暂无可展示的小说', style: Theme.of(context).textTheme.titleMedium),
          ],
        ),
      ),
    );
  }
}

class CatalogAvailabilityNotice extends StatelessWidget {
  const CatalogAvailabilityNotice({super.key, required this.availability});

  final CatalogAvailability availability;

  @override
  Widget build(BuildContext context) {
    final (icon, title, body) = switch (availability) {
      CatalogAvailability.authenticationRequired => (
        Icons.lock_outline,
        '实时目录需要登录',
        '当前显示已保存的内容；小说详情、章节与评论仍可匿名读取。',
      ),
      CatalogAvailability.offline => (
        Icons.cloud_off_outlined,
        '当前处于离线状态',
        '显示已保存的发现内容，连网后将重新验证。',
      ),
      CatalogAvailability.available => throw StateError(
        'Available catalogs do not need an availability notice.',
      ),
    };
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Container(
        key: const ValueKey('catalog-availability-notice'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: colors.tertiaryContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: colors.onTertiaryContainer),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      color: colors.onTertiaryContainer,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    body,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.onTertiaryContainer,
                    ),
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
