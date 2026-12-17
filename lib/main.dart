import 'dart:async';
import 'dart:convert';

import 'package:danbooru_viewer/favorites_page.dart';
import 'package:danbooru_viewer/post_detail_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'app_theme.dart';
import 'app_settings_page.dart';
import 'booru_site.dart';
import 'post.dart';
import 'post_filter.dart';
import 'completion_normalization.dart';
import 'completion_service.dart';
import 'gallery_controls.dart';
import 'gallery_grid.dart';
import 'download_progress_dialog.dart';
import 'media_utils.dart';
import 'network/app_network_service.dart';
import 'tag_blocklist.dart';
import 'tag_blocklist_page.dart';
import 'tag_display_preferences.dart';
import 'theme_preferences.dart';

export 'booru_site.dart';
export 'completion_models.dart' show SearchCompletionSuggestion;
export 'post.dart';
export 'tag_display_preferences.dart';

/// Responsive available-width threshold where the desktop sidebar activates.
const double kGallerySidebarBreakpoint = 840;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Future.wait([
    AppNetworkService.instance.initialize(),
    TagBlocklist.instance.initialize(),
    TagDisplayPreferences.instance.initialize(),
    ThemePreferences.instance.initialize(),
  ]);
  runApp(const MyApp());
}

class _SearchToken {
  final String value;
  final int start;

  const _SearchToken({required this.value, required this.start});
}

class SearchChip {
  final String label;
  final String queryValue;
  final int? category;
  final bool append;

  const SearchChip({
    required this.label,
    required this.queryValue,
    this.category,
    this.append = true,
  });
}

class MyApp extends StatelessWidget {
  const MyApp({
    super.key,
    this.completionService,
    this.blocklist,
    this.tagDisplayPreferences,
    this.themePreferences,
  });

  final CompletionService? completionService;
  final TagBlocklist? blocklist;
  final TagDisplayPreferences? tagDisplayPreferences;
  final ThemePreferences? themePreferences;

  @override
  Widget build(BuildContext context) {
    final themePrefs = themePreferences ?? ThemePreferences.instance;
    return TagDisplayScope(
      preferences: tagDisplayPreferences ?? TagDisplayPreferences.instance,
      child: TagBlocklistScope(
        blocklist: blocklist ?? TagBlocklist.instance,
        child: ListenableBuilder(
          listenable: themePrefs,
          builder: (context, _) => MaterialApp(
            title: 'Danbooru Viewer',
            theme: AppTheme.light(),
            darkTheme: AppTheme.dark(),
            themeMode: themePrefs.mode,
            home: MyHomePage(
              title: 'Danbooru Viewer',
              completionService: completionService,
              themePreferences: themePrefs,
            ),
          ),
        ),
      ),
    );
  }
}

class MyHomePage extends StatefulWidget {
  const MyHomePage({
    super.key,
    required this.title,
    this.fetchPosts,
    this.completionService,
    this.saveMedia,
    this.initialSite = BooruSite.danbooru,
    this.themePreferences,
  });

  final String title;
  final Future<http.Response> Function(Uri)? fetchPosts;
  final MediaSaver? saveMedia;
  final BooruSite initialSite;
  final ThemePreferences? themePreferences;

  /// This page owns and disposes the supplied service, including test services.
  /// Child routes share it without taking ownership.
  final CompletionService? completionService;

  @override
  State<MyHomePage> createState() => _MyHomePageState();
}

class _MyHomePageState extends State<MyHomePage> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final FocusNode _pageFocusNode = FocusNode(debugLabel: 'gallery');
  final FocusNode _searchRegionFocusNode = FocusNode(
    debugLabel: 'search controls',
  );
  final FocusNode _galleryActionsFocusNode = FocusNode(
    debugLabel: 'gallery actions',
  );
  final ScrollController _scrollController = ScrollController();
  // Derived from the page's available width, shared by every chrome decision.
  bool _narrowLayout = true;
  bool _mobileChromeCollapsed = false;
  double _lastGalleryOffset = 0;
  double _chromeScrollTravel = 0;
  ScrollDirection _chromeScrollDirection = ScrollDirection.idle;
  String _activeQuerySummary = '全部作品';
  late BooruSite _activeSite;
  List<Post> _posts = [];
  List<Post> _visiblePosts = [];
  TagBlocklist _blocklist = TagBlocklist.instance;
  bool _listeningToBlocklist = false;
  List<SearchCompletionSuggestion> _visibleSuggestions = [];
  late final CompletionService _completionService;
  List<SearchCompletionSuggestion> _bootstrapSuggestions = [];
  Timer? _completionDebounce;
  int _completionGeneration = 0;
  String? _lastCompletionQuery;
  bool _isQueryPending = false;
  bool _updatingSearchText = false;
  final Map<String, CompletionTagInfo> _completionInfoByInsertValue = {};
  final Map<String, String> _completionDisplayByInsertValue = {};
  final Map<String, int> _completionCategoryByInsertValue = {};
  final List<SearchChip> _searchChips = [];
  bool _isLoading = false;
  bool _isCompletionLoading = true;
  bool _showSuggestions = false;
  String? _bootstrapLoadError;
  String? _completionQueryError;
  int _page = 1;
  int _requestGeneration = 0;
  bool _hasMorePosts = true;
  String _activeQueryTags = '';
  Set<String>? _activeClientRatings;
  String? _postsError;
  bool _failedLoadMore = false;
  NetworkCancelToken? _postsCancelToken;
  bool _isDownloading = false;

  // Multi-select state
  bool _isMultiSelectMode = false;
  final Set<int> _selectedItems = {};

  late Map<String, bool> ratingOptions;

  @override
  void initState() {
    super.initState();
    _activeSite = widget.initialSite;
    ratingOptions = _activeSite.createDefaultRatingOptions();
    _completionService = widget.completionService ?? IndexedCompletionService();
    AppNetworkService.instance.addListener(_networkSettingsChanged);
    _searchController.addListener(_refreshCompletionSuggestions);
    _searchFocusNode.addListener(_handleSearchFocusChanged);
    _scrollController.addListener(_handleGalleryScroll);
    _fetchPosts();
    _loadCompletionSuggestions();
  }

  String get _effectiveAppBarTitle =>
      widget.title == BooruSite.danbooru.appTitle
      ? _activeSite.appTitle
      : widget.title;

  void _switchSite(BooruSite site) {
    if (site == _activeSite) return;
    _cancelCompletionQuery();
    setState(() {
      _activeSite = site;
      ratingOptions = site.createDefaultRatingOptions();
      _activeClientRatings = null;
      _showSuggestions = false;
      _isQueryPending = false;
    });
    _fetchPosts();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final store = TagBlocklistScope.of(context);
    if (_listeningToBlocklist && identical(store, _blocklist)) return;
    if (_listeningToBlocklist) {
      _blocklist.removeListener(_blocklistChanged);
    }
    _blocklist = store;
    _blocklist.addListener(_blocklistChanged);
    _listeningToBlocklist = true;
    _refreshVisiblePosts();
  }

  bool _matchesActivePostFilters(Post post) {
    if (_blocklist.hides(postTagsForBlocking(post))) return false;
    final clientRatings = _activeClientRatings;
    if (clientRatings != null &&
        clientRatings.isNotEmpty &&
        !clientRatings.contains(post.rating.trim().toLowerCase())) {
      return false;
    }
    return true;
  }

  bool get _hasClientPostFilter =>
      _blocklist.isFiltering ||
      (_activeClientRatings != null && _activeClientRatings!.isNotEmpty);

  void _refreshVisiblePosts() {
    _visiblePosts = _posts.where(_matchesActivePostFilters).toList();
    final visibleIds = _visiblePosts.map((post) => post.id).toSet();
    final hadSelection = _selectedItems.isNotEmpty;
    _selectedItems.removeWhere((id) => !visibleIds.contains(id));
    if (hadSelection && _selectedItems.isEmpty) _isMultiSelectMode = false;
  }

  void _blocklistChanged() {
    if (mounted) setState(_refreshVisiblePosts);
  }

  @override
  void dispose() {
    _postsCancelToken?.cancel();
    if (_listeningToBlocklist) {
      _blocklist.removeListener(_blocklistChanged);
    }
    AppNetworkService.instance.removeListener(_networkSettingsChanged);
    _cancelCompletionQuery();
    unawaited(_disposeCompletionService());
    _searchController.removeListener(_refreshCompletionSuggestions);
    _searchFocusNode.removeListener(_handleSearchFocusChanged);
    _searchController.dispose();
    _searchFocusNode.dispose();
    _pageFocusNode.dispose();
    _searchRegionFocusNode.dispose();
    _galleryActionsFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _networkSettingsChanged() {
    if (mounted) unawaited(_fetchPosts(isRefresh: true));
  }

  void _resetChromeScrollTravel() {
    _chromeScrollTravel = 0;
    _chromeScrollDirection = ScrollDirection.idle;
    _lastGalleryOffset = _scrollController.hasClients
        ? _scrollController.position.pixels
        : 0;
  }

  void _setMobileChromeCollapsed(bool collapsed) {
    _resetChromeScrollTravel();
    if (_mobileChromeCollapsed != collapsed) {
      setState(() => _mobileChromeCollapsed = collapsed);
    }
  }

  void _handleGalleryScroll() {
    if (!mounted || !_scrollController.hasClients) return;
    final position = _scrollController.position;
    final delta = position.pixels - _lastGalleryOffset;
    _lastGalleryOffset = position.pixels;
    final direction = position.userScrollDirection;
    final controlFocused =
        _searchRegionFocusNode.hasFocus || _galleryActionsFocusNode.hasFocus;
    final canCollapse =
        _narrowLayout &&
        !MediaQuery.accessibleNavigationOf(context) &&
        !_searchFocusNode.hasFocus &&
        !_showSuggestions &&
        !controlFocused;

    if (!canCollapse ||
        position.outOfRange ||
        !position.isScrollingNotifier.value ||
        direction == ScrollDirection.idle ||
        (direction == ScrollDirection.reverse && delta <= 0) ||
        (direction == ScrollDirection.forward && delta >= 0)) {
      _resetChromeScrollTravel();
    } else {
      if (direction != _chromeScrollDirection) {
        _chromeScrollTravel = 0;
        _chromeScrollDirection = direction;
      }
      _chromeScrollTravel += delta.abs();
      if (direction == ScrollDirection.reverse &&
          position.pixels >= 64 &&
          _chromeScrollTravel >= 64) {
        _setMobileChromeCollapsed(true);
      } else if (direction == ScrollDirection.forward &&
          (_chromeScrollTravel >= 32 || position.pixels <= 8)) {
        _setMobileChromeCollapsed(false);
      }
    }

    if (position.pixels == position.maxScrollExtent &&
        !_isLoading &&
        _hasMorePosts &&
        _postsError == null) {
      _fetchPosts(isLoadMore: true);
    }
  }

  bool _handleGalleryMetrics(ScrollMetricsNotification notification) {
    if (notification.depth == 0 &&
        notification.metrics.axis == Axis.vertical &&
        _scrollController.hasClients &&
        _scrollController.position.pixels != _lastGalleryOffset) {
      _resetChromeScrollTravel();
    }
    return false;
  }

  void _focusSearch() {
    final needsReveal = _mobileChromeCollapsed && _narrowLayout;
    _setMobileChromeCollapsed(false);
    if (!needsReveal) {
      _searchFocusNode.requestFocus();
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocusNode.requestFocus();
    });
  }

  Widget _buildMobileSearchToggle() {
    return Semantics(
      expanded: !_mobileChromeCollapsed,
      child: IconButton(
        key: const ValueKey('mobile_search_toggle'),
        tooltip: _mobileChromeCollapsed ? '展开搜索与筛选' : '收起搜索与筛选',
        icon: Icon(
          _mobileChromeCollapsed ? Icons.search : Icons.keyboard_arrow_up,
        ),
        onPressed: () {
          if (!_mobileChromeCollapsed) {
            _searchFocusNode.unfocus();
            _cancelCompletionQuery();
            setState(() {
              _showSuggestions = false;
              _isQueryPending = false;
            });
          }
          _setMobileChromeCollapsed(!_mobileChromeCollapsed);
        },
      ),
    );
  }

  Future<void> _disposeCompletionService() async {
    try {
      await _completionService.dispose();
    } catch (e) {
      debugPrint('Failed to dispose completion service: $e');
    }
  }

  Future<void> _loadCompletionSuggestions() async {
    try {
      final candidates = await _completionService.bootstrap();
      if (!mounted) return;
      setState(() {
        _bootstrapSuggestions = candidates;
        _isCompletionLoading = false;
        _bootstrapLoadError = candidates.isEmpty ? '没有可用的标签建议' : null;
        if (_currentSearchToken().value.isEmpty) {
          _visibleSuggestions = candidates;
        }
      });
    } catch (e) {
      debugPrint('Failed to load completion bootstrap: $e');
      if (!mounted) return;
      setState(() {
        _isCompletionLoading = false;
        _bootstrapLoadError = '标签建议暂不可用，仍可直接搜索';
      });
    }
  }

  void _cancelCompletionQuery() {
    _completionDebounce?.cancel();
    _completionDebounce = null;
    _completionGeneration++;
    _lastCompletionQuery = null;
  }

  void _handleSearchFocusChanged() {
    if (!mounted) return;
    if (_searchFocusNode.hasFocus) {
      _setMobileChromeCollapsed(false);
      _refreshCompletionSuggestions();
    } else {
      _cancelCompletionQuery();
      setState(() {
        _showSuggestions = false;
        _isQueryPending = false;
      });
    }
  }

  void _refreshCompletionSuggestions() {
    if (!mounted || _updatingSearchText || !_searchFocusNode.hasFocus) return;
    final query = normalizeCompletionKey(_currentSearchToken().value);
    if (query == _lastCompletionQuery) return;
    _completionDebounce?.cancel();
    final generation = ++_completionGeneration;
    _lastCompletionQuery = query;
    setState(() {
      _showSuggestions = true;
      _isQueryPending = query.isNotEmpty;
      if (query.isEmpty) {
        _visibleSuggestions = _bootstrapSuggestions;
      } else {
        _completionQueryError = null;
        _visibleSuggestions = _visibleSuggestions.where((item) {
          return normalizeCompletionKey(item.value).contains(query) ||
              normalizeCompletionKey(item.insertValue).contains(query);
        }).toList();
      }
    });
    if (query.isEmpty) return;
    _completionDebounce = Timer(const Duration(milliseconds: 120), () {
      _completionDebounce = null;
      unawaited(_runCompletionSearch(query, generation));
    });
  }

  Future<void> _runCompletionSearch(String query, int generation) async {
    try {
      var matches = await _completionService.search(query, limit: 10);
      if (_activeSite == BooruSite.yandere &&
          widget.completionService == null &&
          matches.length < 10 &&
          RegExp(r'^[a-z0-9_:-]+$').hasMatch(query)) {
        final remote = await _fetchYandereRemoteTags(query);
        if (remote.isNotEmpty) {
          final seen = matches
              .map((item) => normalizeCompletionKey(item.insertValue))
              .toSet();
          matches = [
            ...matches,
            for (final item in remote)
              if (seen.add(normalizeCompletionKey(item.insertValue))) item,
          ].take(10).toList();
        }
      }
      if (!mounted ||
          generation != _completionGeneration ||
          !_searchFocusNode.hasFocus) {
        return;
      }
      setState(() {
        _visibleSuggestions = matches;
        _isQueryPending = false;
      });
    } catch (e) {
      if (!mounted ||
          generation != _completionGeneration ||
          !_searchFocusNode.hasFocus) {
        return;
      }
      debugPrint('Failed to query completion index: $e');
      setState(() {
        _isQueryPending = false;
        _completionQueryError = '标签建议暂不可用，仍可直接搜索';
      });
    }
  }

  Future<List<SearchCompletionSuggestion>> _fetchYandereRemoteTags(
    String query,
  ) async {
    try {
      final uri = Uri.https('yande.re', '/tag.json', {
        'name': '$query*',
        'order': 'count',
        'limit': '10',
      });
      final response = await AppNetworkService.instance.get(
        uri,
        timeout: const Duration(seconds: 4),
        retry: false,
      );
      if (response.statusCode != 200) return const [];
      final decoded = json.decode(response.body);
      if (decoded is! List) return const [];
      return [
        for (final entry in decoded)
          if (entry is Map && entry['name'] is String)
            SearchCompletionSuggestion(
              value: entry['name'] as String,
              insertValue: entry['name'] as String,
              source: 'yande.re',
              score: (entry['count'] as num?)?.toInt() ?? 0,
              category: (entry['type'] as num?)?.toInt(),
            ),
      ];
    } catch (_) {
      return const [];
    }
  }

  void _setSearchInput(String text) {
    _updatingSearchText = true;
    try {
      _searchController.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    } finally {
      _updatingSearchText = false;
    }
  }

  void _rememberCompletionMetadata(Map<String, CompletionTagInfo> metadata) {
    for (final entry in metadata.entries) {
      final key = normalizeCompletionKey(entry.key);
      _completionInfoByInsertValue[key] = entry.value;
      _completionDisplayByInsertValue[key] = entry.value.label;
      final category = entry.value.category;
      if (category != null) _completionCategoryByInsertValue[key] = category;
    }
    while (_completionDisplayByInsertValue.length > 512) {
      final key = _completionDisplayByInsertValue.keys.first;
      _completionInfoByInsertValue.remove(key);
      _completionDisplayByInsertValue.remove(key);
      _completionCategoryByInsertValue.remove(key);
    }
  }

  String _resolvedChipDisplayLabel(SearchChip chip, TagDisplayMode mode) {
    final key = normalizeCompletionKey(chip.queryValue);
    final info = _completionInfoByInsertValue[key];
    if (info != null) {
      return info.resolveLabel(chip.queryValue, mode);
    }
    if (mode == TagDisplayMode.englishOnly) return chip.queryValue;
    if (chip.label != chip.queryValue) {
      return CompletionTagInfo(
        label: chip.label,
      ).resolveLabel(chip.queryValue, mode);
    }
    return chip.label;
  }

  int? _resolvedChipCategory(SearchChip chip) {
    if (chip.category != null) return chip.category;
    final key = normalizeCompletionKey(chip.queryValue);
    return _completionCategoryByInsertValue[key];
  }

  Future<void> _resolveChipLabel(SearchChip chip) async {
    try {
      final metadata = await _completionService.lookup([chip.queryValue]);
      if (!mounted) return;
      _rememberCompletionMetadata(metadata);
      final normalized = normalizeCompletionKey(chip.queryValue);
      final index = _searchChips.indexWhere((item) => identical(item, chip));
      final info = metadata[normalized];
      if (index >= 0 && info != null) {
        setState(() {
          _searchChips[index] = SearchChip(
            label: info.label,
            queryValue: chip.queryValue,
            category: info.category ?? chip.category,
            append: chip.append,
          );
        });
        return;
      }
      if (metadata.isEmpty &&
          chip.queryValue.codeUnits.any((unit) => unit > 0x7f)) {
        final candidates = await _completionService.search(
          chip.queryValue,
          limit: 5,
        );
        if (!mounted) return;
        final exact = candidates
            .where((item) => normalizeCompletionKey(item.value) == normalized)
            .firstOrNull;
        final currentIndex = _searchChips.indexWhere(
          (item) => identical(item, chip),
        );
        if (exact != null &&
            currentIndex >= 0 &&
            exact.insertValue != chip.queryValue) {
          setState(() {
            _searchChips[currentIndex] = SearchChip(
              label: exact.value,
              queryValue: exact.insertValue,
              category: exact.category ?? chip.category,
              append: chip.append,
            );
          });
          _fetchPosts();
        }
      }
    } catch (e) {
      debugPrint('Failed to resolve search tag label: $e');
    }
  }

  _SearchToken _currentSearchToken() {
    final text = _searchController.text;
    final cursor = _searchController.selection.baseOffset;
    final end = cursor < 0 ? text.length : cursor;
    final start = end == 0 ? 0 : text.lastIndexOf(' ', end - 1) + 1;
    return _SearchToken(value: text.substring(start, end).trim(), start: start);
  }

  void _applyCompletionSuggestion(SearchCompletionSuggestion suggestion) {
    final text = _searchController.text;
    final cursor = _searchController.selection.baseOffset;
    final end = cursor < 0 ? text.length : cursor;
    final token = _currentSearchToken();
    final prefix = text.substring(0, token.start);
    final suffix = text.substring(end);
    final remainingText = '$prefix$suffix'.trim();

    _cancelCompletionQuery();
    final chip = SearchChip(
      label: suggestion.value,
      queryValue: suggestion.insertValue,
      category: suggestion.category,
    );
    setState(() {
      _upsertSearchChip(chip);
      _setSearchInput(remainingText);
      _showSuggestions = false;
      _isQueryPending = false;
    });
    _fetchPosts();
    unawaited(_resolveChipLabel(chip));
  }

  void _removeSearchChip(int index) {
    setState(() {
      _searchChips.removeAt(index);
    });
    _fetchPosts();
  }

  void _addSearchChip(String label, String queryValue, {int? category}) {
    _cancelCompletionQuery();
    final chip = SearchChip(
      label: label,
      queryValue: queryValue,
      category: category,
    );
    setState(() {
      _upsertSearchChip(chip);
      _setSearchInput('');
      _showSuggestions = false;
      _isQueryPending = false;
    });
    _fetchPosts();
    unawaited(_resolveChipLabel(chip));
  }

  void _replaceWithSearchChip(
    String label,
    String queryValue, {
    int? category,
  }) {
    _cancelCompletionQuery();
    final chip = SearchChip(
      label: label,
      queryValue: queryValue,
      category: category,
      append: false,
    );
    setState(() {
      _searchChips
        ..clear()
        ..add(chip);
      _setSearchInput('');
      _showSuggestions = false;
      _isQueryPending = false;
    });
    _fetchPosts();
    unawaited(_resolveChipLabel(chip));
  }

  void _submitSearchText(String text) {
    _cancelCompletionQuery();
    final tokens = text
        .trim()
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList();
    if (tokens.isEmpty) {
      _fetchPosts();
      return;
    }
    final addedChips = <SearchChip>[];
    final knownSuggestions = [..._visibleSuggestions, ..._bootstrapSuggestions];
    setState(() {
      for (final token in tokens) {
        final key = normalizeCompletionKey(token);
        final exact = knownSuggestions
            .where(
              (item) =>
                  normalizeCompletionKey(item.value) == key ||
                  normalizeCompletionKey(item.insertValue) == key,
            )
            .firstOrNull;
        final chip = exact != null
            ? SearchChip(
                label: exact.value,
                queryValue: exact.insertValue,
                category: exact.category,
              )
            : SearchChip(
                label: _completionDisplayByInsertValue[key] ?? token,
                queryValue: token,
                category: _completionCategoryByInsertValue[key],
              );
        _upsertSearchChip(chip);
        addedChips.add(chip);
      }
      _setSearchInput('');
      _showSuggestions = false;
      _isQueryPending = false;
    });
    _fetchPosts();
    for (final chip in addedChips) {
      unawaited(_resolveChipLabel(chip));
    }
  }

  void _upsertSearchChip(SearchChip chip) {
    final normalizedQuery = normalizeCompletionKey(chip.queryValue.trim());
    if (normalizedQuery.isEmpty) return;

    _searchChips.removeWhere(
      (item) =>
          normalizeCompletionKey(item.queryValue.trim()) == normalizedQuery,
    );
    _searchChips.add(chip);
  }

  void _handleSearchResult(Object? result) {
    if (!mounted) return;
    if (result is SearchChip) {
      if (result.append) {
        _addSearchChip(
          result.label,
          result.queryValue,
          category: result.category,
        );
      } else {
        _replaceWithSearchChip(
          result.label,
          result.queryValue,
          category: result.category,
        );
      }
    } else if (result is String) {
      _replaceWithSearchChip(result, result);
    }
  }

  void _enterMultiSelectMode(int postId) {
    if (!_visiblePosts.any((post) => post.id == postId)) return;
    setState(() {
      _isMultiSelectMode = true;
      _selectedItems.add(postId);
    });
  }

  void _exitMultiSelectMode() {
    setState(() {
      _isMultiSelectMode = false;
      _selectedItems.clear();
    });
  }

  void _toggleSelection(int postId) {
    if (!_visiblePosts.any((post) => post.id == postId)) return;
    setState(() {
      if (_selectedItems.contains(postId)) {
        _selectedItems.remove(postId);
      } else {
        _selectedItems.add(postId);
      }
      if (_selectedItems.isEmpty) {
        _isMultiSelectMode = false;
      }
    });
  }

  Future<void> _batchDownload() async {
    if (_isDownloading) return;
    final itemsToDownload = _selectedPosts();

    if (itemsToDownload.isEmpty) {
      _exitMultiSelectMode();
      return;
    }

    setState(() => _isDownloading = true);
    try {
      final unfinished = await showDialog<Set<int>>(
        context: context,
        barrierDismissible: false,
        builder: (context) => DownloadProgressDialog(
          posts: itemsToDownload,
          saveMedia: widget.saveMedia,
          canSave: (post) =>
              mounted && _visiblePosts.any((visible) => visible.id == post.id),
        ),
      );
      if (!mounted) return;
      if (unfinished != null) {
        final available = _visiblePosts.map((post) => post.id).toSet();
        setState(() {
          _selectedItems
            ..clear()
            ..addAll(unfinished.intersection(available));
          _isMultiSelectMode = _selectedItems.isNotEmpty;
        });
      }
    } finally {
      if (mounted) setState(() => _isDownloading = false);
    }
  }

  void _batchCopyLinks() {
    final links = _selectedPosts()
        .map((post) => post.fileUrl ?? post.largeFileUrl)
        .where((url) => url != null)
        .join('\n');

    if (links.isNotEmpty) {
      Clipboard.setData(ClipboardData(text: links));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${_selectedItems.length} 个链接已复制')),
      );
    } else {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('没有可复制的链接')));
    }
    _exitMultiSelectMode();
  }

  List<Post> _selectedPosts() {
    final postsById = <int, Post>{};
    for (final post in _visiblePosts) {
      if (_selectedItems.contains(post.id)) {
        postsById.putIfAbsent(post.id, () => post);
      }
    }
    return postsById.values.toList();
  }

  List<String> getSelectedRatings() =>
      _activeSite.selectedRatingCodes(ratingOptions);

  Future<void> _fetchPosts({
    bool isLoadMore = false,
    bool isRefresh = false,
  }) async {
    if (!mounted || (isLoadMore && (_isLoading || !_hasMorePosts))) return;

    _postsCancelToken?.cancel();
    final cancelToken = NetworkCancelToken();
    _postsCancelToken = cancelToken;

    final requestGeneration = isLoadMore
        ? _requestGeneration
        : ++_requestGeneration;
    var requestPage = isLoadMore ? _page + 1 : 1;
    var appendResults = isLoadMore;
    final site = _activeSite;
    final displayMode = mounted
        ? TagDisplayScope.readOf(context).mode
        : TagDisplayMode.zhThenJa;
    if (!isLoadMore && !isRefresh) {
      final plan = site.buildQueryPlan(
        tags: _searchChips.map((chip) => chip.queryValue).toList(),
        ratings: getSelectedRatings(),
      );
      _activeQueryTags = plan.serverTags;
      _activeClientRatings = plan.clientRatings;
      final summary = [
        ..._searchChips.map(
          (chip) => _resolvedChipDisplayLabel(chip, displayMode),
        ),
        ...ratingOptions.entries
            .where((entry) => entry.value)
            .map((entry) => entry.key),
      ].join(' · ');
      _activeQuerySummary = summary.isEmpty ? '全部作品' : summary;
      _resetChromeScrollTravel();
    }
    final requestTags = _activeQueryTags;

    setState(() {
      _isLoading = true;
      _postsError = null;
      _failedLoadMore = false;
      if (!isLoadMore && !isRefresh) {
        _mobileChromeCollapsed = false;
        _posts = [];
        _visiblePosts = [];
        _page = 1;
        _hasMorePosts = true;
        _selectedItems.clear();
        _isMultiSelectMode = false;
      }
    });

    if (!isLoadMore && !isRefresh && _scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }

    try {
      for (var fetchedPages = 0; fetchedPages < 3; fetchedPages++) {
        final uri = site.buildPostsUri(
          tags: requestTags,
          page: requestPage,
          limit: 100,
        );
        final response = widget.fetchPosts == null
            ? await AppNetworkService.instance.get(
                uri,
                cancelToken: cancelToken,
              )
            : await widget.fetchPosts!(uri).timeout(
                const Duration(seconds: 25),
              );
        if (!mounted || requestGeneration != _requestGeneration) return;
        if (response.statusCode != 200) {
          _recordPostsError(switch (response.statusCode) {
            401 || 403 => '服务器拒绝访问（HTTP ${response.statusCode}），请检查站点权限或访问限制。',
            422 =>
              '${site.displayName} 匿名搜索超出标签组合上限（HTTP 422，Danbooru 最多同时组合 2 个标签），请删减标签或切换至 Yande.re。',
            429 => '请求过于频繁（HTTP 429），请稍后再试。',
            _ => '请求失败（HTTP ${response.statusCode}），请稍后重试。',
          }, isLoadMore: appendResults);
          return;
        }
        final newPosts = site.parsePosts(response.body);
        var addedVisible = false;
        setState(() {
          if (!appendResults) _posts = [];
          final knownIds = _posts.map((post) => post.id).toSet();
          final added = newPosts
              .where((post) => knownIds.add(post.id))
              .toList();
          _posts.addAll(added);
          addedVisible = added.any(_matchesActivePostFilters);
          _page = requestPage;
          _hasMorePosts = newPosts.isNotEmpty;
          _refreshVisiblePosts();
        });
        if (!_hasMorePosts || !_hasClientPostFilter || addedVisible) break;
        appendResults = true;
        requestPage++;
      }
    } on NetworkCancelledException {
      // A newer query, a proxy change or route disposal owns the next result.
    } on TimeoutException {
      if (mounted && requestGeneration == _requestGeneration) {
        _recordPostsError('连接超时，请检查网络后重试。', isLoadMore: appendResults);
      }
    } catch (error) {
      if (mounted && requestGeneration == _requestGeneration) {
        _recordPostsError(
          networkErrorMessage(error),
          isLoadMore: appendResults,
        );
      }
    } finally {
      if (mounted && requestGeneration == _requestGeneration) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _recordPostsError(String message, {required bool isLoadMore}) {
    setState(() {
      _postsError = message;
      _failedLoadMore = isLoadMore;
    });
  }

  void _retryPosts() {
    _fetchPosts(isLoadMore: _failedLoadMore, isRefresh: !_failedLoadMore);
  }

  void _clearSearch() {
    _searchFocusNode.unfocus();
    _cancelCompletionQuery();
    setState(() {
      _setSearchInput('');
      _searchChips.clear();
      ratingOptions.updateAll((key, value) => false);
      _activeClientRatings = null;
      _showSuggestions = false;
      _isQueryPending = false;
    });
    _fetchPosts();
  }

  void _dismissSearchOrSelection() {
    if (_showSuggestions || _searchFocusNode.hasFocus) {
      _searchFocusNode.unfocus();
      _pageFocusNode.requestFocus();
      _cancelCompletionQuery();
      setState(() {
        _showSuggestions = false;
        _isQueryPending = false;
      });
    } else if (_isMultiSelectMode) {
      _exitMultiSelectMode();
    }
  }

  void _navigateToDetail(int postId) async {
    if (_isMultiSelectMode || !_visiblePosts.any((post) => post.id == postId)) {
      return;
    }
    final candidatePosts = _activeClientRatings == null
        ? _posts
        : _posts
              .where(
                (post) => _activeClientRatings!.contains(
                  post.rating.trim().toLowerCase(),
                ),
              )
              .toList();
    final rawIndex = candidatePosts.indexWhere((post) => post.id == postId);
    if (rawIndex < 0) return;
    final result = await openPostDetailPage(
      context: context,
      posts: candidatePosts,
      initialIndex: rawIndex,
      blocklist: _blocklist,
      completionDisplayByValue: _completionDisplayByInsertValue,
      completionCategoryByValue: _completionCategoryByInsertValue,
      completionService: _completionService,
      site: _activeSite,
      activeSearchTags: _searchChips.map((chip) => chip.queryValue).toList(),
    );

    _handleSearchResult(result);
  }

  AppBar _buildDefaultAppBar({required bool narrow}) {
    final hiddenCount = _posts.length - _visiblePosts.length;
    final titleText = _effectiveAppBarTitle;
    final summary =
        '${_visiblePosts.length} 张 · $_activeQuerySummary'
        '${hiddenCount > 0 && _blocklist.isFiltering ? ' · 已屏蔽 $hiddenCount 张' : ''}';
    return AppBar(
      title: narrow
          ? Row(
              children: [
                if (!_mobileChromeCollapsed) ...[
                  const BrandMark(size: 30),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Tooltip(
                    message: _mobileChromeCollapsed ? summary : titleText,
                    child: Text(
                      _mobileChromeCollapsed ? summary : titleText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _mobileChromeCollapsed
                          ? Theme.of(context).textTheme.titleSmall
                          : null,
                    ),
                  ),
                ),
              ],
            )
          : Row(
              children: [
                const BrandMark(),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    titleText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
      actions: [
        if (narrow) _buildMobileSearchToggle(),
        IconButton(
          icon: const Icon(Icons.settings_outlined),
          tooltip: '设置',
          onPressed: () => Navigator.push<void>(
            context,
            MaterialPageRoute(
              builder: (_) => AppSettingsPage(
                blocklist: _blocklist,
                site: _activeSite,
                themePreferences: widget.themePreferences,
              ),
            ),
          ),
        ),
        IconButton(
          icon: const Icon(Icons.collections_bookmark_outlined),
          onPressed: () async {
            final result = await Navigator.push(
              context,
              MaterialPageRoute(
                builder: (context) => FavoritesPage(
                  blocklist: _blocklist,
                  completionDisplayByValue: _completionDisplayByInsertValue,
                  completionCategoryByValue: _completionCategoryByInsertValue,
                  completionService: _completionService,
                  site: _activeSite,
                ),
              ),
            );
            _handleSearchResult(result);
          },
          tooltip: '我的收藏',
        ),
      ],
    );
  }

  AppBar _buildMultiSelectAppBar({required bool narrow}) {
    return AppBar(
      leading: IconButton(
        icon: const Icon(Icons.close),
        tooltip: '退出多选',
        onPressed: _exitMultiSelectMode,
      ),
      title: Text(
        '${_selectedItems.length} 已选择',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      actions: [
        if (narrow) _buildMobileSearchToggle(),
        IconButton(
          tooltip: '下载选中作品',
          icon: const Icon(Icons.download),
          onPressed: _selectedItems.isEmpty || _isDownloading
              ? null
              : _batchDownload,
        ),
        IconButton(
          tooltip: '复制作品链接',
          icon: const Icon(Icons.link),
          onPressed: _selectedItems.isEmpty ? null : _batchCopyLinks,
        ),
      ],
    );
  }

  List<Object> _groupedCompletionRows() {
    final rows = <Object>[];
    final byCategory = <int?, List<SearchCompletionSuggestion>>{};
    for (final item in _visibleSuggestions) {
      byCategory.putIfAbsent(item.category, () => []).add(item);
    }

    final ordered = [
      ...AppTheme.tagCategoryOrder,
      ...byCategory.keys.where(
        (c) => c != null && !AppTheme.tagCategoryOrder.contains(c),
      ),
      null,
    ];

    for (final category in ordered) {
      final items = byCategory[category];
      if (items == null || items.isEmpty) continue;
      final name = category == null
          ? '未分类'
          : AppTheme.categoryDisplayName(category);
      rows.add((category, name));
      rows.addAll(items);
    }
    return rows;
  }

  Widget _buildCompletionPanel() {
    final isEmptyQuery = _currentSearchToken().value.isEmpty;
    final isWaiting = _isQueryPending || (_isCompletionLoading && isEmptyQuery);
    final errorText = isEmptyQuery
        ? _bootstrapLoadError
        : _completionQueryError;
    final statusText = _visibleSuggestions.isNotEmpty
        ? null
        : isWaiting
        ? '正在查找标签建议...'
        : errorText ?? '没有匹配的补全建议';

    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(AppRadius.surface),
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      child: statusText != null
          ? Padding(
              padding: const EdgeInsets.all(16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  statusText,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            )
          : Builder(
              builder: (context) {
                final rows = _groupedCompletionRows();
                return ListView.builder(
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  itemCount: rows.length,
                  itemBuilder: (context, index) {
                    final row = rows[index];
                    if (row is (int?, String)) {
                      final palette = AppTheme.categoryPalette(context, row.$1);
                      return Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 2),
                        child: Row(
                          children: [
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: palette.foreground,
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              row.$2,
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    color: palette.foreground,
                                    fontWeight: FontWeight.w600,
                                  ),
                            ),
                          ],
                        ),
                      );
                    }
                    final suggestion = row as SearchCompletionSuggestion;
                    final subtitle = formatCompletionSubtitle(
                      displayValue: suggestion.value,
                      insertValue: suggestion.insertValue,
                      score: suggestion.score,
                      source: suggestion.source,
                    );
                    return ListTile(
                      dense: true,
                      title: Text(
                        suggestion.value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: subtitle == null
                          ? null
                          : Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                      onTap: () => _applyCompletionSuggestion(suggestion),
                    );
                  },
                );
              },
            ),
    );
  }

  void _showTagValue(SearchChip chip, TagDisplayMode mode) {
    final display = _resolvedChipDisplayLabel(chip, mode);
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('搜索标签'),
        content: SingleChildScrollView(
          child: SelectableText(
            display == chip.queryValue
                ? chip.queryValue
                : '$display\n\n${chip.queryValue}',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Widget _buildSiteSelector() {
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final site in BooruSite.values)
          ChoiceChip(
            key: ValueKey('site_${site.id}'),
            showCheckmark: false,
            label: Text(site.displayName),
            selected: _activeSite == site,
            onSelected: (selected) {
              if (selected) _switchSite(site);
            },
          ),
      ],
    );
  }

  Widget _buildSearchPanel({
    required bool expanded,
    required TagDisplayMode displayMode,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return GallerySearchPanel(
          controller: _searchController,
          focusNode: _searchFocusNode,
          expanded: expanded,
          siteSelector: _buildSiteSelector(),
          hasQuery:
              _searchChips.isNotEmpty ||
              _searchController.text.isNotEmpty ||
              ratingOptions.values.any((selected) => selected),
          onClear: _clearSearch,
          onSearch: () {
            _searchFocusNode.unfocus();
            _submitSearchText(_searchController.text);
          },
          onSubmitted: (value) {
            _searchFocusNode.unfocus();
            _submitSearchText(value);
          },
          selectedTags: [
            for (var index = 0; index < _searchChips.length; index++)
              Builder(
                builder: (context) {
                  final chip = _searchChips[index];
                  final label = _resolvedChipDisplayLabel(chip, displayMode);
                  final category = _resolvedChipCategory(chip);
                  final palette = category == null
                      ? null
                      : AppTheme.categoryPalette(context, category);
                  return ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: (constraints.maxWidth - 32).clamp(
                        0,
                        double.infinity,
                      ),
                    ),
                    child: InputChip(
                      backgroundColor: palette?.background,
                      side: palette == null
                          ? null
                          : BorderSide(color: palette.border, width: 0.8),
                      deleteIconColor: palette?.foreground,
                      label: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: palette == null
                            ? null
                            : TextStyle(
                                color: palette.foreground,
                                fontWeight: FontWeight.w500,
                              ),
                      ),
                      tooltip: '查看完整标签',
                      deleteButtonTooltipMessage: '移除标签',
                      onPressed: () => _showTagValue(chip, displayMode),
                      onDeleted: () => _removeSearchChip(index),
                    ),
                  );
                },
              ),
          ],
          filters: [
            for (final entry in ratingOptions.entries)
              FilterChip(
                label: Text(entry.key),
                selected: entry.value,
                onSelected: (selected) {
                  setState(() => ratingOptions[entry.key] = selected);
                  _fetchPosts();
                },
              ),
          ],
          suggestions:
              _showSuggestions && !(_narrowLayout && _mobileChromeCollapsed)
              ? _buildCompletionPanel()
              : null,
        );
      },
    );
  }

  Widget _buildGallery() {
    if (_visiblePosts.isEmpty) {
      if (_isLoading) {
        return const GalleryEmptyState(
          icon: Icons.photo_library_outlined,
          title: '正在加载作品',
          subtitle: '精彩内容即将呈现',
          action: SizedBox(width: 180, child: LinearProgressIndicator()),
        );
      }
      if (_postsError != null) {
        return GalleryEmptyState(
          icon: Icons.cloud_off_outlined,
          title: '作品加载失败',
          subtitle: _postsError!,
          action: FilledButton.icon(
            onPressed: _retryPosts,
            icon: const Icon(Icons.refresh),
            label: const Text('重新加载'),
          ),
        );
      }
      if (_posts.isNotEmpty && _blocklist.isFiltering) {
        return GalleryEmptyState(
          icon: Icons.block,
          title: '当前作品均被屏蔽',
          subtitle: _hasMorePosts
              ? '已加载 ${_posts.length} 项。可以继续加载，或临时显示被屏蔽的作品。'
              : '已加载的 ${_posts.length} 项均命中屏蔽标签，已到最后一页。',
          action: _hasMorePosts
              ? FilledButton.icon(
                  key: const ValueKey('continue_filtered_pages'),
                  onPressed: () => _fetchPosts(isLoadMore: true),
                  icon: const Icon(Icons.expand_more),
                  label: const Text('继续加载'),
                )
              : null,
        );
      }
      if (_posts.isNotEmpty && _activeClientRatings != null) {
        return GalleryEmptyState(
          icon: Icons.filter_alt_off_outlined,
          title: '当前页没有匹配分级的结果',
          subtitle: _hasMorePosts
              ? '因 Danbooru 匿名双标签限制，分级已在本地过滤（已检查 ${_posts.length} 项），可继续向后加载。'
              : '已检查全部 ${_posts.length} 项结果，均不匹配当前所选分级。',
          action: _hasMorePosts
              ? FilledButton.icon(
                  key: const ValueKey('continue_filtered_pages'),
                  onPressed: () => _fetchPosts(isLoadMore: true),
                  icon: const Icon(Icons.expand_more),
                  label: const Text('继续加载'),
                )
              : null,
        );
      }
      return GalleryEmptyState(
        icon: Icons.image_search_outlined,
        title: '暂无结果',
        subtitle: '试试其他标签或筛选条件',
        action: _activeQueryTags.isNotEmpty || _activeClientRatings != null
            ? OutlinedButton(onPressed: _clearSearch, child: const Text('清空筛选'))
            : null,
      );
    }
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: _handleGalleryMetrics,
      child: Stack(
        children: [
          GalleryGrid(
            controller: _scrollController,
            onRefresh: () => _fetchPosts(isRefresh: true),
            itemCount: _visiblePosts.length,
            aspectRatioOf: (index) {
              final post = _visiblePosts[index];
              return galleryTileAspectRatio(post.imageWidth, post.imageHeight);
            },
            itemBuilder: (context, index) {
              final post = _visiblePosts[index];
              final isSelected = _selectedItems.contains(post.id);
              return PostThumbnailTile(
                key: ValueKey('post_${post.id}'),
                previewUrl: post.thumbnailUrl ?? post.previewFileUrl,
                highResUrl: post.fileUrl ?? post.largeFileUrl,
                heroTag: 'post_${post.id}',
                semanticLabel: '作品 ${post.id}',
                selected: _isMultiSelectMode ? isSelected : null,
                onTap: () {
                  if (_isMultiSelectMode) {
                    _toggleSelection(post.id);
                  } else {
                    _navigateToDetail(post.id);
                  }
                },
                onLongPress: () {
                  if (!_isMultiSelectMode) _enterMultiSelectMode(post.id);
                },
                overlay: isSelected ? const GallerySelectionMark() : null,
              );
            },
          ),
          Positioned(
            right: 16,
            bottom: 16,
            child: GalleryBackToTop(
              controller: _scrollController,
              onPressed: () {
                _setMobileChromeCollapsed(false);
                _scrollController.animateTo(
                  0,
                  duration: MediaQuery.disableAnimationsOf(context)
                      ? const Duration(milliseconds: 1)
                      : AppMotion.expressive,
                  curve: AppMotion.enter,
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGalleryPane({bool narrow = false}) {
    final blockedCount = _posts
        .where((post) => _blocklist.hides(postTagsForBlocking(post)))
        .length;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxHeight < 240;
        final showFeedback = _postsError != null && _visiblePosts.isNotEmpty;
        return Column(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: constraints.maxHeight * (showFeedback ? 0.6 : 0.5),
              ),
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    if (showFeedback)
                      GalleryRequestFeedback(
                        message: _postsError!,
                        onRetry: _retryPosts,
                        compact: compact,
                      ),
                    GalleryChromeRegion(
                      collapsed: narrow && _mobileChromeCollapsed,
                      child: Focus(
                        focusNode: _galleryActionsFocusNode,
                        skipTraversal: true,
                        child: Column(
                          children: [
                            if (!showFeedback || !compact)
                              GallerySectionHeader(
                                compact: narrow || compact,
                                count: _visiblePosts.length,
                                isLoading: _isLoading,
                                onRefresh: () => _fetchPosts(isRefresh: true),
                                onSelect:
                                    _visiblePosts.isEmpty || _isMultiSelectMode
                                    ? null
                                    : () => setState(
                                        () => _isMultiSelectMode = true,
                                      ),
                                onLoadMore:
                                    _visiblePosts.isNotEmpty &&
                                        _hasMorePosts &&
                                        !_isLoading &&
                                        _postsError == null
                                    ? () => _fetchPosts(isLoadMore: true)
                                    : null,
                              ),
                            TagBlocklistStatus(
                              blocklist: _blocklist,
                              hiddenCount: blockedCount,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(child: _buildGallery()),
            if (_isLoading && _visiblePosts.isNotEmpty)
              const LinearProgressIndicator(minHeight: 2),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final displayPrefs = TagDisplayScope.of(context);
    final horizontalPadding = MediaQuery.paddingOf(context).horizontal;
    return AnimatedBuilder(
      animation: displayPrefs,
      builder: (context, _) => LayoutBuilder(
        builder: (context, constraints) {
          final availableWidth = constraints.maxWidth - horizontalPadding;
          _narrowLayout = availableWidth < kGallerySidebarBreakpoint;
          return _buildPage(
            narrow: _narrowLayout,
            displayMode: displayPrefs.mode,
          );
        },
      ),
    );
  }

  Widget _buildPage({
    required bool narrow,
    required TagDisplayMode displayMode,
  }) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _focusSearch,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
            _focusSearch,
        const SingleActivator(LogicalKeyboardKey.escape):
            _dismissSearchOrSelection,
      },
      child: Focus(
        focusNode: _pageFocusNode,
        autofocus: true,
        child: PopScope(
          canPop: !_isMultiSelectMode,
          onPopInvokedWithResult: (didPop, result) {
            if (!didPop && _isMultiSelectMode) _exitMultiSelectMode();
          },
          child: Scaffold(
            appBar: _isMultiSelectMode
                ? _buildMultiSelectAppBar(narrow: narrow)
                : _buildDefaultAppBar(narrow: narrow),
            body: SafeArea(
              top: false,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final expanded = !narrow;
                  final panel = _buildSearchPanel(
                    expanded: expanded,
                    displayMode: displayMode,
                  );
                  if (expanded) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          width: 304,
                          child: Material(
                            color: Theme.of(
                              context,
                            ).colorScheme.surfaceContainerLow,
                            child: SingleChildScrollView(child: panel),
                          ),
                        ),
                        const VerticalDivider(width: 1),
                        Expanded(child: _buildGalleryPane()),
                      ],
                    );
                  }
                  return Column(
                    children: [
                      GalleryChromeRegion(
                        collapsed: _mobileChromeCollapsed,
                        child: Focus(
                          focusNode: _searchRegionFocusNode,
                          skipTraversal: true,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxHeight: constraints.maxHeight * 0.42,
                                ),
                                child: SingleChildScrollView(child: panel),
                              ),
                              const Divider(height: 1),
                            ],
                          ),
                        ),
                      ),
                      Expanded(child: _buildGalleryPane(narrow: true)),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
