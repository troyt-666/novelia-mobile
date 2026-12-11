import 'dart:async';

import 'package:flutter/material.dart';

import 'catalog_card.dart';
import 'catalog_models.dart';
import 'discover_widgets.dart';
import 'rankings_screen.dart';

enum DiscoverScreenMode { combined, discovery, search }

class DiscoverScreen extends StatefulWidget {
  const DiscoverScreen({
    required this.novels,
    required this.onOpenNovel,
    required this.catalogAvailability,
    this.onOpenWenku,
    this.continuedNovel,
    this.continuedProgress,
    this.onContinueReading,
    this.initialCriteria = const CatalogCriteria(),
    this.onCriteriaRequested,
    this.onLoadMoreRequested,
    this.onRefreshRequested,
    this.onDiscoveryLoadMoreRequested,
    this.catalogTotalCount,
    this.catalogHasMore = false,
    this.catalogLoading = false,
    this.catalogLoadingMore = false,
    this.catalogLoadMoreFailed = false,
    this.recentlyUpdatedHasMore = false,
    this.recentlyUpdatedLoadingMore = false,
    this.recentlyUpdatedLoadMoreFailed = false,
    this.mostClickedHasMore = false,
    this.mostClickedLoadingMore = false,
    this.mostClickedLoadMoreFailed = false,
    this.mostClickedNovels = const [],
    this.recentSearches = const [],
    this.onSearchCommitted,
    this.onTagSelected,
    this.rankingsLoader,
    this.mode = DiscoverScreenMode.combined,
    super.key,
  });

  final List<CatalogNovel> novels;
  final CatalogAvailability catalogAvailability;
  final ValueChanged<CatalogNovel> onOpenNovel;
  final VoidCallback? onOpenWenku;
  final CatalogNovel? continuedNovel;
  final double? continuedProgress;
  final VoidCallback? onContinueReading;
  final CatalogCriteria initialCriteria;
  final CatalogCriteriaRequested? onCriteriaRequested;

  final FutureOr<void> Function()? onLoadMoreRequested;
  final FutureOr<void> Function()? onRefreshRequested;
  final FutureOr<void> Function(CatalogSort sort)? onDiscoveryLoadMoreRequested;
  final int? catalogTotalCount;
  final bool catalogHasMore;
  final bool catalogLoading;
  final bool catalogLoadingMore;
  final bool catalogLoadMoreFailed;
  final bool recentlyUpdatedHasMore;
  final bool recentlyUpdatedLoadingMore;
  final bool recentlyUpdatedLoadMoreFailed;
  final bool mostClickedHasMore;
  final bool mostClickedLoadingMore;
  final bool mostClickedLoadMoreFailed;
  final List<CatalogNovel> mostClickedNovels;
  final List<String> recentSearches;
  final ValueChanged<String>? onSearchCommitted;

  /// Handles a tag selected from a discovery card.
  final ValueChanged<String>? onTagSelected;
  final RankingsLoader? rankingsLoader;
  final DiscoverScreenMode mode;

  @override
  State<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends State<DiscoverScreen>
    with AutomaticKeepAliveClientMixin {
  final _searchController = TextEditingController();
  final _scrollController = ScrollController();
  late String _query;
  CatalogCriteria? _authoritativeRemoteCriteria;
  late Set<String> _sources;
  late NovelPublicationState? _publicationState;
  late CatalogContentLevel _contentLevel;
  late String? _translationSource;
  late String? _exactTag;
  late CatalogSort _sort;
  bool _showFilters = false;
  CatalogSort _discoverySort = CatalogSort.recentlyUpdated;
  var _showingRankings = false;
  var _rankingsOpened = false;
  (List<CatalogNovel>, CatalogCriteria)? _filteredInput;
  List<CatalogNovel> _filtered = const [];
  List<CatalogNovel>? _discoveryInput;
  List<CatalogNovel>? _recentlyUpdated;
  List<CatalogNovel>? _mostClicked;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _applyCriteria(widget.initialCriteria);
    if (widget.onCriteriaRequested != null) {
      _authoritativeRemoteCriteria = _criteria;
    }
    _scrollController.addListener(_maybeLoadMore);
  }

  @override
  void didUpdateWidget(covariant DiscoverScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialCriteria != oldWidget.initialCriteria &&
        widget.initialCriteria != _criteria) {
      _applyCriteria(widget.initialCriteria);
      if (widget.onCriteriaRequested != null) {
        _authoritativeRemoteCriteria = _criteria;
      }
    }
    if (widget.onCriteriaRequested != null &&
        oldWidget.onCriteriaRequested == null) {
      _authoritativeRemoteCriteria = _criteria;
    } else if (widget.onCriteriaRequested == null &&
        oldWidget.onCriteriaRequested != null) {
      _authoritativeRemoteCriteria = null;
    }
  }

  CatalogCriteria get _criteria => CatalogCriteria(
    search: _query.trim(),
    sources: List.unmodifiable(_sources),
    publicationState: _publicationState,
    contentLevel: _contentLevel,
    translationSource: _translationSource,
    exactTag: _exactTag,
    sort: _sort,
  );

  void _applyCriteria(CatalogCriteria criteria) {
    _query = criteria.search;
    _searchController.text = criteria.search;
    _sources = criteria.sources.toSet();
    _publicationState = criteria.publicationState;
    _contentLevel = criteria.contentLevel;
    _translationSource = criteria.translationSource;
    _exactTag = criteria.exactTag;
    _sort = criteria.sort;
  }

  @override
  void dispose() {
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _maybeLoadMore() {
    if (_scrollController.position.extentAfter > 600) {
      return;
    }
    if (widget.mode == DiscoverScreenMode.discovery) {
      if (!_discoveryHasMore ||
          _discoveryLoadingMore ||
          _discoveryLoadMoreFailed) {
        return;
      }
      final callback = widget.onDiscoveryLoadMoreRequested;
      if (callback != null) {
        unawaited(
          Future<void>.sync(() => callback(_discoverySort)).catchError((_) {}),
        );
      }
      return;
    }
    if (!widget.catalogHasMore ||
        widget.catalogLoadingMore ||
        widget.catalogLoadMoreFailed) {
      return;
    }
    _requestLoadMore();
  }

  bool get _discoveryHasMore => _discoverySort == CatalogSort.mostClicked
      ? widget.mostClickedHasMore
      : widget.recentlyUpdatedHasMore;

  bool get _discoveryLoadingMore => _discoverySort == CatalogSort.mostClicked
      ? widget.mostClickedLoadingMore
      : widget.recentlyUpdatedLoadingMore;

  bool get _discoveryLoadMoreFailed => _discoverySort == CatalogSort.mostClicked
      ? widget.mostClickedLoadMoreFailed
      : widget.recentlyUpdatedLoadMoreFailed;

  void _requestDiscoveryLoadMore() {
    final callback = widget.onDiscoveryLoadMoreRequested;
    if (callback == null) return;
    unawaited(
      Future<void>.sync(() => callback(_discoverySort)).catchError((_) {}),
    );
  }

  void _requestLoadMore() {
    final callback = widget.onLoadMoreRequested;
    if (callback == null) return;
    unawaited(Future<void>.sync(callback).catchError((_) {}));
  }

  List<CatalogNovel> get _filteredNovels {
    final typedRemoteResultsAreAuthoritative =
        widget.onCriteriaRequested != null &&
        _authoritativeRemoteCriteria == _criteria;
    if (typedRemoteResultsAreAuthoritative) {
      return widget.novels;
    }
    final input = (widget.novels, _criteria);
    if (_filteredInput != input) {
      _filteredInput = input;
      _filtered = _filterNovels();
    }
    return _filtered;
  }

  List<CatalogNovel> _filterNovels() {
    final normalizedQuery = _query.trim().toLowerCase();
    final result = widget.novels.where((novel) {
      final matchesQuery =
          normalizedQuery.isEmpty ||
          novel.chineseTitle.toLowerCase().contains(normalizedQuery) ||
          novel.japaneseTitle.toLowerCase().contains(normalizedQuery) ||
          (novel.author?.toLowerCase().contains(normalizedQuery) ?? false);
      final matchesSource = _sources.contains(novel.source);
      final matchesState =
          _publicationState == null ||
          novel.publicationState == _publicationState;
      final isRestricted = novel.tags.any(
        (tag) => tag.trim().toUpperCase() == 'R18',
      );
      final matchesLevel = switch (_contentLevel) {
        CatalogContentLevel.all => true,
        CatalogContentLevel.general => !isRestricted,
        CatalogContentLevel.r18 => isRestricted,
      };
      final matchesTranslation =
          _translationSource == null ||
          (novel.coverageFor(_translationSource!)?.hasTranslation ?? false);
      final matchesTag = _exactTag == null || novel.tags.contains(_exactTag);
      return matchesQuery &&
          matchesSource &&
          matchesState &&
          matchesLevel &&
          matchesTranslation &&
          matchesTag;
    }).toList();

    switch (_sort) {
      case CatalogSort.recentlyUpdated:
        result.sort(
          (a, b) => _compareNullableDescending(a.updatedAt, b.updatedAt),
        );
      case CatalogSort.mostClicked:
        result.sort((a, b) => _compareNullableDescending(a.views, b.views));
      case CatalogSort.relevance:
        result.sort((a, b) {
          if (normalizedQuery.isEmpty) {
            return _compareNullableDescending(a.points, b.points);
          }
          final aStarts = a.chineseTitle.toLowerCase().startsWith(
            normalizedQuery,
          );
          final bStarts = b.chineseTitle.toLowerCase().startsWith(
            normalizedQuery,
          );
          if (aStarts == bStarts) {
            return _compareNullableDescending(a.points, b.points);
          }
          return aStarts ? -1 : 1;
        });
    }
    return result;
  }

  void _setQuery(String value, {bool commit = false}) {
    setState(() {
      _query = value;
      _exactTag = null;
      if (commit && widget.onCriteriaRequested != null) {
        _authoritativeRemoteCriteria = _criteria;
      }
    });
    if (commit && value.trim().isNotEmpty) {
      widget.onSearchCommitted?.call(value.trim());
    }
    if (commit) _requestTypedCriteria();
  }

  void _selectTag(String tag) {
    _changeCriteria(() {
      _exactTag = tag;
      _query = '';
      _searchController.clear();
    });
  }

  void _clearFilters() {
    _changeCriteria(() {
      _sources = catalogSourceValues.toSet();
      _publicationState = null;
      _contentLevel = CatalogContentLevel.all;
      _translationSource = null;
      _exactTag = null;
      _sort = CatalogSort.recentlyUpdated;
    });
  }

  void _toggleSource(String value, bool selected) {
    if (!selected && _sources.length == 1) return;
    _changeCriteria(() {
      if (selected) {
        _sources.add(value);
      } else {
        _sources.remove(value);
      }
    });
  }

  void _selectPublicationState(NovelPublicationState? value) {
    _changeCriteria(() => _publicationState = value);
  }

  void _selectContentLevel(CatalogContentLevel value) {
    _changeCriteria(() => _contentLevel = value);
  }

  void _selectTranslationSource(String? value) {
    _changeCriteria(() => _translationSource = value);
  }

  void _selectSort(CatalogSort value) {
    _changeCriteria(() => _sort = value);
  }

  void _changeCriteria(VoidCallback change) {
    setState(() {
      change();
      if (widget.onCriteriaRequested != null) {
        _authoritativeRemoteCriteria = _criteria;
      }
    });
    _requestTypedCriteria();
  }

  void _requestTypedCriteria() {
    final callback = widget.onCriteriaRequested;
    if (callback == null) return;
    final criteria = _criteria;
    unawaited(Future<void>.sync(() => callback(criteria)).catchError((_) {}));
  }

  String _resultCountLabel(int loadedCount) {
    if (widget.catalogLoading) return '正在搜索…';
    final total = widget.catalogTotalCount;
    if (total != null) {
      return _exactTag == null
          ? '找到 $total 部小说'
          : '标签“$_exactTag” · 共 $total 部';
    }
    if (widget.onCriteriaRequested != null) {
      return _exactTag == null
          ? '已加载 $loadedCount 部小说'
          : '标签“$_exactTag” · 已加载 $loadedCount 部';
    }
    return _exactTag == null
        ? '找到 $loadedCount 部小说'
        : '标签“$_exactTag” · $loadedCount 部';
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final showDiscovery = widget.mode != DiscoverScreenMode.search;
    final showSearch = widget.mode != DiscoverScreenMode.discovery;
    final novels = showSearch ? _filteredNovels : const <CatalogNovel>[];
    if (!identical(_discoveryInput, widget.novels)) {
      _discoveryInput = widget.novels;
      _recentlyUpdated = null;
      _mostClicked = null;
    }
    final mostClicked =
        !showDiscovery ||
            (widget.mode != DiscoverScreenMode.combined &&
                _discoverySort != CatalogSort.mostClicked)
        ? const <CatalogNovel>[]
        : widget.mostClickedNovels.isNotEmpty
        ? widget.mostClickedNovels
        : _mostClicked ??=
              (widget.novels.where((novel) => novel.views != null).toList()
                ..sort((a, b) => _compareNullableDescending(a.views, b.views)));
    final compactTextScale = MediaQuery.textScalerOf(context).scale(16) / 16;
    final mostClickedShelfHeight = (194 + (compactTextScale - 1) * 220)
        .clamp(194, 420)
        .toDouble();
    final recentlyUpdated =
        !showDiscovery ||
            (widget.mode != DiscoverScreenMode.combined &&
                _discoverySort != CatalogSort.recentlyUpdated)
        ? const <CatalogNovel>[]
        : widget.onDiscoveryLoadMoreRequested != null
        ? widget.novels
        : _recentlyUpdated ??= (List<CatalogNovel>.of(widget.novels)
            ..sort(
              (a, b) => _compareNullableDescending(a.updatedAt, b.updatedAt),
            ));
    final discoveryNovels = _discoverySort == CatalogSort.mostClicked
        ? mostClicked
        : recentlyUpdated;
    final continuedNovel = showDiscovery ? widget.continuedNovel : null;

    final scrollView = CustomScrollView(
      key: PageStorageKey('discover-scroll-${widget.mode.name}'),
      controller: _scrollController,
      physics: showDiscovery ? const AlwaysScrollableScrollPhysics() : null,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        showSearch && !showDiscovery ? '搜索' : '发现',
                        style: Theme.of(context).textTheme.headlineMedium
                            ?.copyWith(fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        showSearch && !showDiscovery
                            ? '按官方目录条件查找网络小说'
                            : '找到下一个想读的故事',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (showDiscovery)
                  Wrap(
                    spacing: 8,
                    children: [
                      if (widget.onOpenWenku != null)
                        FilledButton.tonalIcon(
                          key: const ValueKey('open-wenku-button'),
                          onPressed: widget.onOpenWenku,
                          icon: const Icon(Icons.auto_stories_outlined),
                          label: const Text('文库'),
                        ),
                      FilledButton.tonalIcon(
                        key: const ValueKey('open-rankings-button'),
                        onPressed: () {
                          setState(() {
                            _showingRankings = true;
                            _rankingsOpened = true;
                          });
                        },
                        icon: const Icon(Icons.leaderboard_outlined),
                        label: const Text('排行'),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
        if (widget.catalogAvailability != CatalogAvailability.available)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 2),
            sliver: SliverToBoxAdapter(
              child: CatalogAvailabilityNotice(
                availability: widget.catalogAvailability,
              ),
            ),
          ),
        if (continuedNovel case final continued?) ...[
          const DiscoverSectionHeader(title: '继续阅读'),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            sliver: SliverToBoxAdapter(
              child: CatalogNovelCard(
                novel: continued,
                progress: widget.continuedProgress,
                openKey: ValueKey('continue-reading-${continued.id}'),
                openSemanticLabel: '继续阅读：${continued.chineseTitle}',
                onOpen:
                    widget.onContinueReading ??
                    () => widget.onOpenNovel(continued),
                onOpenDetails: widget.onContinueReading == null
                    ? null
                    : () => widget.onOpenNovel(continued),
                onTagSelected: widget.onTagSelected ?? _selectTag,
              ),
            ),
          ),
        ],
        if (widget.mode == DiscoverScreenMode.combined &&
            mostClicked.isNotEmpty) ...[
          const DiscoverSectionHeader(title: '最多点击'),
          SliverToBoxAdapter(
            child: SizedBox(
              height: mostClickedShelfHeight,
              child: ListView.separated(
                key: const ValueKey('most-clicked-shelf'),
                padding: const EdgeInsets.symmetric(horizontal: 20),
                scrollDirection: Axis.horizontal,
                itemCount: mostClicked.take(4).length,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (context, index) {
                  final novel = mostClicked[index];
                  return SizedBox(
                    width: 302,
                    child: CatalogNovelCard(
                      compact: true,
                      novel: novel,
                      onOpen: () => widget.onOpenNovel(novel),
                      onTagSelected: widget.onTagSelected ?? _selectTag,
                    ),
                  );
                },
              ),
            ),
          ),
        ],
        if (widget.mode == DiscoverScreenMode.combined &&
            recentlyUpdated.isNotEmpty) ...[
          const DiscoverSectionHeader(title: '最近更新'),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            sliver: SliverList.separated(
              itemCount: recentlyUpdated.take(3).length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, index) {
                final novel = recentlyUpdated[index];
                return CatalogNovelCard(
                  novel: novel,
                  compact: true,
                  onOpen: () => widget.onOpenNovel(novel),
                  onTagSelected: widget.onTagSelected ?? _selectTag,
                );
              },
            ),
          ),
        ],
        if (widget.mode == DiscoverScreenMode.discovery) ...[
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 26, 20, 12),
            sliver: SliverToBoxAdapter(
              child: SegmentedButton<CatalogSort>(
                key: const ValueKey('discover-feed-selector'),
                segments: const [
                  ButtonSegment(
                    value: CatalogSort.recentlyUpdated,
                    icon: Icon(Icons.update),
                    label: Text('最近更新'),
                  ),
                  ButtonSegment(
                    value: CatalogSort.mostClicked,
                    icon: Icon(Icons.local_fire_department_outlined),
                    label: Text('最多点击'),
                  ),
                ],
                selected: {_discoverySort},
                onSelectionChanged: (selection) {
                  setState(() => _discoverySort = selection.single);
                },
              ),
            ),
          ),
          if (discoveryNovels.isEmpty)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyDiscoveryNotice(),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
              sliver: SliverList.separated(
                key: const ValueKey('discover-feed-results'),
                itemCount: discoveryNovels.length,
                separatorBuilder: (_, _) => const SizedBox(height: 12),
                itemBuilder: (context, index) {
                  final novel = discoveryNovels[index];
                  return CatalogNovelCard(
                    novel: novel,
                    onOpen: () => widget.onOpenNovel(novel),
                    onTagSelected: widget.onTagSelected ?? _selectTag,
                  );
                },
              ),
            ),
          if (widget.onDiscoveryLoadMoreRequested != null &&
              (_discoveryHasMore ||
                  _discoveryLoadingMore ||
                  _discoveryLoadMoreFailed))
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
              sliver: SliverToBoxAdapter(
                child: CatalogPageFooter(
                  loading: _discoveryLoadingMore,
                  failed: _discoveryLoadMoreFailed,
                  onRetry: _requestDiscoveryLoadMore,
                ),
              ),
            ),
        ],
        if (showSearch)
          DiscoverSectionHeader(
            title: widget.mode == DiscoverScreenMode.search ? '搜索条件' : '全部小说',
            topPadding: widget.mode == DiscoverScreenMode.search ? 18 : 30,
          ),
        if (showSearch)
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            sliver: SliverToBoxAdapter(
              child: DiscoverSearchControls(
                searchController: _searchController,
                query: _query,
                recentSearches: widget.recentSearches,
                showFilters: _showFilters,
                sort: _sort,
                selectedSources: _sources,
                selectedState: _publicationState,
                selectedContentLevel: _contentLevel,
                selectedTranslationSource: _translationSource,
                exactTag: _exactTag,
                resultCountLabel: _resultCountLabel(novels.length),
                onQueryChanged: _setQuery,
                onQuerySubmitted: (value) => _setQuery(value, commit: true),
                onToggleFilters: () =>
                    setState(() => _showFilters = !_showFilters),
                onSortSelected: _selectSort,
                onSourceToggled: _toggleSource,
                onStateSelected: _selectPublicationState,
                onContentLevelSelected: _selectContentLevel,
                onTranslationSelected: _selectTranslationSource,
                onClearFilters: _clearFilters,
              ),
            ),
          ),
        if (showSearch && widget.catalogLoading)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: CatalogLoadingNotice(),
          )
        else if (showSearch && novels.isEmpty)
          const SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyCatalogNotice(),
          )
        else if (showSearch)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
            sliver: SliverList.separated(
              key: const ValueKey('discover-search-results'),
              itemCount: novels.length,
              separatorBuilder: (_, _) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                final novel = novels[index];
                return CatalogNovelCard(
                  novel: novel,
                  onOpen: () {
                    final committedQuery = _query.trim();
                    if (committedQuery.isNotEmpty) {
                      widget.onSearchCommitted?.call(committedQuery);
                    }
                    widget.onOpenNovel(novel);
                  },
                  onTagSelected: _selectTag,
                );
              },
            ),
          ),
        if (showSearch &&
            !widget.catalogLoading &&
            widget.onLoadMoreRequested != null &&
            (widget.catalogHasMore ||
                widget.catalogLoadingMore ||
                widget.catalogLoadMoreFailed))
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 32),
            sliver: SliverToBoxAdapter(
              child: CatalogPageFooter(
                loading: widget.catalogLoadingMore,
                failed: widget.catalogLoadMoreFailed,
                onRetry: _requestLoadMore,
              ),
            ),
          ),
      ],
    );
    final discover = SafeArea(
      bottom: false,
      child: showDiscovery && widget.onRefreshRequested != null
          ? RefreshIndicator(
              key: const ValueKey('discover-refresh-indicator'),
              onRefresh: () => Future<void>.sync(widget.onRefreshRequested!),
              child: scrollView,
            )
          : scrollView,
    );
    if (!showDiscovery) return discover;
    return PopScope(
      canPop: !_showingRankings,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _showingRankings) {
          setState(() => _showingRankings = false);
        }
      },
      child: IndexedStack(
        index: _showingRankings ? 1 : 0,
        children: [
          discover,
          if (_rankingsOpened)
            RankingsScreen(
              novels: widget.novels,
              loader: widget.rankingsLoader,
              onOpenNovel: widget.onOpenNovel,
              onTagSelected: widget.onTagSelected ?? (_) {},
              onClose: () => setState(() => _showingRankings = false),
            )
          else
            const SizedBox.shrink(),
        ],
      ),
    );
  }
}

int _compareNullableDescending<T extends Comparable<dynamic>>(T? a, T? b) {
  if (a == null && b == null) return 0;
  if (a == null) return 1;
  if (b == null) return -1;
  return b.compareTo(a);
}
