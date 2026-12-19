import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'app_settings_page.dart';
import 'app_theme.dart';
import 'booru_site.dart';
import 'completion_normalization.dart';
import 'completion_service.dart';
import 'favorites_manager.dart';
import 'gallery_controls.dart';
import 'gallery_grid.dart';
import 'main.dart' show SearchChip;
import 'media_utils.dart';
import 'post_detail_page.dart';
import 'post.dart';
import 'post_filter.dart';
import 'network/app_network_service.dart';
import 'tag_blocklist.dart';
import 'tag_blocklist_page.dart';
import 'tag_display_preferences.dart';

class FavoritesPage extends StatefulWidget {
  final Map<String, String> completionDisplayByValue;
  final Map<String, int> completionCategoryByValue;
  final CompletionService? completionService;
  final FavoritesManager? manager;
  final TagBlocklist? blocklist;
  final AppNetworkService? networkService;
  final BooruSite site;

  const FavoritesPage({
    super.key,
    this.completionDisplayByValue = const {},
    this.completionCategoryByValue = const {},
    this.completionService,
    this.manager,
    this.blocklist,
    this.networkService,
    this.site = BooruSite.danbooru,
  });

  @override
  State<FavoritesPage> createState() => _FavoritesPageState();
}

class _FavoritesPageState extends State<FavoritesPage>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  late BooruSite _activeSite;
  late FavoritesManager _favoritesManager;
  late AppNetworkService _networkService;
  TagBlocklist? _blocklist;
  TagBlocklist get _rules => _blocklist ?? TagBlocklist.instance;
  bool _isMutating = false;

  // ============ Data ============
  List<Map<String, dynamic>> _favoritePosts = [];
  List<String> _favoriteTags = [];
  List<Map<String, dynamic>> _browsingHistory = [];
  bool _isLoading = true;
  // Reloads after the first successful read keep the lists and their scroll
  // positions mounted instead of replacing the page with a spinner.
  bool _hasLoadedData = false;
  int _dataGeneration = 0;
  String? _loadError;
  bool _isLegacyRecoveryError = false;
  NetworkCancelToken? _previewCancelToken;
  int _previewGeneration = 0;
  final Map<String, CompletionTagInfo> _completionMetadata = {};
  final Map<String, int> _storedCategoryByTag = {};

  // ============ 标签筛选状态 ============
  final Object _favTapRegionGroup = Object();
  final TextEditingController _favFilterController = TextEditingController();
  final FocusNode _favFilterFocusNode = FocusNode();
  final List<String> _favFilterChips = [];
  List<String> _allFavTags = [];
  List<String> _favSuggestions = [];
  bool _showFavSuggestions = false;

  final Object _histTapRegionGroup = Object();
  final TextEditingController _histFilterController = TextEditingController();
  final FocusNode _histFilterFocusNode = FocusNode();
  final List<String> _histFilterChips = [];
  List<String> _allHistTags = [];
  List<String> _histSuggestions = [];
  bool _showHistSuggestions = false;

  final TextEditingController _tagFilterController = TextEditingController();
  String _tagFilterText = '';

  int? _selectedTagCategory;

  // ============ 标签预览数据 ============
  final Map<String, List<Post>> _tagPreviewPosts = {};
  final Set<String> _tagPreviewLoading = {};
  final Set<String> _tagPreviewFailed = {};

  static const Duration _previewRequestDelay = Duration(milliseconds: 300);

  @override
  void initState() {
    super.initState();
    _activeSite = widget.manager?.site ?? widget.site;
    _favoritesManager = widget.manager ?? FavoritesManager.forSite(_activeSite);
    _networkService = widget.networkService ?? AppNetworkService.instance;
    _networkService.addListener(_networkSettingsChanged);
    _tabController = TabController(length: 3, vsync: this);
    _tabController.addListener(() {
      if (!_tabController.indexIsChanging) {
        setState(() {});
      }
    });
    _tagFilterController.addListener(() {
      setState(() {
        _tagFilterText = _tagFilterController.text;
      });
    });
    _favFilterController.addListener(_onFavFilterChanged);
    _histFilterController.addListener(_onHistFilterChanged);
    _favFilterFocusNode.addListener(_onFavFilterFocusChanged);
    _histFilterFocusNode.addListener(_onHistFilterFocusChanged);
    _loadData();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bindBlocklist();
  }

  void _bindBlocklist() {
    final store = widget.blocklist ?? TagBlocklistScope.of(context);
    if (identical(store, _blocklist)) return;
    _blocklist?.removeListener(_blocklistChanged);
    _blocklist = store;
    store.addListener(_blocklistChanged);
  }

  void _blocklistChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant FavoritesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.blocklist != widget.blocklist) _bindBlocklist();
    if (oldWidget.networkService != widget.networkService) {
      _networkService.removeListener(_networkSettingsChanged);
      _networkService = widget.networkService ?? AppNetworkService.instance;
      _networkService.addListener(_networkSettingsChanged);
      unawaited(_loadTagPreviews(force: true));
    }
    if (oldWidget.manager != widget.manager || oldWidget.site != widget.site) {
      _activeSite = widget.manager?.site ?? widget.site;
      _favoritesManager =
          widget.manager ?? FavoritesManager.forSite(_activeSite);
      unawaited(_loadData());
    }
  }

  void _switchSite(BooruSite site) {
    if (widget.manager != null || site == _activeSite) return;
    _previewCancelToken?.cancel();
    setState(() {
      _activeSite = site;
      _favoritesManager = FavoritesManager.forSite(site);
      _hasLoadedData = false;
      _tagPreviewPosts.clear();
      _tagPreviewLoading.clear();
      _tagPreviewFailed.clear();
      _favFilterChips.clear();
      _histFilterChips.clear();
      _selectedTagCategory = null;
    });
    _favFilterController.clear();
    _histFilterController.clear();
    _tagFilterController.clear();
    unawaited(_loadData());
  }

  @override
  void dispose() {
    _previewCancelToken?.cancel();
    _networkService.removeListener(_networkSettingsChanged);
    _blocklist?.removeListener(_blocklistChanged);
    _tabController.dispose();
    _favFilterController.removeListener(_onFavFilterChanged);
    _histFilterController.removeListener(_onHistFilterChanged);
    _favFilterFocusNode.removeListener(_onFavFilterFocusChanged);
    _histFilterFocusNode.removeListener(_onHistFilterFocusChanged);
    _favFilterController.dispose();
    _favFilterFocusNode.dispose();
    _histFilterController.dispose();
    _histFilterFocusNode.dispose();
    _tagFilterController.dispose();
    super.dispose();
  }

  TagDisplayMode get _displayMode =>
      mounted ? TagDisplayScope.readOf(context).mode : TagDisplayMode.zhThenJa;

  String _displayLabelForTag(String tag, [TagDisplayMode? modeOverride]) {
    final mode = modeOverride ?? _displayMode;
    final key = normalizeCompletionKey(tag);
    final info = _completionMetadata[key];
    if (info != null) {
      return info.resolveLabel(tag, mode);
    }
    if (mode == TagDisplayMode.englishOnly) return tag;
    final cached = widget.completionDisplayByValue[key];
    if (cached != null && cached.trim().isNotEmpty) {
      return CompletionTagInfo(label: cached).resolveLabel(tag, mode);
    }
    return tag;
  }

  void _extractAllTags() {
    final favSet = <String>{};
    for (final post in _favoritePosts) {
      final tagStr = _postTagString(post);
      if (tagStr.isNotEmpty) {
        favSet.addAll(tagStr.split(' ').where((t) => t.isNotEmpty));
      }
    }
    _allFavTags = favSet.toList()..sort();

    final histSet = <String>{};
    for (final post in _browsingHistory) {
      final tagStr = _postTagString(post);
      if (tagStr.isNotEmpty) {
        histSet.addAll(tagStr.split(' ').where((t) => t.isNotEmpty));
      }
    }
    _allHistTags = histSet.toList()..sort();
  }

  void _onFavFilterChanged() {
    final text = _favFilterController.text;
    if (text.isEmpty) {
      setState(() {
        _favSuggestions = [];
        _showFavSuggestions = false;
      });
      return;
    }
    final query = normalizeCompletionKey(text);
    setState(() {
      _favSuggestions = _allFavTags
          .where(
            (tag) =>
                normalizeCompletionKey(tag).contains(query) ||
                normalizeCompletionKey(
                  _displayLabelForTag(tag),
                ).contains(query),
          )
          .take(20)
          .toList();
      _showFavSuggestions =
          _favFilterFocusNode.hasFocus && _favSuggestions.isNotEmpty;
    });
  }

  void _onFavFilterFocusChanged() {
    if (!_favFilterFocusNode.hasFocus) {
      setState(() => _showFavSuggestions = false);
    } else if (_favFilterController.text.isNotEmpty) {
      _onFavFilterChanged();
    }
  }

  void _onHistFilterChanged() {
    final text = _histFilterController.text;
    if (text.isEmpty) {
      setState(() {
        _histSuggestions = [];
        _showHistSuggestions = false;
      });
      return;
    }
    final query = normalizeCompletionKey(text);
    setState(() {
      _histSuggestions = _allHistTags
          .where(
            (tag) =>
                normalizeCompletionKey(tag).contains(query) ||
                normalizeCompletionKey(
                  _displayLabelForTag(tag),
                ).contains(query),
          )
          .take(20)
          .toList();
      _showHistSuggestions =
          _histFilterFocusNode.hasFocus && _histSuggestions.isNotEmpty;
    });
  }

  void _onHistFilterFocusChanged() {
    if (!_histFilterFocusNode.hasFocus) {
      setState(() => _showHistSuggestions = false);
    } else if (_histFilterController.text.isNotEmpty) {
      _onHistFilterChanged();
    }
  }

  void _networkSettingsChanged() {
    if (mounted) unawaited(_loadTagPreviews(force: true));
  }

  Future<void> _loadData({bool refresh = false}) async {
    if (!mounted) return;
    final generation = ++_dataGeneration;
    setState(() {
      _isLoading = true;
      _loadError = null;
      _isLegacyRecoveryError = false;
    });
    try {
      if (refresh) await _favoritesManager.reload();
      final posts = await _favoritesManager.getFavoritePostsFull();
      final tagEntries = await _favoritesManager.getFavoriteTagEntries();
      final history = await _favoritesManager.getBrowsingHistory();
      if (!mounted || generation != _dataGeneration) return;

      final tags = <String>[];
      final storedCategories = <String, int>{};
      for (final entry in tagEntries) {
        final tag = entry['tag'] as String? ?? '';
        if (tag.isEmpty) continue;
        tags.add(tag);
        final category = entry['category'];
        if (category is int) {
          storedCategories[normalizeCompletionKey(tag)] = category;
        }
      }
      setState(() {
        _hasLoadedData = true;
        _favoritePosts = posts;
        _favoriteTags = tags;
        _browsingHistory = history;
        _storedCategoryByTag
          ..clear()
          ..addAll(storedCategories);
        _extractAllTags();
      });
      unawaited(_loadCompletionMetadata(generation, tagEntries));
      unawaited(_loadTagPreviews());
    } catch (error) {
      if (mounted && generation == _dataGeneration) {
        setState(() {
          _hasLoadedData = false;
          _isLegacyRecoveryError = error is LegacyFavoritesRecoveryException;
          _loadError = error is LegacyFavoritesRecoveryException
              ? error.toString()
              : '无法读取收藏数据。原始数据已保留，请重试。';
        });
      }
    } finally {
      if (mounted && generation == _dataGeneration) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _loadCompletionMetadata(
    int generation,
    List<Map<String, dynamic>> favoriteEntries,
  ) async {
    final tags = <String>{
      ..._favoriteTags,
      ..._allFavTags,
      ..._allHistTags,
    }.map(normalizeCompletionKey).toSet().toList();
    final service = widget.completionService;
    if (service != null) {
      for (var start = 0; start < tags.length; start += 256) {
        if (!mounted || generation != _dataGeneration) return;
        final end = start + 256 < tags.length ? start + 256 : tags.length;
        try {
          final metadata = await service.lookup(tags.sublist(start, end));
          if (!mounted || generation != _dataGeneration) return;
          setState(() => _completionMetadata.addAll(metadata));
        } catch (e) {
          debugPrint('Failed to load favorite tag metadata: $e');
        }
      }
    }
    try {
      for (final entry in favoriteEntries) {
        if (!mounted || generation != _dataGeneration) return;
        final tag = entry['tag'] as String? ?? '';
        if (tag.isEmpty || entry['category'] != null) continue;
        final category = _categoryForTag(tag);
        if (category == null) continue;
        await _favoritesManager.updateFavoriteTagCategory(tag, category);
        if (!mounted || generation != _dataGeneration) return;
        _storedCategoryByTag[normalizeCompletionKey(tag)] = category;
      }
    } catch (e) {
      debugPrint('Failed to migrate favorite tag categories: $e');
    }
  }

  Future<void> _loadTagPreviews({bool force = false}) async {
    _previewCancelToken?.cancel();
    final cancelToken = NetworkCancelToken();
    _previewCancelToken = cancelToken;
    final generation = ++_previewGeneration;
    final site = _activeSite;
    final tags = _favoriteTags.where((tag) {
      return force ||
          !_tagPreviewPosts.containsKey(tag) ||
          _tagPreviewFailed.contains(tag);
    }).toList();
    if (!mounted) return;
    setState(_tagPreviewLoading.clear);
    var next = 0;

    Future<void> worker() async {
      while (mounted &&
          generation == _previewGeneration &&
          next < tags.length) {
        final tag = tags[next++];
        setState(() {
          _tagPreviewLoading.add(tag);
          _tagPreviewFailed.remove(tag);
        });
        try {
          final uri = site.buildTagPreviewUri(tag, limit: 8);
          final response = await _networkService.get(
            uri,
            cancelToken: cancelToken,
            timeout: const Duration(seconds: 12),
          );
          if (!mounted || generation != _previewGeneration) return;
          if (response.statusCode == 200) {
            final posts = site.parsePosts(response.body);
            setState(() => _tagPreviewPosts[tag] = posts);
          } else {
            setState(() => _tagPreviewFailed.add(tag));
          }
        } on NetworkCancelledException {
          return;
        } catch (_) {
          if (mounted && generation == _previewGeneration) {
            setState(() => _tagPreviewFailed.add(tag));
          }
        } finally {
          if (mounted && generation == _previewGeneration) {
            setState(() => _tagPreviewLoading.remove(tag));
          }
        }
        if (next < tags.length) {
          await Future<void>.delayed(_previewRequestDelay);
        }
      }
    }

    await Future.wait([worker(), worker()]);
  }

  List<Map<String, dynamic>> _filterPosts(
    List<Map<String, dynamic>> posts,
    List<String> filterChips,
  ) {
    if (filterChips.isEmpty) return posts;
    return posts.where((post) {
      final tokens = _postTagString(post)
          .split(RegExp(r'\s+'))
          .where((tag) => tag.isNotEmpty)
          .map(TagBlocklist.canonicalTag)
          .toSet();
      return filterChips.every(
        (chip) => tokens.contains(TagBlocklist.canonicalTag(chip)),
      );
    }).toList();
  }

  List<Map<String, dynamic>> _visiblePosts(List<Map<String, dynamic>> posts) =>
      posts.where((post) => !_rules.hides(_postTagString(post))).toList();

  String _postTagString(Map<String, dynamic> post) =>
      postTagsForBlocking(Post.fromJson(post));

  int? _categoryForTag(String tag) {
    final key = normalizeCompletionKey(tag);
    return _completionMetadata[key]?.category ??
        widget.completionCategoryByValue[key] ??
        _storedCategoryByTag[key];
  }

  List<String> _getFilteredTags() {
    final query = normalizeCompletionKey(_tagFilterText);
    return _favoriteTags.where((tag) {
      if (_selectedTagCategory != null &&
          _categoryForTag(tag) != _selectedTagCategory) {
        return false;
      }
      if (query.isNotEmpty &&
          !normalizeCompletionKey(tag).contains(query) &&
          !normalizeCompletionKey(_displayLabelForTag(tag)).contains(query)) {
        return false;
      }
      return true;
    }).toList();
  }

  List<Object> _groupedFavoriteTags() {
    final filtered = _getFilteredTags();
    final rows = <Object>[];
    final byCategory = <int?, List<String>>{};
    for (final tag in filtered) {
      final cat = _categoryForTag(tag);
      byCategory.putIfAbsent(cat, () => []).add(tag);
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
      rows.add(name);
      rows.addAll(items);
    }
    return rows;
  }

  Widget _buildTagCategoryChip(int? category, String label) {
    final selected = _selectedTagCategory == category;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) {
          setState(() {
            _selectedTagCategory = category;
          });
        },
      ),
    );
  }

  // ============ 操作（全部附带撤销支持） ============
  Future<void> _mutateCollection(
    Future<void> Function() write, {
    VoidCallback? onCommitted,
    required String successMessage,
    Future<void> Function()? onUndo,
  }) async {
    if (!mounted || _isMutating) return;
    setState(() => _isMutating = true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final manager = _favoritesManager;
    try {
      await write();
      if (!mounted) return;
      onCommitted?.call();
      await _loadData();
      if (!mounted || messenger == null || !messenger.mounted) return;
      messenger.removeCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Text(successMessage),
          action: onUndo == null
              ? null
              : SnackBarAction(
                  label: '撤销',
                  onPressed: () {
                    unawaited(() async {
                      try {
                        await onUndo();
                        if (mounted && identical(_favoritesManager, manager)) {
                          await _loadData();
                        }
                      } catch (_) {
                        if (messenger.mounted) {
                          messenger.showSnackBar(
                            const SnackBar(content: Text('撤销未能保存，请稍后重试。')),
                          );
                        }
                      }
                    }());
                  },
                ),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('更改未能保存，原有收藏和历史已保留，请重试。')));
    } finally {
      if (mounted) setState(() => _isMutating = false);
    }
  }

  Future<void> _removePost(int postId) {
    final index = _favoritePosts.indexWhere((item) => item['id'] == postId);
    final snapshot = index >= 0
        ? Map<String, dynamic>.from(_favoritePosts[index])
        : null;
    final manager = _favoritesManager;
    return _mutateCollection(
      () => manager.removeFavorite(postId),
      successMessage: '已取消收藏',
      onUndo: snapshot == null
          ? null
          : () => manager.restoreFavoritePost(snapshot, index: index),
    );
  }

  Future<void> _removeTag(String tag) {
    final index = _favoriteTags.indexOf(tag);
    final category = _categoryForTag(tag);
    final manager = _favoritesManager;
    return _mutateCollection(
      () => manager.removeFavoriteTag(tag),
      onCommitted: () {
        _tagPreviewPosts.remove(tag);
        _tagPreviewLoading.remove(tag);
        _tagPreviewFailed.remove(tag);
      },
      successMessage: '已取消收藏标签',
      onUndo: index < 0
          ? null
          : () => manager.restoreFavoriteTag(
              tag,
              category: category,
              index: index,
            ),
    );
  }

  void _copyTag(String tag) {
    Clipboard.setData(ClipboardData(text: tag));
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('已复制标签: $tag')));
  }

  void _searchTag(String tag) {
    Navigator.pop(
      context,
      SearchChip(
        label: _displayLabelForTag(tag, TagDisplayMode.zhThenJa),
        queryValue: tag,
        category: _categoryForTag(tag),
        append: false,
      ),
    );
  }

  Future<void> _confirmAndClearHistory() async {
    if (_browsingHistory.isEmpty || _isMutating) return;
    final count = _browsingHistory.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清空浏览历史'),
        content: Text('确定要清空全部 $count 条浏览记录吗？清空后可通过底部提示一键撤销。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final snapshot = _browsingHistory
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
    final manager = _favoritesManager;
    await _mutateCollection(
      manager.clearBrowsingHistory,
      successMessage: '已清空浏览历史',
      onUndo: () => manager.restoreBrowsingHistory(snapshot),
    );
  }

  Future<void> _showFavoritePostOptions(
    List<Map<String, dynamic>> matchingPosts,
    Map<String, dynamic> post,
  ) async {
    final postId = post['id'] as int;
    final source = (post['file_url'] ?? post['large_file_url']) as String?;
    final action = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '收藏作品 #$postId',
                    style: Theme.of(sheetContext).textTheme.titleMedium,
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.open_in_full),
                title: const Text('查看作品详情'),
                onTap: () => Navigator.pop(sheetContext, 'open'),
              ),
              if (source != null)
                ListTile(
                  leading: const Icon(Icons.download_outlined),
                  title: const Text('保存原图或视频'),
                  onTap: () => Navigator.pop(sheetContext, 'save'),
                ),
              ListTile(
                leading: Icon(
                  Icons.favorite_border,
                  color: Theme.of(sheetContext).colorScheme.error,
                ),
                title: Text(
                  '取消收藏',
                  style: TextStyle(
                    color: Theme.of(sheetContext).colorScheme.error,
                  ),
                ),
                onTap: () => Navigator.pop(sheetContext, 'remove'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'open':
        await _navigateToDetail(matchingPosts, postId);
      case 'save':
        if (source != null) {
          await saveMediaToGallery(context, source);
        }
      case 'remove':
        await _removePost(postId);
    }
  }

  Future<void> _navigateToDetail(
    List<Map<String, dynamic>> postMaps,
    int selectedPostId,
  ) async {
    final posts = postMaps.map((m) => Post.fromJson(m)).toList();
    final index = posts.indexWhere((post) => post.id == selectedPostId);
    if (index < 0 || _rules.hides(postTagsForBlocking(posts[index]))) return;
    final result = await openPostDetailPage(
      context: context,
      posts: posts,
      initialIndex: index,
      completionDisplayByValue: widget.completionDisplayByValue,
      completionCategoryByValue: widget.completionCategoryByValue,
      completionService: widget.completionService,
      blocklist: _rules,
      site: _activeSite,
    );
    if (!mounted) return;
    if (result != null) {
      Navigator.pop(context, result);
    } else {
      await _loadData();
    }
  }

  Future<void> _navigateToDetailFromPosts(
    List<Post> posts,
    int selectedPostId,
  ) async {
    final index = posts.indexWhere((post) => post.id == selectedPostId);
    if (index < 0 || _rules.hides(postTagsForBlocking(posts[index]))) return;
    final result = await openPostDetailPage(
      context: context,
      posts: posts,
      initialIndex: index,
      completionDisplayByValue: widget.completionDisplayByValue,
      completionCategoryByValue: widget.completionCategoryByValue,
      completionService: widget.completionService,
      blocklist: _rules,
      site: _activeSite,
    );
    if (!mounted) return;
    if (result != null) {
      Navigator.pop(context, result);
    } else {
      await _loadData();
    }
  }

  void _addFavFilterChip(String tag) {
    setState(() {
      if (!_favFilterChips.contains(tag)) {
        _favFilterChips.add(tag);
        _favFilterController.clear();
        _showFavSuggestions = false;
      }
    });
  }

  void _removeFavFilterChip(int index) {
    setState(() => _favFilterChips.removeAt(index));
  }

  void _addHistFilterChip(String tag) {
    setState(() {
      if (!_histFilterChips.contains(tag)) {
        _histFilterChips.add(tag);
        _histFilterController.clear();
        _showHistSuggestions = false;
      }
    });
  }

  void _removeHistFilterChip(int index) {
    setState(() => _histFilterChips.removeAt(index));
  }

  @override
  Widget build(BuildContext context) {
    final displayPrefs = TagDisplayScope.of(context);
    return AnimatedBuilder(
      animation: displayPrefs,
      builder: (context, _) {
        final tabHeight = 28 + MediaQuery.textScalerOf(context).scale(20);
        final scheme = Theme.of(context).colorScheme;
        return Scaffold(
          appBar: AppBar(
            title: const Text('我的收藏'),
            bottom: TabBar(
              controller: _tabController,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              labelPadding: const EdgeInsets.symmetric(horizontal: 16),
              indicatorSize: TabBarIndicatorSize.tab,
              indicatorPadding: const EdgeInsets.symmetric(vertical: 6),
              indicator: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(999),
              ),
              dividerColor: Colors.transparent,
              labelColor: scheme.onPrimaryContainer,
              splashBorderRadius: BorderRadius.circular(999),
              tabs: [
                _collectionTab(
                  tabHeight,
                  Icons.image_outlined,
                  '图片 (${_favoritePosts.length})',
                ),
                _collectionTab(
                  tabHeight,
                  Icons.label_outline,
                  '标签 (${_favoriteTags.length})',
                ),
                _collectionTab(
                  tabHeight,
                  Icons.history,
                  '历史 (${_browsingHistory.length})',
                ),
              ],
            ),
            actions: [
              if (widget.manager == null)
                PopupMenuButton<BooruSite>(
                  key: const ValueKey('favorites_site_selector'),
                  tooltip: '切换收藏图源',
                  initialValue: _activeSite,
                  onSelected: _switchSite,
                  icon: const Icon(Icons.public),
                  itemBuilder: (context) => [
                    for (final site in BooruSite.values)
                      CheckedPopupMenuItem<BooruSite>(
                        value: site,
                        checked: site == _activeSite,
                        child: Text(site.displayName),
                      ),
                  ],
                ),
              PopupMenuButton<String>(
                key: const ValueKey('favorites_backup_menu'),
                tooltip: '备份导入与导出',
                icon: const Icon(Icons.import_export),
                onSelected: (action) async {
                  if (action == 'export_file') {
                    await exportCollectionBackupFile(
                      context,
                      manager: _favoritesManager,
                    );
                  } else if (action == 'import') {
                    final imported = await showImportCollectionBackupDialog(
                      context,
                      manager: _favoritesManager,
                      blocklist: _rules,
                    );
                    if (imported && mounted) {
                      await _loadData(refresh: true);
                    }
                  }
                },
                itemBuilder: (context) => const [
                  PopupMenuItem(
                    value: 'export_file',
                    child: Text('导出备份文件 (.json)'),
                  ),
                  PopupMenuItem(value: 'import', child: Text('导入 / 恢复备份')),
                ],
              ),
              IconButton(
                icon: const Icon(Icons.copy_all_outlined),
                onPressed: () =>
                    copyCollectionBackup(context, manager: _favoritesManager),
                tooltip: '复制收藏备份',
              ),
              IconButton(
                icon: const Icon(Icons.refresh),
                onPressed: _isLoading || _isMutating
                    ? null
                    : () => _loadData(refresh: true),
                tooltip: '刷新',
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            child: _isLoading && !_hasLoadedData
                ? const Center(child: CircularProgressIndicator())
                : _loadError != null
                ? GalleryEmptyState(
                    icon: Icons.warning_amber_outlined,
                    title: '收藏暂时无法读取',
                    subtitle: _loadError!,
                    action: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      children: [
                        if (_isLegacyRecoveryError)
                          FilledButton.icon(
                            onPressed: _isMutating
                                ? null
                                : () async {
                                    setState(() => _isMutating = true);
                                    try {
                                      final ok =
                                          await hydrateLegacyFavoritesWithFeedback(
                                            context,
                                            manager: _favoritesManager,
                                            site: _activeSite,
                                            networkService: _networkService,
                                          );
                                      if (ok && mounted) {
                                        await _loadData(refresh: true);
                                      }
                                    } finally {
                                      if (mounted) {
                                        setState(() => _isMutating = false);
                                      }
                                    }
                                  },
                            icon: const Icon(Icons.auto_fix_high),
                            label: const Text('一键补全详情'),
                          ),
                        FilledButton(
                          onPressed: () => _loadData(refresh: true),
                          child: const Text('重试'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => copyCollectionBackup(
                            context,
                            manager: _favoritesManager,
                          ),
                          icon: const Icon(Icons.copy_all_outlined),
                          label: const Text('复制备份'),
                        ),
                      ],
                    ),
                  )
                : Stack(
                    children: [
                      TabBarView(
                        controller: _tabController,
                        children: [
                          _buildPostsTab(),
                          _buildTagsTab(),
                          _buildHistoryTab(),
                        ],
                      ),
                      if (_isLoading)
                        const Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: LinearProgressIndicator(minHeight: 2),
                        ),
                    ],
                  ),
          ),
        );
      },
    );
  }

  static Tab _collectionTab(double height, IconData icon, String label) => Tab(
    height: height,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [Icon(icon, size: 18), const SizedBox(width: 6), Text(label)],
    ),
  );

  static double _tileAspectRatio(Map<String, dynamic> post) {
    final width = post['image_width'];
    final height = post['image_height'];
    return galleryTileAspectRatio(
      width is num ? width : null,
      height is num ? height : null,
    );
  }

  Widget _buildPostsTab() {
    final matchingPosts = _filterPosts(_favoritePosts, _favFilterChips);
    final filteredPosts = _visiblePosts(matchingPosts);
    final hiddenCount = matchingPosts.length - filteredPosts.length;
    final hasSavedPosts = _favoritePosts.isNotEmpty;

    return _buildCollectionLayout(
      hiddenCount: hiddenCount,
      header: _buildSmartFilterInput(
        tapRegionGroup: _favTapRegionGroup,
        controller: _favFilterController,
        focusNode: _favFilterFocusNode,
        chips: _favFilterChips,
        labelText: '筛选收藏图片',
        hintText: '输入标签筛选收藏...',
        clearTooltip: '清空收藏筛选',
        onClear: () {
          setState(() => _favFilterChips.clear());
          _favFilterController.clear();
          _favFilterFocusNode.unfocus();
        },
        onAdd: _addFavFilterChip,
        onRemove: _removeFavFilterChip,
        suggestions: _favSuggestions,
        showSuggestions: _showFavSuggestions,
        onDismissSuggestions: () => setState(() => _showFavSuggestions = false),
      ),
      content: filteredPosts.isEmpty
          ? _buildEmptyState(
              icon: hasSavedPosts
                  ? Icons.filter_alt_off_outlined
                  : Icons.favorite_border,
              title: hiddenCount > 0
                  ? '收藏作品已被屏蔽'
                  : hasSavedPosts
                  ? '没有匹配的收藏'
                  : '还没有收藏的图片',
              subtitle: hiddenCount > 0
                  ? '原始收藏仍保留。可临时显示作品或管理屏蔽规则。'
                  : hasSavedPosts
                  ? '尝试其他标签，或清空筛选以查看全部收藏'
                  : '在图片详情页点击收藏按钮来添加收藏',
            )
          : GalleryGrid(
              itemCount: filteredPosts.length,
              aspectRatioOf: (index) => _tileAspectRatio(filteredPosts[index]),
              itemBuilder: (context, index) {
                final post = filteredPosts[index];
                final previewUrl = post['preview_file_url'] as String?;
                final highResUrl =
                    (post['file_url'] ?? post['large_file_url']) as String?;
                final postId = post['id'] as int;

                return PostThumbnailTile(
                  previewUrl: previewUrl,
                  highResUrl: highResUrl,
                  heroTag: 'fav_post_$postId',
                  semanticLabel: '收藏作品 #$postId',
                  onTap: () => _navigateToDetail(matchingPosts, postId),
                  onLongPress: _isMutating
                      ? null
                      : () => _showFavoritePostOptions(matchingPosts, post),
                  overlay: Positioned(
                    top: 0,
                    right: 0,
                    child: IconButton(
                      tooltip: '取消收藏作品 #$postId',
                      onPressed: _isMutating ? null : () => _removePost(postId),
                      style: IconButton.styleFrom(
                        minimumSize: const Size.square(48),
                        visualDensity: VisualDensity.standard,
                        tapTargetSize: MaterialTapTargetSize.padded,
                        backgroundColor: Colors.transparent,
                      ),
                      icon: Container(
                        width: 28,
                        height: 28,
                        decoration: const BoxDecoration(
                          color: AppTheme.mediaScrim,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.favorite,
                          size: 16,
                          color: AppTheme.favorite,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }

  Widget _buildTagsTab() {
    final rows = _groupedFavoriteTags();
    final hasTags = _favoriteTags.isNotEmpty;
    final hiddenPreviewIds = {
      for (final tag in _getFilteredTags())
        for (final post in _tagPreviewPosts[tag] ?? <Post>[])
          if (_rules.hides(postTagsForBlocking(post))) post.id,
    };

    return _buildCollectionLayout(
      hiddenCount: hiddenPreviewIds.length,
      header: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                _buildTagCategoryChip(null, '全部'),
                for (final category in AppTheme.tagCategoryOrder)
                  _buildTagCategoryChip(
                    category,
                    AppTheme.categoryDisplayName(category),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              controller: _tagFilterController,
              decoration: InputDecoration(
                labelText: '筛选收藏标签',
                hintText: '筛选标签...',
                prefixIcon: const Icon(Icons.filter_list),
                suffixIcon:
                    _tagFilterText.isNotEmpty || _selectedTagCategory != null
                    ? IconButton(
                        tooltip: '清空标签筛选',
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          setState(() => _selectedTagCategory = null);
                          _tagFilterController.clear();
                          FocusScope.of(context).unfocus();
                        },
                      )
                    : null,
              ),
            ),
          ),
        ],
      ),
      content: rows.isEmpty
          ? _buildEmptyState(
              icon: hasTags ? Icons.filter_alt_off_outlined : Icons.label_off,
              title: hasTags ? '没有匹配的收藏标签' : '还没有收藏的标签',
              subtitle: hasTags ? '尝试其他标签或分类，或清空筛选查看全部标签' : '在作品详情页长按标签即可添加收藏',
            )
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              itemCount: rows.length,
              itemBuilder: (context, index) {
                final row = rows[index];
                if (row is String && !_favoriteTags.contains(row)) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
                    child: Text(
                      row,
                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        color: Theme.of(context).colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  );
                }
                final tag = row as String;
                final category = _categoryForTag(tag);
                final palette = AppTheme.categoryPalette(context, category);
                final rawPreviewPosts = _tagPreviewPosts[tag] ?? <Post>[];
                final previewPosts = rawPreviewPosts
                    .where((post) => !_rules.hides(postTagsForBlocking(post)))
                    .toList();
                final isLoadingPreview = _tagPreviewLoading.contains(tag);

                return Card(
                  margin: const EdgeInsets.only(bottom: 12),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => _searchTag(tag),
                    onLongPress: () => _showTagOptions(tag),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: palette.background,
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color: palette.border,
                                    width: 0.8,
                                  ),
                                ),
                                child: Text(
                                  palette.displayName,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: palette.foreground,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _displayLabelForTag(tag),
                                  style: const TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w500,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              IconButton(
                                icon: const Icon(Icons.search, size: 20),
                                visualDensity: VisualDensity.standard,
                                constraints: const BoxConstraints(
                                  minWidth: 48,
                                  minHeight: 48,
                                ),
                                onPressed: () => _searchTag(tag),
                                tooltip: '搜索此标签',
                              ),
                              IconButton(
                                icon: Icon(
                                  Icons.delete_outline,
                                  size: 20,
                                  color: Theme.of(context).colorScheme.error,
                                ),
                                visualDensity: VisualDensity.standard,
                                constraints: const BoxConstraints(
                                  minWidth: 48,
                                  minHeight: 48,
                                ),
                                onPressed: _isMutating
                                    ? null
                                    : () => _removeTag(tag),
                                tooltip: '取消收藏标签',
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            height: 120,
                            child: isLoadingPreview
                                ? Center(
                                    child: Text(
                                      '正在加载预览...',
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.copyWith(
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.onSurfaceVariant,
                                          ),
                                    ),
                                  )
                                : previewPosts.isEmpty
                                ? Center(
                                    child: Text(
                                      rawPreviewPosts.isNotEmpty
                                          ? '预览已被屏蔽'
                                          : '暂无预览',
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.copyWith(
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.onSurfaceVariant,
                                          ),
                                    ),
                                  )
                                : ListView.separated(
                                    scrollDirection: Axis.horizontal,
                                    itemCount: previewPosts.length,
                                    separatorBuilder: (context, index) =>
                                        const SizedBox(width: 8),
                                    itemBuilder: (context, idx) {
                                      final post = previewPosts[idx];
                                      final previewUrl = post.previewFileUrl;
                                      final highResUrl =
                                          post.fileUrl ?? post.largeFileUrl;
                                      return PostThumbnailTile(
                                        previewUrl: previewUrl,
                                        highResUrl: highResUrl,
                                        heroTag: 'tag_${tag}_${post.id}',
                                        semanticLabel: '作品 #${post.id}',
                                        width: 120,
                                        height: 120,
                                        borderRadius: BorderRadius.circular(8),
                                        onTap: () => _navigateToDetailFromPosts(
                                          rawPreviewPosts,
                                          post.id,
                                        ),
                                        errorIconSize: 40,
                                      );
                                    },
                                  ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }

  Widget _buildHistoryTab() {
    final matchingHistory = _filterPosts(_browsingHistory, _histFilterChips);
    final filteredHistory = _visiblePosts(matchingHistory);
    final hiddenCount = matchingHistory.length - filteredHistory.length;
    final hasHistory = _browsingHistory.isNotEmpty;

    return _buildCollectionLayout(
      hiddenCount: hiddenCount,
      header: _buildSmartFilterInput(
        tapRegionGroup: _histTapRegionGroup,
        controller: _histFilterController,
        focusNode: _histFilterFocusNode,
        chips: _histFilterChips,
        labelText: '筛选浏览历史',
        hintText: '输入标签筛选历史...',
        clearTooltip: '清空历史筛选',
        onClear: () {
          setState(() => _histFilterChips.clear());
          _histFilterController.clear();
          _histFilterFocusNode.unfocus();
        },
        onAdd: _addHistFilterChip,
        onRemove: _removeHistFilterChip,
        suggestions: _histSuggestions,
        showSuggestions: _showHistSuggestions,
        onDismissSuggestions: () =>
            setState(() => _showHistSuggestions = false),
        trailing: TextButton.icon(
          onPressed: hasHistory && !_isMutating
              ? _confirmAndClearHistory
              : null,
          icon: const Icon(Icons.delete_outline, size: 20),
          label: const Text('清空浏览历史'),
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
        ),
      ),
      content: filteredHistory.isEmpty
          ? _buildEmptyState(
              icon: hasHistory ? Icons.filter_alt_off_outlined : Icons.history,
              title: hiddenCount > 0
                  ? '浏览记录已被屏蔽'
                  : hasHistory
                  ? '没有匹配的浏览记录'
                  : '还没有浏览历史',
              subtitle: hiddenCount > 0
                  ? '原始历史仍保留。可临时显示作品或管理屏蔽规则。'
                  : hasHistory
                  ? '尝试其他标签，或清空筛选以查看全部记录'
                  : '浏览图片后会自动记录',
            )
          : GalleryGrid(
              itemCount: filteredHistory.length,
              aspectRatioOf: (index) =>
                  _tileAspectRatio(filteredHistory[index]),
              itemBuilder: (context, index) {
                final post = filteredHistory[index];
                final previewUrl = post['preview_file_url'] as String?;
                final highResUrl =
                    (post['file_url'] ?? post['large_file_url']) as String?;
                final postId = post['id'] as int;

                return PostThumbnailTile(
                  previewUrl: previewUrl,
                  highResUrl: highResUrl,
                  heroTag: 'hist_post_$postId',
                  semanticLabel: '浏览记录作品 #$postId',
                  onTap: () => _navigateToDetail(matchingHistory, postId),
                );
              },
            ),
    );
  }

  Widget _buildCollectionLayout({
    required int hiddenCount,
    required Widget header,
    required Widget content,
  }) {
    return LayoutBuilder(
      builder: (context, constraints) => Column(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: constraints.maxHeight * 0.45,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TagBlocklistStatus(
                    hiddenCount: hiddenCount,
                    blocklist: _rules,
                  ),
                  header,
                ],
              ),
            ),
          ),
          Expanded(child: content),
        ],
      ),
    );
  }

  Widget _buildSmartFilterInput({
    required Object tapRegionGroup,
    required TextEditingController controller,
    required FocusNode focusNode,
    required List<String> chips,
    required String labelText,
    required String hintText,
    required String clearTooltip,
    required VoidCallback onClear,
    required ValueChanged<String> onAdd,
    required ValueChanged<int> onRemove,
    required List<String> suggestions,
    required bool showSuggestions,
    required VoidCallback onDismissSuggestions,
    Widget? trailing,
  }) {
    final suggestionOverlay = showSuggestions && suggestions.isNotEmpty
        ? DecoratedBox(
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: Theme.of(context).colorScheme.outlineVariant,
              ),
            ),
            child: ListView.builder(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemCount: suggestions.length,
              itemBuilder: (context, index) {
                final tag = suggestions[index];
                final label = _displayLabelForTag(tag);
                return ListTile(
                  dense: true,
                  title: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: label != tag
                      ? Text(tag, maxLines: 1, overflow: TextOverflow.ellipsis)
                      : null,
                  onTap: () {
                    onAdd(tag);
                    onDismissSuggestions();
                    controller.clear();
                    focusNode.unfocus();
                  },
                );
              },
            ),
          )
        : null;

    return TextFieldTapRegion(
      groupId: tapRegionGroup,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FloatingSuggestionsField(
              tapRegionGroupId: tapRegionGroup,
              maxPanelHeight: 200,
              suggestions: suggestionOverlay,
              field: TextField(
                controller: controller,
                focusNode: focusNode,
                groupId: tapRegionGroup,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  labelText: labelText,
                  hintText: hintText,
                  prefixIcon: const Icon(Icons.filter_list, size: 20),
                  suffixIcon: controller.text.isNotEmpty || chips.isNotEmpty
                      ? IconButton(
                          tooltip: clearTooltip,
                          onPressed: onClear,
                          icon: const Icon(Icons.clear),
                        )
                      : null,
                ),
                onSubmitted: (value) {
                  if (value.trim().isNotEmpty) {
                    onAdd(value.trim());
                    onDismissSuggestions();
                    focusNode.unfocus();
                  }
                },
              ),
            ),
            if (chips.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: LayoutBuilder(
                  builder: (context, constraints) => Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: List.generate(chips.length, (index) {
                      final tag = chips[index];
                      final label = _displayLabelForTag(tag);
                      final palette = AppTheme.categoryPalette(
                        context,
                        _categoryForTag(tag),
                      );
                      return InputChip(
                        backgroundColor: palette.background,
                        side: BorderSide(color: palette.border, width: 0.8),
                        label: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: (constraints.maxWidth - 104).clamp(
                              0.0,
                              double.infinity,
                            ),
                          ),
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: palette.foreground),
                          ),
                        ),
                        tooltip: label,
                        onPressed: () => _showFilterTag(tag),
                        onDeleted: () => onRemove(index),
                        deleteIconColor: palette.foreground,
                        deleteButtonTooltipMessage: '移除此筛选标签',
                      );
                    }),
                  ),
                ),
              ),
            if (trailing != null)
              Align(alignment: Alignment.centerRight, child: trailing),
          ],
        ),
      ),
    );
  }

  Future<void> _showFilterTag(String tag) {
    final localized = _displayLabelForTag(tag);
    return showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('筛选标签'),
        scrollable: true,
        content: SelectableText(localized == tag ? tag : '$localized\n\n$tag'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState({
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    return GalleryEmptyState(icon: icon, title: title, subtitle: subtitle);
  }

  Future<void> _showTagOptions(String tag) async {
    final localized = _displayLabelForTag(tag);
    final hasDistinct =
        normalizeCompletionKey(localized.trim()) !=
        normalizeCompletionKey(tag.trim());
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.8,
      ),
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(
                localized,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              if (hasDistinct) ...[
                const SizedBox(height: 2),
                SelectableText(
                  tag,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: 12),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.search),
                title: const Text('搜索此标签'),
                onTap: () {
                  Navigator.pop(context, 'search');
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.copy),
                title: const Text('复制原始标签'),
                subtitle: hasDistinct ? Text(tag) : null,
                onTap: () {
                  Navigator.pop(context, 'copy');
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  Icons.delete_outline,
                  color: Theme.of(context).colorScheme.error,
                ),
                title: Text(
                  '取消收藏',
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
                onTap: () {
                  Navigator.pop(context, 'remove');
                },
              ),
            ],
          ),
        ),
      ),
    );

    if (!mounted || action == null) return;
    switch (action) {
      case 'search':
        _searchTag(tag);
      case 'copy':
        _copyTag(tag);
      case 'remove':
        await _removeTag(tag);
    }
  }
}
