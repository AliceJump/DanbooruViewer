import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import 'app_theme.dart';
import 'booru_site.dart';
import 'completion_normalization.dart';
import 'completion_service.dart';
import 'favorites_manager.dart';
import 'full_screen_image_page.dart';
import 'main.dart' show SearchChip;
import 'media_utils.dart';
import 'media_video_session.dart';
import 'network/app_network_service.dart';
import 'post.dart';
import 'post_filter.dart';
import 'tag_blocklist.dart';
import 'tag_blocklist_page.dart';
import 'tag_display_preferences.dart';
import 'ugoira_utils.dart';
import 'video_controls.dart';

Future<void> _undoPostTagBlock(
  ScaffoldMessengerState messenger,
  TagBlocklist store,
  Set<String> added, {
  required bool wasEnabled,
  required bool wasTemporarilyShowing,
}) async {
  try {
    if (added.isNotEmpty) await store.removeTags(added);
    if (!wasEnabled) await store.setEnabled(false);
    if (wasTemporarilyShowing) store.setTemporarilyShow(true);
  } catch (_) {
    if (messenger.mounted) {
      messenger.showSnackBar(
        const SnackBar(content: Text('撤销未能保存，请在标签屏蔽设置中重试。')),
      );
    }
  }
}

class PostDetailPage extends StatefulWidget {
  final List<Post> posts;
  final int initialIndex;
  final Map<String, String> completionDisplayByValue;
  final Map<String, int> completionCategoryByValue;
  final CompletionService? completionService;
  final Future<bool> Function(int)? isFavoriteLookup;
  final VideoPlayerController Function(Uri)? videoControllerFactory;
  final TagBlocklist? blocklist;
  final FavoritesManager? favoritesManager;
  final BooruSite site;
  final List<String> activeSearchTags;

  const PostDetailPage({
    super.key,
    required this.posts,
    required this.initialIndex,
    required this.completionDisplayByValue,
    this.completionCategoryByValue = const {},
    this.completionService,
    this.isFavoriteLookup,
    this.videoControllerFactory,
    this.blocklist,
    this.favoritesManager,
    this.site = BooruSite.danbooru,
    this.activeSearchTags = const [],
  });

  @override
  State<PostDetailPage> createState() => _PostDetailPageState();
}

Future<Object?> openPostDetailPage({
  required BuildContext context,
  required List<Post> posts,
  required int initialIndex,
  required Map<String, String> completionDisplayByValue,
  Map<String, int> completionCategoryByValue = const {},
  CompletionService? completionService,
  TagBlocklist? blocklist,
  BooruSite site = BooruSite.danbooru,
  List<String> activeSearchTags = const [],
}) {
  final store = blocklist ?? TagBlocklistScope.of(context);
  if (initialIndex >= 0 && initialIndex < posts.length) {
    final post = posts[initialIndex];
    if (store.loaded && !store.hides(postTagsForBlocking(post))) {
      warmPostImages(
        previewUrl: post.previewFileUrl,
        highResUrl: post.fileUrl ?? post.largeFileUrl,
      );
    }
  }

  return Navigator.push(
    context,
    MaterialPageRoute(
      builder: (context) => PostDetailPage(
        posts: posts,
        initialIndex: initialIndex,
        completionDisplayByValue: completionDisplayByValue,
        completionCategoryByValue: completionCategoryByValue,
        completionService: completionService,
        blocklist: store,
        site: site,
        activeSearchTags: activeSearchTags,
      ),
    ),
  );
}

class _PostDetailPageState extends State<PostDetailPage>
    with WidgetsBindingObserver {
  late PageController _pageController;
  late int _currentIndex;
  GlobalKey _pagerKey = GlobalKey();
  bool? _lastIsLandscape;
  bool _hoveringMedia = false;
  bool _pagerArrowsFocused = false;
  final Map<int, String> _commentaryByPostId = {};
  final Map<int, Future<String?>> _commentaryRequests = {};
  final _commentaryCancel = NetworkCancelToken();
  late final MediaVideoSession _video;
  bool _openingFullScreen = false;
  TagBlocklist? _blocklist;
  List<Post> _posts = const [];
  int? _selectedPostId;
  int _pagerGeneration = 0;
  bool _historyWarningShown = false;
  bool _blockingTag = false;
  final Map<String, CompletionTagInfo> _completionMetadata = {};
  final Set<String> _requestedMetadata = {};

  FavoritesManager get _favoritesManager =>
      widget.favoritesManager ?? FavoritesManager.forSite(widget.site);
  Post? get _currentPost => _posts.elementAtOrNull(_currentIndex);
  bool _isFavorite = false;
  bool _favoriteWritePending = false;

  /// Counts favorites the user just added, so only those celebrate; a saved
  /// state that merely finished loading does not.
  int _favoriteBursts = 0;

  /// How far the info sheet has scrolled under the floating top bar (0–1).
  final ValueNotifier<double> _barReveal = ValueNotifier(0);

  static const double _sheetOverlap = 28;

  // Top-bar buttons float over artwork of any color.
  static final ButtonStyle _glassButton = IconButton.styleFrom(
    backgroundColor: const Color(0x66000000),
    foregroundColor: Colors.white,
    disabledBackgroundColor: const Color(0x33000000),
    disabledForegroundColor: Colors.white54,
  );
  int _favoriteRequestGeneration = 0;

  @override
  void initState() {
    super.initState();
    _currentIndex = 0;
    final initial =
        widget.initialIndex >= 0 && widget.initialIndex < widget.posts.length
        ? widget.posts[widget.initialIndex]
        : widget.posts.firstOrNull;
    _selectedPostId = initial?.id;
    _pageController = PageController();
    _video = MediaVideoSession(controllerFactory: widget.videoControllerFactory)
      ..addListener(_mediaChanged);
    WidgetsBinding.instance.addObserver(this);
    AppNetworkService.instance.addListener(_networkChanged);
  }

  @override
  void didUpdateWidget(PostDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.blocklist != widget.blocklist) {
      _bindBlocklist(widget.blocklist ?? TagBlocklistScope.of(context));
    } else if (!identical(oldWidget.posts, widget.posts)) {
      _applyBlocklist();
    }
  }

  void _bindBlocklist(TagBlocklist store) {
    if (identical(store, _blocklist)) return;
    _blocklist?.removeListener(_applyBlocklist);
    _blocklist = store;
    store.addListener(_applyBlocklist);
    _applyBlocklist();
    unawaited(store.initialize());
  }

  void _applyBlocklist() {
    if (!mounted || _blocklist == null) return;
    final previous = _currentPost;
    final filtered = filterPostList(
      widget.posts,
      _blocklist!,
      selectedPostId: _selectedPostId,
      initialIndex: widget.initialIndex,
    );
    final next = filtered.posts.elementAtOrNull(filtered.index);
    final changed = previous?.id != next?.id;
    final sourceChanged =
        previous?.fileUrl != next?.fileUrl ||
        previous?.largeFileUrl != next?.largeFileUrl ||
        previous?.previewFileUrl != next?.previewFileUrl;
    final pagesChanged = !listEquals(
      _posts.map((post) => post.id).toList(),
      filtered.posts.map((post) => post.id).toList(),
    );
    if (changed || sourceChanged) {
      _video.pause();
      unawaited(_video.setSource(null));
    }
    if (changed) _favoriteRequestGeneration++;
    setState(() {
      _posts = filtered.posts;
      _currentIndex = filtered.index;
      _selectedPostId = next?.id ?? _selectedPostId;
      if (changed) _isFavorite = false;
      if (pagesChanged) {
        _pagerGeneration++;
        _pagerKey = GlobalKey();
        _pageController.dispose();
        _pageController = PageController(initialPage: _currentIndex);
      }
    });
    if (changed && next != null) _loadCurrentPost();
    if (!changed && sourceChanged && next != null) {
      unawaited(_loadMediaForIndex(_currentIndex));
    }
  }

  void _loadCurrentPost() {
    if (_currentPost == null) return;
    unawaited(_loadMediaForIndex(_currentIndex));
    unawaited(_checkFavoriteStatus());
    unawaited(_recordCurrentPostHistory());
    unawaited(_loadTagMetadata(_currentIndex));
  }

  void _showMessage(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || messenger?.mounted != true) return;
      messenger!.showSnackBar(SnackBar(content: Text(message)));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _mediaChanged() {
    if (mounted) setState(() {});
  }

  void _networkChanged() {
    if (mounted) _loadMediaForIndex(_currentIndex);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _video.pause();
  }

  Future<void> _loadTagMetadata(int index) async {
    final service = widget.completionService;
    if (service == null || index < 0 || index >= _posts.length) return;
    final post = _posts[index];
    final tags = <String>{
      for (final text in [
        post.tagString,
        post.tagStringGeneral,
        post.tagStringArtist,
        post.tagStringCharacter,
        post.tagStringCopyright,
        post.tagStringMeta,
      ])
        if (text != null)
          ...text
              .split(RegExp(r'\s+'))
              .where((tag) => tag.isNotEmpty)
              .map(normalizeCompletionKey),
    }.where((tag) => !_requestedMetadata.contains(tag)).toList();
    if (tags.isEmpty) return;
    _requestedMetadata.addAll(tags);
    try {
      final metadata = await service.lookup(tags);
      if (!mounted) return;
      setState(() => _completionMetadata.addAll(metadata));
    } catch (e) {
      _requestedMetadata.removeAll(tags);
      debugPrint('Failed to load post tag labels: $e');
    }
  }

  int? _categoryForTag(String tag) {
    final key = normalizeCompletionKey(tag);
    final metadataCategory =
        _completionMetadata[key]?.category ??
        widget.completionCategoryByValue[key];
    if (metadataCategory != null) return metadataCategory;
    final post = _currentPost;
    if (post == null) return null;
    final groups = <int, String?>{
      0: post.tagStringGeneral,
      1: post.tagStringArtist,
      3: post.tagStringCopyright,
      4: post.tagStringCharacter,
      5: post.tagStringMeta,
    };
    for (final group in groups.entries) {
      if (group.value
              ?.split(RegExp(r'\s+'))
              .any((value) => normalizeCompletionKey(value) == key) ??
          false) {
        return group.key;
      }
    }
    return null;
  }

  ({
    String? artist,
    String? copyright,
    String? character,
    String? general,
    String? meta,
  })
  _resolvedTagSections(Post post) {
    final hasExplicitCategories = [
      post.tagStringArtist,
      post.tagStringCopyright,
      post.tagStringCharacter,
      post.tagStringGeneral,
      post.tagStringMeta,
    ].any((value) => value != null && value.trim().isNotEmpty);
    if (hasExplicitCategories || post.tagString.trim().isEmpty) {
      return (
        artist: post.tagStringArtist,
        copyright: post.tagStringCopyright,
        character: post.tagStringCharacter,
        general: post.tagStringGeneral,
        meta: post.tagStringMeta,
      );
    }
    final artist = <String>[];
    final copyright = <String>[];
    final character = <String>[];
    final general = <String>[];
    final meta = <String>[];
    for (final tag in post.tagString.trim().split(RegExp(r'\s+'))) {
      if (tag.isEmpty) continue;
      switch (_categoryForTag(tag)) {
        case 1:
          artist.add(tag);
        case 3:
          copyright.add(tag);
        case 4:
          character.add(tag);
        case 5 || 6:
          meta.add(tag);
        default:
          general.add(tag);
      }
    }
    String? joinOrNull(List<String> items) =>
        items.isEmpty ? null : items.join(' ');
    return (
      artist: joinOrNull(artist),
      copyright: joinOrNull(copyright),
      character: joinOrNull(character),
      general: joinOrNull(general),
      meta: joinOrNull(meta),
    );
  }

  Future<void> _checkFavoriteStatus() async {
    final currentPost = _currentPost;
    if (currentPost == null) return;
    final requestGeneration = ++_favoriteRequestGeneration;
    try {
      final isFav =
          await (widget.isFavoriteLookup?.call(currentPost.id) ??
              _favoritesManager.isFavorite(currentPost.id));
      if (mounted && requestGeneration == _favoriteRequestGeneration) {
        setState(() => _isFavorite = isFav);
      }
    } catch (_) {
      if (requestGeneration == _favoriteRequestGeneration) {
        _showMessage('收藏状态无法读取，原始数据已保留。');
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AppNetworkService.instance.removeListener(_networkChanged);
    _video.removeListener(_mediaChanged);
    _video.dispose();
    _commentaryCancel.cancel();
    _blocklist?.removeListener(_applyBlocklist);
    _pageController.dispose();
    _barReveal.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false) _video.pause();
    _bindBlocklist(widget.blocklist ?? TagBlocklistScope.of(context));
  }

  Future<void> _loadMediaForIndex(int index) async {
    if (_openingFullScreen || index < 0 || index >= _posts.length) return;
    final post = _posts[index];
    unawaited(_prefetchCommentary(post));
    final source = post.fileUrl ?? post.largeFileUrl;
    await _video.setSource(
      source != null &&
              isVideoUrl(source) &&
              (supportsInlineVideo || widget.videoControllerFactory != null)
          ? source
          : null,
      revision: AppNetworkService.instance.revision,
    );
  }

  Future<void> _openFullScreen(int postId) async {
    if (!mounted ||
        _openingFullScreen ||
        !_posts.any((post) => post.id == postId)) {
      return;
    }
    _openingFullScreen = true;
    _video.pause();
    await _video.setSource(null);
    if (!mounted) return;
    final visibleIndex = _posts.indexWhere((post) => post.id == postId);
    if (visibleIndex < 0) {
      _openingFullScreen = false;
      unawaited(_loadMediaForIndex(_currentIndex));
      return;
    }
    final post = _posts[visibleIndex];
    final resultPostId = await Navigator.push<int>(
      context,
      MaterialPageRoute(
        builder: (context) => FullScreenImagePage(
          previewUrl: post.previewFileUrl ?? '',
          highResUrl: post.fileUrl ?? post.largeFileUrl,
          heroTag: 'post_${post.id}',
          posts: widget.posts,
          initialIndex: widget.posts.indexWhere(
            (candidate) => candidate.id == post.id,
          ),
          blocklist: _blocklist,
          videoControllerFactory: widget.videoControllerFactory,
        ),
      ),
    );
    if (!mounted) return;
    _openingFullScreen = false;
    final resultIndex = _posts.indexWhere((post) => post.id == resultPostId);
    if (resultIndex >= 0 && resultIndex != _currentIndex) {
      if (_pageController.hasClients) {
        _pageController.jumpToPage(resultIndex);
      } else {
        _pagerGeneration++;
        _pagerKey = GlobalKey();
        _pageController.dispose();
        _pageController = PageController(initialPage: resultIndex);
        _onPageChanged(resultIndex);
      }
    } else {
      unawaited(_loadMediaForIndex(_currentIndex));
    }
  }

  void _movePage(int delta) {
    if (!_pageController.hasClients) return;
    final next = _currentIndex + delta;
    if (next < 0 || next >= _posts.length) return;
    _pageController.animateToPage(
      next,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
    );
  }

  void _onPageChanged(int index) {
    if (index < 0 || index >= _posts.length || index == _currentIndex) return;
    _video.pause();
    setState(() {
      _currentIndex = index;
      _selectedPostId = _posts[index].id;
      _isFavorite = false;
    });
    _loadCurrentPost();
  }

  Future<void> _recordCurrentPostHistory() async {
    final post = _currentPost;
    if (post == null) return;
    try {
      await _favoritesManager.addBrowsingHistory(post.toJson());
      _historyWarningShown = false;
    } catch (_) {
      if (!_historyWarningShown) {
        _historyWarningShown = true;
        _showMessage('浏览历史未能保存，本次浏览仍可继续。');
      }
    }
  }

  Future<void> _toggleFavorite(int postId) async {
    final currentPost = _currentPost;
    if (!mounted ||
        _favoriteWritePending ||
        currentPost == null ||
        currentPost.id != postId) {
      return;
    }
    setState(() => _favoriteWritePending = true);
    final requestGeneration = ++_favoriteRequestGeneration;
    try {
      final newState = await _favoritesManager.toggleFavorite(
        currentPost.toJson(),
      );
      if (mounted && requestGeneration == _favoriteRequestGeneration) {
        setState(() {
          _isFavorite = newState;
          if (newState) _favoriteBursts++;
        });
        _showMessage(newState ? '已添加到收藏' : '已取消收藏');
      }
    } catch (error) {
      _showMessage(
        error is LegacyFavoritesRecoveryException
            ? error.toString()
            : '收藏未能保存，原有收藏保持不变，请重试。',
      );
    } finally {
      if (mounted) setState(() => _favoriteWritePending = false);
    }
  }

  Future<void> _toggleFavoriteTag(String tag) async {
    final category = _categoryForTag(tag);
    try {
      final newState = await _favoritesManager.toggleFavoriteTag(
        tag,
        category: category,
      );
      _showMessage(newState ? '已收藏标签: $tag' : '已取消收藏标签: $tag');
    } catch (_) {
      _showMessage('标签收藏未能保存，原有收藏保持不变，请重试。');
    }
  }

  Future<void> _blockTag(String tag) async {
    final store = _blocklist;
    if (store == null || _blockingTag) return;
    final canonical = TagBlocklist.canonicalTag(tag);
    final messenger = ScaffoldMessenger.of(context);
    final wasEnabled = store.enabled;
    final wasTemporarilyShowing = store.temporarilyShow;
    setState(() => _blockingTag = true);
    try {
      final added = await store.addTags([canonical], enableFiltering: true);
      if (!messenger.mounted) return;
      messenger.removeCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Text('已屏蔽标签：$canonical'),
          action: added.isEmpty && wasEnabled && !wasTemporarilyShowing
              ? null
              : SnackBarAction(
                  label: '撤销',
                  onPressed: () => unawaited(
                    _undoPostTagBlock(
                      messenger,
                      store,
                      added,
                      wasEnabled: wasEnabled,
                      wasTemporarilyShowing: wasTemporarilyShowing,
                    ),
                  ),
                ),
        ),
      );
    } catch (error) {
      if (messenger.mounted) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              error is FormatException
                  ? error.message
                  : '屏蔽标签未能保存，原有规则保持不变，请重试。',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _blockingTag = false);
    }
  }

  Widget _buildEmptyState() {
    final store = _blocklist;
    final loading = store == null || !store.loaded;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.maybePop(context),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(title: const Text('作品详情')),
          body: SafeArea(
            child: Center(
              child: loading
                  ? const CircularProgressIndicator(semanticsLabel: '正在读取屏蔽规则')
                  : SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.filter_alt_outlined, size: 40),
                          const SizedBox(height: 12),
                          Text(
                            widget.posts.isEmpty ? '此列表没有作品' : '此列表中的作品都已被标签屏蔽',
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 8),
                          TagBlocklistStatus(
                            hiddenCount: widget.posts.length,
                            blocklist: store,
                          ),
                        ],
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _copyText(String value, String message) async {
    try {
      await Clipboard.setData(ClipboardData(text: value));
      _showMessage(message);
    } catch (_) {
      _showMessage('无法写入剪贴板，请稍后重试。');
    }
  }

  Future<void> _copyTag(String tag) => _copyText(tag, '已复制标签: $tag');

  Future<void> _copyLink(String url, String label) =>
      _copyText(url, '已复制$label');

  Future<void> _sharePost(Post post) async {
    if (!mounted || !_posts.any((visible) => visible.id == post.id)) return;
    _video.pause();
    final intro = await _postIntro(post).timeout(
      const Duration(milliseconds: 1200),
      onTimeout: () => _fallbackPostIntro(post),
    );
    if (!mounted || !_posts.any((visible) => visible.id == post.id)) return;
    final postUrl = _postUrl(post);
    final text = intro == null || intro.isEmpty
        ? postUrl
        : '$postUrl\n\n$intro';
    try {
      final box = context.findRenderObject() as RenderBox?;
      await Share.share(
        text,
        subject: '${widget.site.displayName} Post #${post.id}',
        sharePositionOrigin: box == null
            ? null
            : box.localToGlobal(Offset.zero) & box.size,
      );
    } catch (_) {
      if (!mounted || !_posts.any((visible) => visible.id == post.id)) return;
      try {
        await Clipboard.setData(ClipboardData(text: text));
        _showMessage('系统分享不可用，已复制作品链接和简介。');
      } catch (_) {
        _showMessage('系统分享和剪贴板暂时不可用，请稍后重试。');
      }
    }
  }

  Future<String?> _postIntro(Post post) {
    if (!widget.site.supportsArtistCommentary) {
      return Future.value(_fallbackPostIntro(post));
    }
    final cached = _commentaryByPostId[post.id];
    if (cached != null) return Future.value(cached.isEmpty ? null : cached);
    final pending = _commentaryRequests[post.id];
    if (pending != null) return pending;
    late Future<String?> request;
    request =
        (() async {
          try {
            final persisted = await _favoritesManager.getCachedCommentary(
              post.id,
            );
            if (persisted != null) {
              _commentaryByPostId[post.id] = persisted;
              return persisted.isEmpty ? null : persisted;
            }
            final commentary = await _fetchArtistCommentary(post.id);
            if (commentary != null) {
              _commentaryByPostId[post.id] = commentary;
              await _favoritesManager.setCachedCommentary(post.id, commentary);
            }
            return commentary ?? _fallbackPostIntro(post);
          } on Object {
            return _fallbackPostIntro(post);
          } finally {
            while (_commentaryByPostId.length > 80) {
              _commentaryByPostId.remove(_commentaryByPostId.keys.first);
            }
          }
        })().whenComplete(() {
          if (identical(_commentaryRequests[post.id], request)) {
            _commentaryRequests.remove(post.id);
          }
        });
    _commentaryRequests[post.id] = request;
    return request;
  }

  Future<void> _prefetchCommentary(Post post) async {
    if (!widget.site.supportsArtistCommentary ||
        _commentaryByPostId.containsKey(post.id) ||
        _commentaryRequests.length >= 2) {
      return;
    }
    await _postIntro(post);
  }

  Future<String?> _fetchArtistCommentary(int postId) async {
    try {
      final uri = Uri.https('danbooru.donmai.us', '/artist_commentaries.json', {
        'search[post_id]': '$postId',
        'limit': '1',
      });
      final response = await AppNetworkService.instance.get(
        uri,
        cancelToken: _commentaryCancel,
        timeout: const Duration(seconds: 3),
        retry: false,
      );
      if (response.statusCode != 200) return null;

      final payload = json.decode(response.body);
      if (payload is! List || payload.isEmpty || payload.first is! Map) {
        return null;
      }

      final commentary = Map<String, dynamic>.from(payload.first as Map);
      final title = _firstNonEmpty([
        commentary['translated_title'],
        commentary['original_title'],
      ]);
      final description = _firstNonEmpty([
        commentary['translated_description'],
        commentary['original_description'],
      ]);

      return [title, description]
          .whereType<String>()
          .map(_normalizeShareText)
          .where((value) => value.isNotEmpty)
          .join('\n');
    } catch (e) {
      debugPrint('Failed to load artist commentary for post $postId: $e');
      return null;
    }
  }

  String? _firstNonEmpty(List<dynamic> values) {
    for (final value in values) {
      final text = value?.toString().trim();
      if (text != null && text.isNotEmpty) return text;
    }
    return null;
  }

  String _normalizeShareText(String text) {
    return text.replaceAll(RegExp(r'<[^>]*>'), '').trim();
  }

  String? _fallbackPostIntro(Post post) {
    final sections = _resolvedTagSections(post);
    final lines = [
      if (sections.artist?.trim().isNotEmpty == true) '作者: ${sections.artist}',
      if (sections.copyright?.trim().isNotEmpty == true)
        '版权: ${sections.copyright}',
      if (sections.character?.trim().isNotEmpty == true)
        '角色: ${sections.character}',
      if (post.rating.trim().isNotEmpty) 'Rating: ${post.rating}',
    ];
    if (lines.isEmpty) return null;
    return lines.join('\n');
  }

  String _displayLabelForTag(String tag, TagDisplayMode mode) {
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

  Widget _buildTagSection(
    int sectionCategory,
    String? tags,
    BuildContext context,
    TagDisplayMode displayMode,
  ) {
    if (tags == null || tags.trim().isEmpty) {
      return const SizedBox.shrink();
    }

    final tagList = tags.trim().split(RegExp(r'\s+'));
    final headerPalette = AppTheme.categoryPalette(context, sectionCategory);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: headerPalette.foreground,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                headerPalette.displayName,
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: headerPalette.foreground,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: tagList.map((tag) {
              final category = _categoryForTag(tag) ?? sectionCategory;
              final palette = AppTheme.categoryPalette(context, category);
              final displayLabel = _displayLabelForTag(tag, displayMode);
              return ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: (MediaQuery.sizeOf(context).width - 32).clamp(
                    80,
                    360,
                  ),
                ),
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.contextMenu): () =>
                        _showTagMenu(context, tag, category: category),
                    const SingleActivator(
                      LogicalKeyboardKey.f10,
                      shift: true,
                    ): () =>
                        _showTagMenu(context, tag, category: category),
                  },
                  child: GestureDetector(
                    onLongPress: () =>
                        _showTagMenu(context, tag, category: category),
                    onSecondaryTap: () =>
                        _showTagMenu(context, tag, category: category),
                    child: Tooltip(
                      triggerMode: TooltipTriggerMode.manual,
                      message: displayLabel == tag
                          ? '$tag（长按更多操作）'
                          : '$displayLabel · $tag（长按更多操作）',
                      child: InputChip(
                        key: ValueKey('post_tag_chip_$tag'),
                        backgroundColor: palette.background,
                        side: BorderSide(color: palette.border, width: 0.8),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 4,
                        ),
                        label: Text(
                          displayLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.foreground,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        onPressed: () => Navigator.pop(
                          context,
                          SearchChip(
                            label: _displayLabelForTag(
                              tag,
                              TagDisplayMode.zhThenJa,
                            ),
                            queryValue: tag,
                            category: category,
                            append: false,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  void _showTagMenu(BuildContext context, String tag, {int? category}) {
    _video.pause();
    final resolvedCategory = category ?? _categoryForTag(tag);
    final palette = AppTheme.categoryPalette(context, resolvedCategory);
    final displayMode = TagDisplayScope.readOf(context).mode;
    final localizedLabel = _displayLabelForTag(
      tag,
      displayMode == TagDisplayMode.bilingual
          ? TagDisplayMode.zhThenJa
          : displayMode,
    );
    final hasDistinctLocalized =
        normalizeCompletionKey(localizedLabel.trim()) !=
        normalizeCompletionKey(tag.trim());
    final key = normalizeCompletionKey(tag);
    final postCount = _completionMetadata[key]?.postCount;
    final countText = postCount != null
        ? formatCompletionPostCount(postCount)
        : null;

    final normalizedActive = widget.activeSearchTags
        .expand((item) => item.trim().split(RegExp(r'\s+')))
        .map(normalizeCompletionKey)
        .where((item) => item.isNotEmpty)
        .toSet();
    final alreadyInSearch = normalizedActive.contains(key);
    final exceedsDanbooruLimit =
        widget.site == BooruSite.danbooru &&
        !alreadyInSearch &&
        normalizedActive.length >= 2;
    final canAppendSearch = !alreadyInSearch && !exceedsDanbooruLimit;

    final isFavFuture = _favoritesManager
        .isTagFavorite(tag)
        .catchError((_) => false);

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (menuContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(menuContext).height * 0.85,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: palette.background,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: palette.border, width: 0.8),
                      ),
                      child: Text(
                        palette.displayName,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: palette.foreground,
                        ),
                      ),
                    ),
                    if (countText != null) ...[
                      const SizedBox(width: 8),
                      Text(
                        countText,
                        style: Theme.of(menuContext).textTheme.bodySmall,
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                SelectableText(
                  hasDistinctLocalized ? localizedLabel : tag,
                  style: Theme.of(menuContext).textTheme.titleMedium,
                ),
                if (hasDistinctLocalized) ...[
                  const SizedBox(height: 2),
                  SelectableText(
                    tag,
                    style: Theme.of(menuContext).textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: 12),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.search),
                  title: const Text('单独搜索此标签'),
                  subtitle: const Text('开启新搜索，替换当前已选标签'),
                  onTap: () {
                    final navigator = Navigator.of(menuContext);
                    navigator.pop();
                    navigator.pop(
                      SearchChip(
                        label: localizedLabel,
                        queryValue: tag,
                        category: resolvedCategory,
                        append: false,
                      ),
                    );
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.playlist_add),
                  title: const Text('加入当前搜索'),
                  subtitle: Text(
                    alreadyInSearch
                        ? '已在当前搜索条件中'
                        : exceedsDanbooruLimit
                        ? 'Danbooru 匿名搜索最多同时组合 2 个标签'
                        : '保留现有搜索标签并叠加筛选',
                  ),
                  enabled: canAppendSearch,
                  onTap: !canAppendSearch
                      ? null
                      : () {
                          final navigator = Navigator.of(menuContext);
                          navigator.pop();
                          navigator.pop(
                            SearchChip(
                              label: localizedLabel,
                              queryValue: tag,
                              category: resolvedCategory,
                              append: true,
                            ),
                          );
                        },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.copy),
                  title: const Text('复制标签'),
                  subtitle: hasDistinctLocalized ? Text(tag) : null,
                  trailing: hasDistinctLocalized
                      ? TextButton(
                          onPressed: () {
                            Navigator.pop(menuContext);
                            _copyText(localizedLabel, '已复制译名: $localizedLabel');
                          },
                          child: const Text('复制译名'),
                        )
                      : null,
                  onTap: () {
                    Navigator.pop(menuContext);
                    _copyTag(tag);
                  },
                ),
                FutureBuilder<bool>(
                  future: isFavFuture,
                  builder: (context, snapshot) {
                    final isFav = snapshot.data == true;
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        isFav ? Icons.favorite : Icons.favorite_border,
                      ),
                      title: Text(isFav ? '取消收藏标签' : '收藏标签'),
                      onTap: () {
                        Navigator.pop(menuContext);
                        _toggleFavoriteTag(tag);
                      },
                    );
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.block),
                  title: const Text('屏蔽此标签'),
                  enabled: !_blockingTag,
                  onTap: () {
                    Navigator.pop(menuContext);
                    _blockTag(tag);
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _launchUrl(String? urlString) async {
    final normalizedUrl = _normalizeUrl(urlString);
    if (normalizedUrl == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('无法打开链接: $urlString')));
      return;
    }

    try {
      final launched = await launchUrl(
        normalizedUrl,
        mode: LaunchMode.externalApplication,
      );
      if (launched) return;

      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('无法打开链接: $urlString')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('打开链接失败: $e')));
    }
  }

  Uri? _normalizeUrl(String? urlString) {
    final value = urlString?.trim();
    if (value == null || value.isEmpty) return null;

    final uri = Uri.tryParse(value);
    if (uri == null) return null;
    return remoteMediaUri(uri.hasScheme ? value : 'https://$value');
  }

  String _postUrl(Post post) => widget.site.postWebUrl(post.id);

  String? _sourceUrl(Post post) {
    final source = post.source?.trim();
    if (source == null || source.isEmpty) return null;
    return _normalizeUrl(_normalizePixivSource(source))?.toString();
  }

  String _normalizePixivSource(String source) {
    final pixivIdPatterns = [
      RegExp(r'pixiv[./].*?[?&]illust_id=(\d+)', caseSensitive: false),
      RegExp(r'pixiv[./].*?/artworks/(\d+)', caseSensitive: false),
      RegExp(r'pixiv[./].*?/i/(\d+)', caseSensitive: false),
      RegExp(r'pixiv[./].*?/img-original/.*/(\d+)_p\d+', caseSensitive: false),
      RegExp(r'pximg\.net/.*/(\d+)_p\d+', caseSensitive: false),
    ];

    for (final pattern in pixivIdPatterns) {
      final match = pattern.firstMatch(source);
      if (match != null) {
        return 'https://www.pixiv.net/artworks/${match.group(1)}';
      }
    }
    return source;
  }

  Widget _buildLinkButtons(Post post) {
    final sourceUrl = _sourceUrl(post);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.icon(
            onPressed: () => _launchUrl(_postUrl(post)),
            onLongPress: () => _copyLink(_postUrl(post), '站内原链接'),
            icon: const Icon(Icons.open_in_new),
            label: const Text('站内原链接'),
          ),
          if (sourceUrl != null)
            OutlinedButton.icon(
              onPressed: () => _launchUrl(sourceUrl),
              onLongPress: () => _copyLink(sourceUrl, '源链接'),
              icon: const Icon(Icons.link),
              label: Text(
                _isPixivSource(sourceUrl) ? 'Pixiv 源链接' : 'Source 源链接',
              ),
            ),
        ],
      ),
    );
  }

  bool _isPixivSource(String source) {
    return source.toLowerCase().contains('pixiv.net');
  }

  double _portraitMediaHeight(Post post, Size screenSize) {
    final imageWidth = post.imageWidth;
    final imageHeight = post.imageHeight;
    if (imageWidth == null || imageHeight == null || imageWidth <= 0) {
      return screenSize.height * 0.5;
    }

    final naturalHeight = screenSize.width * imageHeight / imageWidth;
    return naturalHeight.clamp(
      screenSize.height * 0.30,
      screenSize.height * 0.68,
    );
  }

  /// The media over its ambient backdrop. [topInset] keeps artwork clear of
  /// the status bar; [sheetOverlap] reserves the band the info sheet's
  /// rounded edge is drawn over.
  Widget _buildMediaStage(
    double height, {
    required double topInset,
    double sheetOverlap = 0,
  }) {
    return Stack(
      children: [
        Positioned.fill(
          child: _AmbientBackdrop(previewUrl: _currentPost?.previewFileUrl),
        ),
        Padding(
          padding: EdgeInsets.only(top: topInset, bottom: sheetOverlap),
          child: _buildMediaPager(height),
        ),
        if (sheetOverlap > 0)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: sheetOverlap,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(AppRadius.sheet),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildMediaPager(double height) {
    final generation = _pagerGeneration;
    final showArrows = _hoveringMedia || _pagerArrowsFocused;
    return MouseRegion(
      onEnter: (_) => setState(() => _hoveringMedia = true),
      onExit: (_) => setState(() => _hoveringMedia = false),
      child: SizedBox(
        height: height,
        child: Stack(
          children: [
            PageView.builder(
              key: _pagerKey,
              controller: _pageController,
              itemCount: _posts.length,
              onPageChanged: (index) {
                if (generation == _pagerGeneration) _onPageChanged(index);
              },
              itemBuilder: (context, index) {
                final post = _posts[index];
                final original = post.fileUrl ?? post.largeFileUrl;
                final video = original != null && isVideoUrl(original);
                final source = video || isUgoiraUrl(original)
                    ? original
                    : post.largeFileUrl ?? original ?? post.previewFileUrl;
                final controller = index == _currentIndex
                    ? _video.controller
                    : null;
                final inlineVideo =
                    supportsInlineVideo ||
                    widget.videoControllerFactory != null;
                Widget media;
                if (video && controller != null) {
                  media = Center(
                    child: DanbooruVideoPlayer(
                      controller: controller,
                      compact: true,
                      onOpenFullScreen: () => _openFullScreen(post.id),
                    ),
                  );
                } else if (video && inlineVideo && _video.error == null) {
                  media = const Center(child: CircularProgressIndicator());
                } else if (video) {
                  media = Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (inlineVideo && _video.error == null)
                            const CircularProgressIndicator()
                          else ...[
                            Text(
                              inlineVideo
                                  ? '视频加载失败。${formatMediaLoadError(_video.error!)}'
                                  : '当前平台使用外部播放器播放视频。',
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              alignment: WrapAlignment.center,
                              children: [
                                if (inlineVideo)
                                  TextButton(
                                    onPressed: () {
                                      if (_currentPost?.id == post.id) {
                                        _loadMediaForIndex(_currentIndex);
                                      }
                                    },
                                    child: const Text('重试'),
                                  ),
                                OutlinedButton.icon(
                                  onPressed: () => _openPostExternally(post.id),
                                  icon: const Icon(Icons.open_in_new),
                                  label: const Text('外部播放'),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                } else if (source == null) {
                  media = const Center(
                    child: Icon(
                      Icons.image_not_supported_outlined,
                      semanticLabel: '作品没有可显示的媒体',
                    ),
                  );
                } else {
                  media = Hero(
                    tag: 'post_${post.id}',
                    child: CachedMediaImage(
                      imageUrl: source,
                      previewUrl: post.previewFileUrl,
                      fit: BoxFit.contain,
                      errorBuilder: (context, error, stack) => Center(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                formatMediaLoadError(error),
                                textAlign: TextAlign.center,
                              ),
                              TextButton(
                                onPressed: () => _openFullScreen(post.id),
                                child: const Text('打开并重试'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }
                if (source != null) {
                  media = TimedMediaHoldGesture(
                    media: original ?? source,
                    canInteract: () => mounted && _currentPost?.id == post.id,
                    child: media,
                  );
                }
                if (video) return media;
                return GestureDetector(
                  onTap: source == null ? null : () => _openFullScreen(post.id),
                  child: media,
                );
              },
            ),
            if (_posts.length > 1) ...[
              Positioned(
                left: 8,
                top: 0,
                bottom: 0,
                child: Center(
                  child: Focus(
                    onFocusChange: (focused) =>
                        setState(() => _pagerArrowsFocused = focused),
                    child: IgnorePointer(
                      ignoring: !showArrows,
                      child: AnimatedOpacity(
                        opacity: showArrows ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 140),
                        child: IconButton.filledTonal(
                          tooltip: '上一张 (←)',
                          onPressed: _currentIndex == 0
                              ? null
                              : () => _movePage(-1),
                          icon: const Icon(Icons.chevron_left),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                right: 8,
                top: 0,
                bottom: 0,
                child: Center(
                  child: Focus(
                    onFocusChange: (focused) =>
                        setState(() => _pagerArrowsFocused = focused),
                    child: IgnorePointer(
                      ignoring: !showArrows,
                      child: AnimatedOpacity(
                        opacity: showArrows ? 1.0 : 0.0,
                        duration: const Duration(milliseconds: 140),
                        child: IconButton.filledTonal(
                          tooltip: '下一张 (→)',
                          onPressed: _currentIndex + 1 >= _posts.length
                              ? null
                              : () => _movePage(1),
                          icon: const Icon(Icons.chevron_right),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Size, rating and file type, for whichever of them the record carries.
  List<({IconData icon, String label})> _postFacts(Post post) {
    final facts = <({IconData icon, String label})>[];
    final width = post.imageWidth;
    final height = post.imageHeight;
    if (width != null && height != null && width > 0 && height > 0) {
      facts.add((icon: Icons.aspect_ratio, label: '$width × $height'));
    }
    final ratingCode = post.rating.trim().toLowerCase();
    for (final rating in widget.site.ratingDefinitions) {
      if (rating.code == ratingCode) {
        facts.add((icon: Icons.shield_outlined, label: rating.label));
        break;
      }
    }
    final source = post.fileUrl ?? post.largeFileUrl;
    if (source != null) {
      final badge = postMediaBadge(source);
      final path = Uri.tryParse(source)?.path ?? source;
      final dot = path.lastIndexOf('.');
      final extension = dot < 0 || path.length - dot > 6
          ? null
          : path.substring(dot + 1).toUpperCase();
      if (badge != null) {
        facts.add((
          icon: badge.icon,
          label: extension == null || badge.label == extension
              ? badge.label
              : '${badge.label} · $extension',
        ));
      } else if (extension != null && extension.isNotEmpty) {
        facts.add((icon: Icons.image_outlined, label: extension));
      }
    }
    return facts;
  }

  List<Widget> _buildInfoItems(Post post, TagDisplayMode displayMode) {
    final sections = _resolvedTagSections(post);
    final facts = _postFacts(post);
    return [
      TagBlocklistStatus(
        hiddenCount: widget.posts.length - _posts.length,
        blocklist: _blocklist,
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.site.displayName.toUpperCase(),
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              'Post #${post.id}',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
          ],
        ),
      ),
      if (facts.isNotEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Wrap(
            spacing: AppSpacing.sm,
            runSpacing: 6,
            children: [
              for (final fact in facts)
                _PostFactPill(icon: fact.icon, label: fact.label),
            ],
          ),
        ),
      _buildLinkButtons(post),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        child: Text(
          '单击标签搜索 · 长按更多',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ),
      _buildTagSection(1, sections.artist, context, displayMode),
      _buildTagSection(3, sections.copyright, context, displayMode),
      _buildTagSection(4, sections.character, context, displayMode),
      _buildTagSection(0, sections.general, context, displayMode),
      _buildTagSection(5, sections.meta, context, displayMode),
    ];
  }

  void _savePost(int postId) {
    if (!mounted) return;
    final post = _posts.where((post) => post.id == postId).firstOrNull;
    final source = post?.fileUrl ?? post?.largeFileUrl;
    if (source == null) return;
    _video.pause();
    saveMediaToGallery(context, source);
  }

  void _openPostExternally(int postId) {
    if (!mounted) return;
    final post = _posts.where((post) => post.id == postId).firstOrNull;
    final source = post?.fileUrl ?? post?.largeFileUrl;
    if (source == null) return;
    _video.pause();
    openMediaExternally(
      context,
      source,
      canInteract: () => mounted && _posts.any((post) => post.id == postId),
    );
  }

  @override
  Widget build(BuildContext context) {
    final currentPostForTags = _currentPost;
    if (currentPostForTags == null) return _buildEmptyState();
    final orientation = MediaQuery.orientationOf(context);
    final screenSize = MediaQuery.sizeOf(context);
    final isLandscape = orientation == Orientation.landscape;
    if (_lastIsLandscape != null && _lastIsLandscape != isLandscape) {
      _pageController.dispose();
      _pageController = PageController(initialPage: _currentIndex);
    }
    _lastIsLandscape = isLandscape;
    final displayPrefs = TagDisplayScope.of(context);

    return AnimatedBuilder(
      animation: displayPrefs,
      builder: (context, _) {
        final displayMode = displayPrefs.mode;
        final infoItems = _buildInfoItems(currentPostForTags, displayMode);
        final scheme = Theme.of(context).colorScheme;
        final topInset = MediaQuery.viewPaddingOf(context).top;
        final canPop = ModalRoute.of(context)?.impliesAppBarDismissal ?? false;
        final canSave =
            currentPostForTags.fileUrl != null ||
            currentPostForTags.largeFileUrl != null;
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                _movePage(-1),
            const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                _movePage(1),
            const SingleActivator(LogicalKeyboardKey.escape): () =>
                Navigator.maybePop(context),
          },
          child: Focus(
            autofocus: true,
            child: Scaffold(
              body: Stack(
                children: [
                  SafeArea(
                    top: false,
                    child: isLandscape
                        ? Row(
                            children: [
                              Expanded(
                                flex: 3,
                                child: _buildMediaStage(
                                  screenSize.height,
                                  topInset: topInset,
                                ),
                              ),
                              Expanded(
                                flex: 2,
                                child: ListView(
                                  padding: EdgeInsets.only(
                                    top: topInset + kToolbarHeight,
                                    bottom: 24,
                                  ),
                                  children: infoItems,
                                ),
                              ),
                            ],
                          )
                        : NotificationListener<ScrollUpdateNotification>(
                            onNotification: (notification) {
                              if (notification.depth == 0 &&
                                  notification.metrics.axis == Axis.vertical) {
                                _barReveal.value =
                                    (notification.metrics.pixels / 96).clamp(
                                      0.0,
                                      1.0,
                                    );
                              }
                              return false;
                            },
                            child: CustomScrollView(
                              slivers: [
                                _SliverRevealInset(
                                  extent: topInset + kToolbarHeight,
                                ),
                                SliverToBoxAdapter(
                                  child: _buildMediaStage(
                                    _portraitMediaHeight(
                                      currentPostForTags,
                                      screenSize,
                                    ),
                                    topInset: topInset,
                                    sheetOverlap: _sheetOverlap,
                                  ),
                                ),
                                SliverPadding(
                                  padding: const EdgeInsets.only(bottom: 28),
                                  sliver: SliverList.list(children: infoItems),
                                ),
                              ],
                            ),
                          ),
                  ),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: ValueListenableBuilder<double>(
                      valueListenable: _barReveal,
                      builder: (context, value, _) {
                        final reveal = isLandscape ? 0.0 : value;
                        final lightIcons =
                            (!isLandscape && reveal < 0.5) ||
                            Theme.of(context).brightness == Brightness.dark;
                        return AnnotatedRegion<SystemUiOverlayStyle>(
                          value: lightIcons
                              ? SystemUiOverlayStyle.light
                              : SystemUiOverlayStyle.dark,
                          child: Stack(
                            children: [
                              // Keeps the status bar legible over any artwork.
                              if (!isLandscape)
                                Positioned.fill(
                                  child: IgnorePointer(
                                    child: Opacity(
                                      opacity: 1 - reveal,
                                      child: const DecoratedBox(
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            begin: Alignment.topCenter,
                                            end: Alignment.bottomCenter,
                                            colors: [
                                              Color(0x59000000),
                                              Color(0x00000000),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              // Taps fall through to the media until the bar
                              // is solid and hides what is beneath it.
                              Positioned.fill(
                                child: IgnorePointer(
                                  ignoring: reveal < 1,
                                  child: ColoredBox(
                                    color: scheme.surface.withValues(
                                      alpha: reveal,
                                    ),
                                  ),
                                ),
                              ),
                              SafeArea(
                                bottom: false,
                                child: SizedBox(
                                  height: kToolbarHeight,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 4,
                                    ),
                                    child: Row(
                                      children: [
                                        if (canPop)
                                          BackButton(style: _glassButton),
                                        const Spacer(),
                                        if (screenSize.width >= 360)
                                          IconButton(
                                            style: _glassButton,
                                            icon: const Icon(
                                              Icons.download_outlined,
                                            ),
                                            tooltip: '保存原图或视频',
                                            onPressed: canSave
                                                ? () => _savePost(
                                                    currentPostForTags.id,
                                                  )
                                                : null,
                                          ),
                                        IconButton(
                                          style: _glassButton,
                                          icon: _FavoriteHeart(
                                            active: _isFavorite,
                                            burst: _favoriteBursts,
                                          ),
                                          onPressed: _favoriteWritePending
                                              ? null
                                              : () => _toggleFavorite(
                                                  currentPostForTags.id,
                                                ),
                                          tooltip: _isFavorite ? '取消收藏' : '收藏',
                                        ),
                                        if (screenSize.width >= 360)
                                          IconButton(
                                            style: _glassButton,
                                            icon: const Icon(Icons.share),
                                            onPressed: () =>
                                                _sharePost(currentPostForTags),
                                            tooltip: '分享',
                                          ),
                                        if (screenSize.width < 360)
                                          PopupMenuButton<String>(
                                            style: _glassButton,
                                            tooltip: '更多操作',
                                            onSelected: (action) {
                                              if (action == 'save') {
                                                _savePost(
                                                  currentPostForTags.id,
                                                );
                                              }
                                              if (action == 'share') {
                                                _sharePost(currentPostForTags);
                                              }
                                            },
                                            itemBuilder: (context) => [
                                              PopupMenuItem(
                                                value: 'save',
                                                enabled: canSave,
                                                child: const Text('保存原图或视频'),
                                              ),
                                              const PopupMenuItem(
                                                value: 'share',
                                                child: Text('分享'),
                                              ),
                                            ],
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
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
    );
  }
}

class _PostFactPill extends StatelessWidget {
  const _PostFactPill({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 3, 8, 3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(
              child: Icon(
                icon,
                size: 14,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Fills the area behind the media with a blurred, dimmed copy of the
/// artwork so each post colors its own page.
class _AmbientBackdrop extends StatelessWidget {
  const _AmbientBackdrop({required this.previewUrl});

  final String? previewUrl;

  @override
  Widget build(BuildContext context) {
    final url = previewUrl;
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return IgnorePointer(
      child: ExcludeSemantics(
        child: RepaintBoundary(
          child: Stack(
            fit: StackFit.expand,
            children: [
              ColoredBox(color: scheme.surfaceContainer),
              AnimatedSwitcher(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : AppMotion.expressive,
                child: url == null || isVideoUrl(url)
                    ? const SizedBox.expand()
                    : SizedBox.expand(
                        key: ValueKey(url),
                        child: ClipRect(
                          child: ImageFiltered(
                            imageFilter: ui.ImageFilter.blur(
                              sigmaX: 32,
                              sigmaY: 32,
                              tileMode: TileMode.clamp,
                            ),
                            child: Transform.scale(
                              scale: 1.3,
                              child: CachedMediaImage(
                                imageUrl: url,
                                fit: BoxFit.cover,
                                maxDecodeDimension: 96,
                                placeholder: const SizedBox.expand(),
                                fadeIn: true,
                                errorBuilder: (context, error, stackTrace) =>
                                    const SizedBox.expand(),
                              ),
                            ),
                          ),
                        ),
                      ),
              ),
              ColoredBox(
                color: scheme.surface.withValues(alpha: dark ? 0.45 : 0.3),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The favorite icon; becoming a favorite bounces it and throws a ring of
/// brand-colored sparks.
class _FavoriteHeart extends StatefulWidget {
  const _FavoriteHeart({required this.active, required this.burst});

  final bool active;
  final int burst;

  @override
  State<_FavoriteHeart> createState() => _FavoriteHeartState();
}

class _FavoriteHeartState extends State<_FavoriteHeart>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 560),
  );
  late final Animation<double> _scale = TweenSequence<double>([
    TweenSequenceItem(
      tween: Tween(
        begin: 1.0,
        end: 0.7,
      ).chain(CurveTween(curve: Curves.easeOut)),
      weight: 18,
    ),
    TweenSequenceItem(
      tween: Tween(
        begin: 0.7,
        end: 1.0,
      ).chain(CurveTween(curve: Curves.elasticOut)),
      weight: 82,
    ),
  ]).animate(_controller);

  @override
  void didUpdateWidget(_FavoriteHeart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.burst != oldWidget.burst &&
        !MediaQuery.disableAnimationsOf(context)) {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final icon = Icon(
      widget.active ? Icons.favorite : Icons.favorite_border,
      color: widget.active ? AppTheme.favorite : null,
    );
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) => CustomPaint(
        painter: _controller.isAnimating
            ? _SparkPainter(_controller.value)
            : null,
        child: Transform.scale(scale: _scale.value, child: child),
      ),
      child: icon,
    );
  }
}

class _SparkPainter extends CustomPainter {
  const _SparkPainter(this.progress);

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final travel = Curves.easeOutCubic.transform(progress);
    final fade = (1 - progress).clamp(0.0, 1.0);
    final radius = size.shortestSide * (0.55 + 0.75 * travel);
    for (var index = 0; index < 8; index++) {
      final angle = index * math.pi / 4 + math.pi / 8;
      final color = AppTheme.brandColors[index % AppTheme.brandColors.length];
      canvas.drawCircle(
        center + Offset(math.cos(angle), math.sin(angle)) * radius,
        2.4 * fade + 0.4,
        Paint()..color = color.withValues(alpha: fade),
      );
    }
  }

  @override
  bool shouldRepaint(_SparkPainter oldDelegate) =>
      oldDelegate.progress != progress;
}

/// Occupies no space, but tells the viewport that [extent] at its leading
/// edge is covered by the floating top bar. Revealing a focused or requested
/// widget then stops below the bar instead of underneath it.
class _SliverRevealInset extends LeafRenderObjectWidget {
  const _SliverRevealInset({required this.extent});

  final double extent;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSliverRevealInset(extent);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSliverRevealInset renderObject,
  ) {
    renderObject.extent = extent;
  }
}

class _RenderSliverRevealInset extends RenderSliver {
  _RenderSliverRevealInset(this._extent);

  double _extent;

  set extent(double value) {
    if (value == _extent) return;
    _extent = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    geometry = SliverGeometry(maxScrollObstructionExtent: _extent);
  }
}
