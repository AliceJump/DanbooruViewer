import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:photo_view/photo_view.dart';
import 'package:video_player/video_player.dart';

import 'app_theme.dart';
import 'media_image_frame.dart';
import 'media_utils.dart';
import 'media_video_session.dart';
import 'network/app_cache_manager.dart';
import 'network/app_network_service.dart';
import 'post.dart';
import 'post_filter.dart';
import 'tag_blocklist.dart';
import 'tag_blocklist_page.dart';
import 'video_controls.dart';

/// When [posts] is provided, the route returns the selected post ID, not a page
/// index. Filtering may change indexes while this route is open.
class FullScreenImagePage extends StatefulWidget {
  final String previewUrl;
  final String? highResUrl;
  final String heroTag;
  final List<Post>? posts;
  final int initialIndex;
  final TagBlocklist? blocklist;
  final VideoPlayerController Function(Uri)? videoControllerFactory;
  final MediaImageProviderLoader? imageProviderLoader;

  const FullScreenImagePage({
    super.key,
    required this.previewUrl,
    this.highResUrl,
    required this.heroTag,
    this.posts,
    this.initialIndex = 0,
    this.blocklist,
    this.videoControllerFactory,
    this.imageProviderLoader,
  });

  @override
  State<FullScreenImagePage> createState() => _FullScreenImagePageState();
}

class _FullScreenImagePageState extends State<FullScreenImagePage>
    with WidgetsBindingObserver {
  late int _index;
  late PageController _pageController;
  int _pagerGeneration = 0;
  late final MediaVideoSession _video;
  TagBlocklist? _blocklist;
  List<Post> _posts = const [];
  int? _selectedPostId;
  bool _hasLoaded = false;
  ImageProvider? _imageProvider;
  ImageProvider? _previewProvider;
  MediaImageFrame? _originalFrame;
  MediaImageFrame? _previewFrame;
  final _pendingImageFrames = <MediaImageFrame>{};
  String? _loadedSource;
  String? _loadedPreview;
  Object? _imageError;
  bool _loading = true;
  int _generation = 0;
  bool _isZoomed = false;
  bool _chromeVisible = true;
  final FocusNode _pageFocusNode = FocusNode(debugLabel: 'full screen media');

  Post? get _post => _posts.elementAtOrNull(_index);
  String? get _preview =>
      _post?.previewFileUrl ??
      (widget.posts == null && widget.previewUrl.isNotEmpty
          ? widget.previewUrl
          : null);
  String? get _source => widget.posts == null
      ? widget.highResUrl ?? _preview
      : _post?.fileUrl ?? _post?.largeFileUrl ?? _preview;
  bool get _isVideo => _source != null && isVideoUrl(_source!);
  int get _count => widget.posts == null ? 1 : _posts.length;
  bool get _emptyPostList => widget.posts != null && _posts.isEmpty;
  bool get _inlineVideo =>
      supportsInlineVideo || widget.videoControllerFactory != null;
  String get _heroTag => _post == null ? widget.heroTag : 'post_${_post!.id}';

  @override
  void initState() {
    super.initState();
    _index = 0;
    _pageController = PageController();
    final raw = widget.posts;
    final initial = raw == null
        ? null
        : widget.initialIndex >= 0 && widget.initialIndex < raw.length
        ? raw[widget.initialIndex]
        : raw.firstOrNull;
    _selectedPostId = initial?.id;
    _video = MediaVideoSession(
      controllerFactory: widget.videoControllerFactory,
    );
    WidgetsBinding.instance.addObserver(this);
    _video.addListener(_mediaChanged);
    AppNetworkService.instance.addListener(_reload);
    if (widget.posts == null) _load();
  }

  @override
  void didUpdateWidget(FullScreenImagePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.blocklist != widget.blocklist) {
      _bindBlocklist(widget.blocklist ?? TagBlocklistScope.of(context));
    } else if (!identical(oldWidget.posts, widget.posts)) {
      _applyBlocklist();
    } else if (widget.posts == null &&
        (widget.previewUrl != oldWidget.previewUrl ||
            widget.highResUrl != oldWidget.highResUrl)) {
      _load();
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
    final store = _blocklist;
    final raw = widget.posts;
    if (!mounted || store == null || raw == null) return;
    final previous = _post;
    final filtered = filterPostList(
      raw,
      store,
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
      _invalidateImages();
    }
    setState(() {
      _posts = filtered.posts;
      _index = filtered.index;
      _selectedPostId = next?.id ?? _selectedPostId;
      if (changed) _isZoomed = false;
      if (pagesChanged) {
        _pagerGeneration++;
        _pageController.dispose();
        _pageController = PageController(initialPage: _index);
      }
    });
    if (store.loaded && (changed || sourceChanged || !_hasLoaded)) _load();
  }

  void _mediaChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false) _video.pause();
    if (widget.posts != null) {
      _bindBlocklist(widget.blocklist ?? TagBlocklistScope.of(context));
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _video.pause();
  }

  @override
  void dispose() {
    _invalidateImages();
    WidgetsBinding.instance.removeObserver(this);
    AppNetworkService.instance.removeListener(_reload);
    _blocklist?.removeListener(_applyBlocklist);
    _video.removeListener(_mediaChanged);
    _video.dispose();
    _pageController.dispose();
    _pageFocusNode.dispose();
    super.dispose();
  }

  void _cancelPendingImageFrames() {
    for (final frame in _pendingImageFrames) {
      frame.dispose();
    }
    _pendingImageFrames.clear();
  }

  void _invalidateImages() {
    _generation++;
    _cancelPendingImageFrames();
    _originalFrame?.dispose();
    _previewFrame?.dispose();
    _originalFrame = null;
    _previewFrame = null;
    _imageProvider = null;
    _previewProvider = null;
    _loadedSource = null;
    _loadedPreview = null;
    _imageError = null;
    _loading = false;
  }

  void _reload() {
    if (!mounted) return;
    _load();
  }

  Future<void> _retryImage() async {
    final generation = _generation;
    final source = _source;
    if (source == null) return;
    try {
      if (widget.imageProviderLoader == null) {
        await AppCacheManager.instance.removeFile(source);
      }
      if (mounted && generation == _generation) _load();
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() => _imageError = error);
      }
    }
  }

  void _load() {
    _hasLoaded = true;
    final generation = ++_generation;
    final source = _source;
    final preview = _preview;
    final sameSource = source == _loadedSource && preview == _loadedPreview;
    _loadedSource = source;
    _loadedPreview = preview;
    _cancelPendingImageFrames();
    if (!sameSource) {
      _originalFrame?.dispose();
      _originalFrame = null;
      _previewFrame?.dispose();
      _previewFrame = null;
    }
    setState(() {
      if (!sameSource) {
        _imageProvider = null;
        _previewProvider = null;
      }
      _imageError = null;
      _loading = source != null;
    });
    unawaited(
      _video.setSource(
        _isVideo && _inlineVideo ? source : null,
        revision: AppNetworkService.instance.revision,
      ),
    );
    if (source == null) {
      setState(() => _imageError = const FormatException('作品没有可显示的媒体地址。'));
      return;
    }
    if (preview != null && preview != source && _previewProvider == null) {
      unawaited(_loadImage(preview, generation, isOriginal: false));
    }
    if (!_isVideo) {
      unawaited(_loadImage(source, generation, isOriginal: true));
    }
  }

  Future<void> _loadImage(
    String url,
    int generation, {
    required bool isOriginal,
  }) async {
    MediaImageFrame? frame;
    var adopted = false;
    try {
      final provider =
          await (widget.imageProviderLoader ?? cachedMediaImageProvider)(url);
      if (!mounted || generation != _generation) return;
      frame = MediaImageFrame(provider);
      _pendingImageFrames.add(frame);
      if (!await frame.ready) {
        if (frame.error != null) throw frame.error!;
        return;
      }
      if (!mounted || generation != _generation) return;
      setState(() {
        if (isOriginal) {
          _originalFrame?.dispose();
          _originalFrame = frame;
          _imageProvider = frame!.provider;
          _loading = false;
          _imageError = null;
        } else {
          _previewFrame?.dispose();
          _previewFrame = frame;
          _previewProvider = frame!.provider;
          _imageProvider ??= frame.provider;
        }
        adopted = true;
      });
    } catch (error) {
      if (!mounted || generation != _generation || !isOriginal) return;
      setState(() {
        _loading = false;
        _imageError = error;
      });
    } finally {
      _pendingImageFrames.remove(frame);
      if (!adopted) frame?.dispose();
    }
  }

  void _onSwipePageChanged(int next) {
    if (next < 0 || next >= _count || next == _index) return;
    _video.pause();
    _invalidateImages();
    _index = next;
    _selectedPostId = _post?.id;
    _isZoomed = false;
    _load();
  }

  void _move(int delta) {
    final next = _index + delta;
    if (next < 0 || next >= _count) return;
    _video.pause();
    _invalidateImages();
    _index = next;
    _selectedPostId = _post?.id;
    _isZoomed = false;
    if (_pageController.hasClients) {
      _pageController.jumpToPage(next);
    }
    _load();
  }

  void _toggleChrome() {
    setState(() => _chromeVisible = !_chromeVisible);
    // Hidden chrome is excluded from focus; keep Esc and arrow keys working.
    if (!_chromeVisible) _pageFocusNode.requestFocus();
  }

  void _close() {
    _video.pause();
    Navigator.pop(context, _post?.id);
  }

  bool _canInteract(int? postId, String source) =>
      mounted && !_emptyPostList && _post?.id == postId && _source == source;

  void _saveSource(int? postId, String source) {
    if (!_canInteract(postId, source)) return;
    _video.pause();
    saveMediaToGallery(context, source);
  }

  void _openSourceExternally(int? postId, String source) {
    if (!_canInteract(postId, source)) return;
    _video.pause();
    openMediaExternally(
      context,
      source,
      canInteract: () => _canInteract(postId, source),
    );
  }

  Widget _error(String message, {VoidCallback? retry, bool external = false}) {
    final postId = _post?.id;
    final source = _source;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                if (retry != null)
                  FilledButton(onPressed: retry, child: const Text('重试')),
                if (external && source != null)
                  OutlinedButton.icon(
                    onPressed: () => _openSourceExternally(postId, source),
                    icon: const Icon(Icons.open_in_new),
                    label: const Text('外部播放'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _activeMedia() {
    _originalFrame?.handoff();
    _previewFrame?.handoff();
    if (_isVideo) {
      if (!_inlineVideo) {
        return _error('当前平台使用外部播放器播放视频。媒体会先通过当前网络设置下载。', external: true);
      }
      final controller = _video.controller;
      if (controller != null) {
        return DanbooruVideoPlayer(controller: controller);
      }
      if (_video.error != null) {
        return _error(
          '视频加载失败。${formatMediaLoadError(_video.error!)}',
          retry: _reload,
          external: true,
        );
      }
      return const Center(child: CircularProgressIndicator());
    }
    if (_imageProvider == null) {
      return _imageError == null
          ? const Center(child: CircularProgressIndicator())
          : _error(formatMediaLoadError(_imageError!), retry: _retryImage);
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        _VisibilityAwarePhotoView(
          key: ValueKey('$_index:$_generation'),
          imageProvider: _imageProvider!,
          heroTag: _heroTag,
          onTap: _toggleChrome,
          onZoomChanged: (zoomed) {
            if (mounted && _isZoomed != zoomed) {
              setState(() => _isZoomed = zoomed);
            }
          },
          errorBuilder: (context, error, stack) =>
              _error(formatMediaLoadError(error), retry: _retryImage),
        ),
        if (_loading)
          const Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: LinearProgressIndicator(),
          ),
        if (_imageError != null)
          Positioned(
            left: 12,
            right: 12,
            bottom: 64,
            child: Material(
              color: Colors.black87,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  children: [
                    const Text(
                      '原图加载失败，正在显示预览。',
                      style: TextStyle(color: Colors.white),
                    ),
                    TextButton(
                      onPressed: _retryImage,
                      child: const Text('重试原图'),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildNeighborPlaceholder(Post neighbor) {
    final preview = neighbor.previewFileUrl;
    if (preview == null || preview.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    return Center(
      child: CachedMediaImage(
        imageUrl: preview,
        fit: BoxFit.contain,
        maxDecodeDimension: 1024,
        imageProviderLoader: widget.imageProviderLoader,
      ),
    );
  }

  Widget _buildMediaViewport() {
    final source = _source;
    final postId = _post?.id;
    Widget activePage = source == null
        ? _activeMedia()
        : TimedMediaHoldGesture(
            key: ValueKey((postId, source)),
            media: source,
            canInteract: () => _canInteract(postId, source),
            child: _activeMedia(),
          );

    if (widget.posts == null || _count <= 1) {
      return activePage;
    }

    final generation = _pagerGeneration;
    return PageView.builder(
      key: ValueKey('fullscreen_pager_$_pagerGeneration'),
      controller: _pageController,
      physics: _isZoomed
          ? const NeverScrollableScrollPhysics()
          : const PageScrollPhysics(),
      itemCount: _count,
      onPageChanged: (pageIndex) {
        if (generation == _pagerGeneration) {
          _onSwipePageChanged(pageIndex);
        }
      },
      itemBuilder: (context, pageIndex) {
        if (pageIndex == _index) return activePage;
        return _buildNeighborPlaceholder(_posts[pageIndex]);
      },
    );
  }

  void _manageBlocklist() {
    final store = _blocklist;
    if (store == null) return;
    _video.pause();
    Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => TagBlocklistPage(blocklist: store)),
    );
  }

  Widget _filteredEmptyState() {
    final store = _blocklist;
    if (store == null || !store.loaded) {
      return const Center(
        child: CircularProgressIndicator(semanticsLabel: '正在读取屏蔽规则'),
      );
    }
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.filter_alt_outlined,
              color: Colors.white70,
              size: 40,
            ),
            const SizedBox(height: 12),
            Text(
              widget.posts!.isEmpty ? '此列表没有作品' : '此列表中的作品都已被标签屏蔽',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                if (store.isFiltering && widget.posts!.isNotEmpty)
                  FilledButton(
                    onPressed: () => store.setTemporarilyShow(true),
                    child: const Text('临时显示'),
                  ),
                OutlinedButton(
                  onPressed: _manageBlocklist,
                  child: const Text('管理屏蔽'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final source = _source;
    final postId = _post?.id;
    final showControls = _chromeVisible || _emptyPostList;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _close,
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _move(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _move(1),
      },
      child: Focus(
        focusNode: _pageFocusNode,
        autofocus: true,
        child: PopScope<int>(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) _close();
          },
          child: Scaffold(
            backgroundColor: Colors.black,
            appBar: PreferredSize(
              preferredSize: const Size.fromHeight(kToolbarHeight),
              child: _MediaChrome(
                visible: showControls,
                child: AppBar(
                  backgroundColor: Colors.black54,
                  foregroundColor: AppTheme.onMediaScrim,
                  elevation: 0,
                  leading: IconButton(
                    tooltip: '关闭全屏 (Esc)',
                    onPressed: _close,
                    icon: const Icon(Icons.close),
                  ),
                  title: Text(
                    _post == null ? '查看媒体' : '#${_post!.id}',
                    overflow: TextOverflow.ellipsis,
                  ),
                  actions: [
                    if (widget.posts != null)
                      IconButton(
                        tooltip: '管理标签屏蔽',
                        icon: const Icon(Icons.filter_alt_outlined),
                        onPressed: _manageBlocklist,
                      ),
                    IconButton(
                      tooltip: '保存原图或视频',
                      onPressed: source == null
                          ? null
                          : () => _saveSource(postId, source),
                      icon: const Icon(Icons.download_outlined),
                    ),
                  ],
                ),
              ),
            ),
            body: Stack(
              fit: StackFit.expand,
              children: [
                SafeArea(
                  top: _emptyPostList,
                  bottom: _emptyPostList,
                  child: _emptyPostList
                      ? _filteredEmptyState()
                      : _buildMediaViewport(),
                ),
                if (_count > 1 && !_emptyPostList)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: _isVideo ? 88 : 12,
                    child: SafeArea(
                      top: false,
                      child: _MediaChrome(
                        visible: showControls,
                        child: Center(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: AppTheme.mediaScrim,
                              borderRadius: BorderRadius.circular(24),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    tooltip: '上一张 (←)',
                                    color: AppTheme.onMediaScrim,
                                    visualDensity: VisualDensity.compact,
                                    onPressed: _index == 0
                                        ? null
                                        : () => _move(-1),
                                    icon: const Icon(Icons.chevron_left),
                                  ),
                                  Flexible(
                                    child: Text(
                                      '${_index + 1} / $_count',
                                      style: const TextStyle(
                                        color: AppTheme.onMediaScrim,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: '下一张 (→)',
                                    color: AppTheme.onMediaScrim,
                                    visualDensity: VisualDensity.compact,
                                    onPressed: _index + 1 >= _count
                                        ? null
                                        : () => _move(1),
                                    icon: const Icon(Icons.chevron_right),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Fades media chrome and removes it from pointer, focus and accessibility
/// interaction while hidden.
class _MediaChrome extends StatelessWidget {
  const _MediaChrome({required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ExcludeFocus(
      excluding: !visible,
      child: ExcludeSemantics(
        excluding: !visible,
        child: IgnorePointer(
          ignoring: !visible,
          child: AnimatedOpacity(
            opacity: visible ? 1.0 : 0.0,
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 160),
            child: child,
          ),
        ),
      ),
    );
  }
}

/// PhotoView owns an image listener that does not follow TickerMode. Keep only
/// its view values while hidden so neither that listener nor its controllers
/// survive the hidden child. The image frame itself is retained by the page.
class _VisibilityAwarePhotoView extends StatefulWidget {
  const _VisibilityAwarePhotoView({
    super.key,
    required this.imageProvider,
    required this.heroTag,
    required this.errorBuilder,
    this.onTap,
    this.onZoomChanged,
  });

  final ImageProvider imageProvider;
  final String heroTag;
  final ImageErrorWidgetBuilder errorBuilder;
  final VoidCallback? onTap;
  final ValueChanged<bool>? onZoomChanged;

  @override
  State<_VisibilityAwarePhotoView> createState() =>
      _VisibilityAwarePhotoViewState();
}

class _VisibilityAwarePhotoViewState extends State<_VisibilityAwarePhotoView> {
  PhotoViewController? _controller;
  PhotoViewScaleStateController? _scaleStateController;
  PhotoViewControllerValue? _savedValue;
  PhotoViewScaleState _savedScaleState = PhotoViewScaleState.initial;
  bool _visible = true;
  int _generation = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.of(context);
    if (!_visible) _releaseControllers(preserveView: true);
  }

  @override
  void didUpdateWidget(_VisibilityAwarePhotoView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.imageProvider != oldWidget.imageProvider) {
      _savedValue = null;
      _savedScaleState = PhotoViewScaleState.initial;
      _releaseControllers(preserveView: false);
      _generation++;
    }
  }

  void _releaseControllers({required bool preserveView}) {
    final controller = _controller;
    final scaleStateController = _scaleStateController;
    if (controller == null || scaleStateController == null) return;
    if (preserveView) {
      _savedValue = controller.value;
      _savedScaleState = scaleStateController.scaleState;
    }
    _controller = null;
    _scaleStateController = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      controller.dispose();
      scaleStateController.dispose();
    });
  }

  @override
  void dispose() {
    _controller?.dispose();
    _scaleStateController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.expand();
    _controller ??= PhotoViewController(
      initialPosition: _savedValue?.position ?? Offset.zero,
      initialScale: _savedValue?.scale,
      initialRotation: _savedValue?.rotation ?? 0,
    );
    _scaleStateController ??= PhotoViewScaleStateController()
      ..setInvisibly(_savedScaleState);
    return PhotoView(
      key: ValueKey(_generation),
      imageProvider: widget.imageProvider,
      heroAttributes: PhotoViewHeroAttributes(tag: widget.heroTag),
      controller: _controller,
      scaleStateController: _scaleStateController,
      scaleStateChangedCallback: (state) {
        widget.onZoomChanged?.call(state != PhotoViewScaleState.initial);
      },
      onTapUp: widget.onTap == null ? null : (_, _, _) => widget.onTap!(),
      minScale: PhotoViewComputedScale.contained,
      maxScale: PhotoViewComputedScale.covered * 4,
      loadingBuilder: (context, event) =>
          const Center(child: CircularProgressIndicator()),
      errorBuilder: widget.errorBuilder,
    );
  }
}
