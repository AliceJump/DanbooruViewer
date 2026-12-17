import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import 'DragHelper.dart';
import 'app_theme.dart';
import 'media_image_frame.dart';
import 'media_save_service.dart';
import 'media_types.dart';
import 'network/app_cache_manager.dart';
import 'network/app_network_service.dart';
import 'ugoira_utils.dart';

export 'media_types.dart';

String formatMediaLoadError(Object error) {
  if (error is NetworkException) return networkErrorMessage(error);
  if (error is FormatException) return error.message;
  if (error is TimeoutException) return '媒体加载超时，请重试或检查代理设置。';
  if (error is PlatformException) return '系统无法解码此媒体，可尝试外部播放或保存原文件。';
  return '媒体加载失败，请检查连接或代理设置后重试。';
}

bool get supportsNativeMediaDrag =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

bool get supportsInlineVideo =>
    kIsWeb ||
    const [
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    ].contains(defaultTargetPlatform);

Future<File?> getCachedMediaFile(String? url) async {
  if (url == null || isVideoUrl(url)) return null;
  if (isUgoiraUrl(url)) {
    return getCachedUgoiraGifFile(url);
  }
  return (await AppCacheManager.instance.getFileFromCache(url))?.file;
}

Future<File?> getCachedOrDownloadedMediaFile(String? url) async {
  if (url == null || isVideoUrl(url)) return null;
  if (isUgoiraUrl(url)) {
    return getUgoiraGifFile(url);
  }
  return AppCacheManager.instance.getSingleFile(url);
}

final Set<String> _warmingImages = {};

void warmPostImages({String? previewUrl, String? highResUrl}) {
  final url = previewUrl ?? highResUrl;
  if (url == null ||
      isVideoUrl(url) ||
      isUgoiraUrl(url) ||
      _warmingImages.length >= 4 ||
      !_warmingImages.add(url)) {
    return;
  }
  unawaited(() async {
    try {
      await AppCacheManager.instance.getSingleFile(url);
    } on Object {
      // Prefetch is optional; the visible image owns its retry/error feedback.
    } finally {
      _warmingImages.remove(url);
    }
  }());
}

Future<ImageProvider> cachedMediaImageProvider(String url) async {
  final file = await getCachedOrDownloadedMediaFile(url);
  if (file == null) throw const FormatException('媒体不是可显示的图片。');
  return kIsWeb ? MemoryImage(await file.readAsBytes()) : FileImage(file);
}

int _videoCacheSequence = 0;

@visibleForTesting
VideoPlayerController createMediaVideoController(Uri source) {
  // Detail/full-screen pages own lifecycle pauses and never auto-resume. This
  // does not enable background playback in the UI: it disables the plugin's
  // extra lifecycle observer, which a failed platform create cannot release.
  final options = VideoPlayerOptions(allowBackgroundPlayback: true);
  return source.scheme == 'file'
      ? VideoPlayerController.file(
          File.fromUri(source),
          videoPlayerOptions: options,
        )
      : VideoPlayerController.networkUrl(source, videoPlayerOptions: options);
}

Future<VideoPlayerController> cachedVideoController(
  String url, {
  required NetworkCancelToken cancelToken,
}) async {
  cancelToken.throwIfCancelled();
  if (kIsWeb) return createMediaVideoController(Uri.parse(url));
  return createMediaVideoController(
    (await cacheVideoFile(url, cancelToken: cancelToken)).uri,
  );
}

/// Stream a video through the configured media route, publishing only complete
/// files. The per-session token cancels navigation downloads without cancelling images.
Future<File> cacheVideoFile(
  String url, {
  required NetworkCancelToken cancelToken,
  CacheManager? cacheManager,
  AppNetworkService? networkService,
}) async {
  final cache = cacheManager ?? AppCacheManager.instance;
  final existing = await cache.getFileFromCache(url);
  cancelToken.throwIfCancelled();
  if (existing != null &&
      await existing.file.exists() &&
      await existing.file.length() > 0) {
    return existing.file;
  }
  final extension = Uri.parse(url).path.split('.').last.toLowerCase();
  final fileName =
      'video_${DateTime.now().microsecondsSinceEpoch}_${_videoCacheSequence++}.$extension';
  final destination = await cache.config.fileSystem.createFile(fileName);
  final partial = await cache.config.fileSystem.createFile('$fileName.part');
  RandomAccessFile? output;
  bool published = false;
  try {
    cancelToken.throwIfCancelled();
    output = await partial.open(mode: FileMode.write);
    final response = await (networkService ?? AppNetworkService.instance)
        .stream(
          Uri.parse(url),
          cancelToken: cancelToken,
          channel: NetworkTrafficChannel.media,
        );
    if (response.statusCode != 200) {
      await response.stream.listen(null).cancel();
      throw NetworkException(
        NetworkErrorKind.http,
        httpStatusMessage(response.statusCode),
        statusCode: response.statusCode,
      );
    }
    var received = 0;
    await for (final chunk in response.stream) {
      cancelToken.throwIfCancelled();
      await output.writeFrom(chunk);
      received += chunk.length;
    }
    await output.flush();
    await output.close();
    output = null;
    cancelToken.throwIfCancelled();
    final encoding = response.headers['content-encoding'];
    final expected = encoding == null || encoding == 'identity'
        ? response.contentLength
        : null;
    if (received == 0 || (expected != null && expected != received)) {
      throw const NetworkException(
        NetworkErrorKind.invalidResponse,
        '视频没有下载完整，请重试。',
      );
    }
    await partial.rename(destination.path);
    cancelToken.throwIfCancelled();
    await cache.store.putFile(
      CacheObject(
        url,
        key: url,
        relativePath: fileName,
        validTill: DateTime.now().add(const Duration(days: 30)),
        eTag: response.headers['etag'],
      ),
    );
    published = true;
    cancelToken.throwIfCancelled();
    return destination;
  } finally {
    try {
      await output?.close();
    } on Object {
      /* Preserve the original error. */
    }
    for (final file in [partial, if (!published) destination]) {
      try {
        if (await file.exists()) await file.delete();
      } on FileSystemException {
        /* Best-effort temporary cleanup. */
      }
    }
  }
}

Future<void> openMediaExternally(
  BuildContext context,
  String url, {
  bool Function()? canInteract,
  CacheManager? cacheManager,
}) async {
  if (!context.mounted || canInteract?.call() == false) return;
  Timer? loadingNotice;
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? loadingController;
  try {
    final remote = remoteMediaUri(url);
    if (remote == null) throw const FormatException('媒体地址无效。');
    bool opened;
    if (kIsWeb) {
      if (!context.mounted || canInteract?.call() == false) return;
      opened = await launchUrl(remote, mode: LaunchMode.externalApplication);
    } else {
      loadingNotice = Timer(const Duration(milliseconds: 250), () {
        if (!context.mounted || canInteract?.call() == false) return;
        loadingController = ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(
            content: Text('正在下载媒体以供外部打开…'),
            duration: Duration(seconds: 15),
          ),
        );
      });
      final file = await (cacheManager ?? AppCacheManager.instance)
          .getSingleFile(url);
      loadingNotice.cancel();
      loadingController?.close();
      loadingController = null;
      if (!context.mounted || canInteract?.call() == false) return;
      if (defaultTargetPlatform == TargetPlatform.android) {
        final extension = remote.path.split('.').last.toLowerCase();
        final mimeType = switch (extension) {
          'mp4' || 'm4v' => 'video/mp4',
          'webm' => 'video/webm',
          'mov' => 'video/quicktime',
          'jpg' || 'jpeg' => 'image/jpeg',
          'png' => 'image/png',
          'gif' => 'image/gif',
          'webp' => 'image/webp',
          'avif' => 'image/avif',
          _ => 'application/octet-stream',
        };
        opened =
            await const MethodChannel(
              'com.alicejump.danbooru_viewer/external_media',
            ).invokeMethod<bool>('openFile', {
              'path': file.path,
              'mimeType': mimeType,
            }) ??
            false;
      } else {
        opened = await launchUrl(
          Uri.file(file.path),
          mode: LaunchMode.externalApplication,
        );
      }
    }
    if (!opened) {
      throw const MediaSaveException('没有找到能够打开此文件的外部播放器。');
    }
  } catch (error) {
    loadingNotice?.cancel();
    loadingController?.close();
    if (!context.mounted || canInteract?.call() == false) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(formatMediaSaveError(error))));
  } finally {
    loadingNotice?.cancel();
    loadingController?.close();
  }
}

Widget cachedHighResImageOrPreview({
  required String? highResUrl,
  required String? previewUrl,
  required BoxFit fit,
  double? width,
  double? height,
  ImageLoadingBuilder? loadingBuilder,
  ImageErrorWidgetBuilder? errorBuilder,
  Widget? placeholder,
  bool fadeIn = false,
}) {
  final url = previewUrl ?? highResUrl;
  if (url == null || isVideoUrl(url)) {
    return const Icon(Icons.image_not_supported_outlined);
  }
  return CachedMediaImage(
    imageUrl: url,
    width: width,
    height: height,
    fit: fit,
    errorBuilder: errorBuilder,
    maxDecodeDimension: 1024,
    placeholder: placeholder,
    fadeIn: fadeIn,
  );
}

class CachedMediaImage extends StatefulWidget {
  final String imageUrl;
  final BoxFit fit;
  final double? width;
  final double? height;
  final ImageErrorWidgetBuilder? errorBuilder;
  final int maxDecodeDimension;
  final String? previewUrl;
  final MediaImageProviderLoader? imageProviderLoader;

  /// Shown while the first frame loads; defaults to a small spinner.
  final Widget? placeholder;

  /// Fades the decoded image in over whatever is painted behind it.
  final bool fadeIn;

  const CachedMediaImage({
    super.key,
    required this.imageUrl,
    required this.fit,
    this.width,
    this.height,
    this.errorBuilder,
    this.maxDecodeDimension = 4096,
    this.previewUrl,
    this.imageProviderLoader,
    this.placeholder,
    this.fadeIn = false,
  });

  @override
  State<CachedMediaImage> createState() => _CachedMediaImageState();
}

class _CachedMediaImageState extends State<CachedMediaImage> {
  late Future<ImageProvider> _imageFuture;
  MediaImageFrame? _frame;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _beginLoad();
    AppNetworkService.instance.addListener(_reload);
  }

  void _reload() {
    if (!mounted) return;
    setState(_beginLoad);
  }

  void _retry() {
    if (!mounted) return;
    setState(() => _beginLoad(clearCache: true));
  }

  void _beginLoad({bool clearCache = false}) {
    final generation = ++_generation;
    _frame?.dispose();
    _frame = null;
    _imageFuture = _loadFirstFrame(
      widget.imageUrl,
      widget.maxDecodeDimension,
      widget.imageProviderLoader,
      generation,
      clearCache: clearCache,
    );
  }

  Future<ImageProvider> _loadFirstFrame(
    String url,
    int maxDimension,
    MediaImageProviderLoader? loader,
    int generation, {
    required bool clearCache,
  }) async {
    if (clearCache && loader == null) {
      await AppCacheManager.instance.removeFile(url);
    }
    final provider = ResizeImage(
      await (loader ?? cachedMediaImageProvider)(url),
      width: maxDimension,
      height: maxDimension,
      policy: ResizeImagePolicy.fit,
    );
    if (!mounted || generation != _generation) {
      throw StateError('图片加载已取消。');
    }
    final frame = MediaImageFrame(provider);
    _frame = frame;
    if (!await frame.ready) {
      frame.dispose();
      throw frame.error ?? StateError('图片加载已取消。');
    }
    if (!mounted || generation != _generation) {
      frame.dispose();
      throw StateError('图片加载已取消。');
    }
    return frame.provider;
  }

  @override
  void dispose() {
    _generation++;
    _frame?.dispose();
    AppNetworkService.instance.removeListener(_reload);
    super.dispose();
  }

  @override
  void didUpdateWidget(CachedMediaImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl ||
        oldWidget.maxDecodeDimension != widget.maxDecodeDimension ||
        oldWidget.imageProviderLoader != widget.imageProviderLoader) {
      _beginLoad();
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<ImageProvider>(
      key: ValueKey('${widget.imageUrl}:$_generation'),
      future: _imageFuture,
      builder: (context, snapshot) {
        final provider = snapshot.data;
        if (provider != null) {
          _frame?.handoff();
          final image = Image(
            image: provider,
            width: widget.width,
            height: widget.height,
            fit: widget.fit,
            errorBuilder: widget.errorBuilder,
          );
          if (!widget.fadeIn || MediaQuery.disableAnimationsOf(context)) {
            return image;
          }
          return TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: AppMotion.standard,
            curve: Curves.easeOut,
            builder: (context, opacity, child) =>
                Opacity(opacity: opacity, child: child),
            child: image,
          );
        }

        final preview = widget.previewUrl;
        if (preview != null && preview != widget.imageUrl) {
          return Stack(
            fit: StackFit.expand,
            children: [
              CachedMediaImage(
                imageUrl: preview,
                fit: widget.fit,
                width: widget.width,
                height: widget.height,
                maxDecodeDimension: 1024,
                imageProviderLoader: widget.imageProviderLoader,
              ),
              if (snapshot.hasError)
                Positioned(
                  bottom: 0,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: FilledButton.tonal(
                      onPressed: _retry,
                      child: const Text('原图加载失败，重试'),
                    ),
                  ),
                ),
              if (!snapshot.hasError)
                const Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: LinearProgressIndicator(),
                ),
            ],
          );
        }
        if (snapshot.hasError) {
          return widget.errorBuilder?.call(context, snapshot.error!, null) ??
              const Icon(Icons.error);
        }

        return widget.placeholder ??
            const Center(
              child: SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            );
      },
    );
  }
}

/// The kind of non-still media a post's original file is, judged by its URL.
({IconData icon, String label})? postMediaBadge(String? url) {
  if (url == null) return null;
  if (isVideoUrl(url)) return (icon: Icons.play_arrow_rounded, label: '视频');
  if (isUgoiraUrl(url)) return (icon: Icons.animation, label: '动图');
  final path = Uri.tryParse(url)?.path.toLowerCase() ?? url.toLowerCase();
  return path.endsWith('.gif')
      ? (icon: Icons.gif_box_outlined, label: 'GIF')
      : null;
}

class PostThumbnailTile extends StatefulWidget {
  final String? previewUrl;
  final String? highResUrl;
  final String heroTag;
  final BoxFit fit;
  final double? width;
  final double? height;
  final BorderRadius? borderRadius;
  final Widget? overlay;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double? errorIconSize;
  final String? semanticLabel;
  final bool? selected;

  const PostThumbnailTile({
    super.key,
    required this.previewUrl,
    required this.highResUrl,
    required this.heroTag,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.borderRadius,
    this.overlay,
    this.onTap,
    this.onLongPress,
    this.errorIconSize,
    this.semanticLabel,
    this.selected,
  });

  @override
  State<PostThumbnailTile> createState() => _PostThumbnailTileState();
}

class _PostThumbnailTileState extends State<PostThumbnailTile> {
  bool _hovered = false;
  bool _focused = false;
  bool _pressed = false;
  bool? _skipEntrance;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Tiles created during a fast fling appear at once; fading them in would
    // leave the gallery looking empty while it moves.
    _skipEntrance ??=
        MediaQuery.disableAnimationsOf(context) ||
        Scrollable.recommendDeferredLoadingForContext(context);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final previewUrl = widget.previewUrl;
    final highResUrl = widget.highResUrl;
    final badge = postMediaBadge(highResUrl);
    final keyboardFocus =
        _focused &&
        FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    // Ink is painted below the opaque image, so interaction feedback is drawn
    // as a layer above it instead.
    final feedbackColor = _pressed
        ? Colors.black.withValues(alpha: 0.18)
        : _hovered || keyboardFocus
        ? Colors.white.withValues(alpha: 0.14)
        : null;
    final emphasized = widget.selected == true || keyboardFocus;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final image = Stack(
      fit: StackFit.expand,
      children: [
        Hero(
          tag: widget.heroTag,
          child:
              previewUrl == null &&
                  (highResUrl == null || isVideoUrl(highResUrl))
              ? Center(
                  child: Icon(
                    Icons.image_not_supported_outlined,
                    size: widget.errorIconSize ?? 32,
                    color: scheme.onSurfaceVariant,
                    semanticLabel: '暂无预览',
                  ),
                )
              : cachedHighResImageOrPreview(
                  highResUrl: highResUrl,
                  previewUrl: previewUrl,
                  width: widget.width,
                  height: widget.height,
                  fit: widget.fit,
                  placeholder: const SizedBox.expand(),
                  fadeIn: true,
                  errorBuilder: (context, error, stackTrace) => Icon(
                    Icons.broken_image_outlined,
                    size: widget.errorIconSize,
                    color: scheme.onSurfaceVariant,
                    semanticLabel: '预览加载失败',
                  ),
                ),
        ),
        if (badge != null)
          Positioned(
            left: 6,
            bottom: 6,
            child: ExcludeSemantics(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: AppTheme.mediaScrim,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 2, 6, 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(badge.icon, size: 14, color: AppTheme.onMediaScrim),
                      const SizedBox(width: 2),
                      Text(
                        badge.label,
                        textScaler: MediaQuery.textScalerOf(
                          context,
                        ).clamp(maxScaleFactor: 1.3),
                        style: const TextStyle(
                          color: AppTheme.onMediaScrim,
                          fontSize: 11,
                          height: 1.3,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (feedbackColor != null)
          IgnorePointer(child: ColoredBox(color: feedbackColor)),
        if (widget.overlay != null) widget.overlay!,
      ],
    );

    final content = SizedBox(
      width: widget.width,
      height: widget.height,
      child: image,
    );

    // A stable pseudo-random delay makes a screen of tiles ripple in rather
    // than appear as one block.
    final delay = (widget.heroTag.hashCode % 4).abs() * 0.1;
    final skipEntrance = _skipEntrance ?? reduceMotion;
    // Semantics stays outermost so the tile is described from its first
    // frame, while it is still transparent.
    return Semantics(
      label: widget.semanticLabel,
      value: badge?.label,
      selected: widget.selected,
      button: widget.onTap != null,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: skipEntrance ? 1 : 0, end: 1),
        duration: skipEntrance ? Duration.zero : AppMotion.expressive,
        curve: Interval(delay, 1, curve: AppMotion.enter),
        builder: (context, progress, child) => Opacity(
          opacity: progress,
          alwaysIncludeSemantics: true,
          child: Transform.translate(
            offset: Offset(0, 18 * (1 - progress)),
            child: child,
          ),
        ),
        child: AnimatedScale(
          scale: widget.selected == true
              ? 0.94
              : _pressed
              ? 0.97
              : 1,
          duration: reduceMotion ? Duration.zero : AppMotion.quick,
          curve: Curves.easeOut,
          child: Material(
            color: AppTheme.placeholderTint(context, widget.heroTag),
            shape: RoundedRectangleBorder(
              borderRadius:
                  widget.borderRadius ?? BorderRadius.circular(AppRadius.tile),
              side: BorderSide(
                color: emphasized ? scheme.primary : scheme.outlineVariant,
                width: emphasized ? 3 : 0.5,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: widget.onTap,
              onLongPress: widget.onLongPress,
              onHover: (value) {
                if (mounted) setState(() => _hovered = value);
              },
              onFocusChange: (value) {
                if (mounted) setState(() => _focused = value);
              },
              onHighlightChanged: (value) {
                if (mounted) setState(() => _pressed = value);
              },
              child: content,
            ),
          ),
        ),
      ),
    );
  }
}

/// Long-press gesture on post media:
/// - On Android, holding and dragging >12px initiates native cross-app drag;
/// - Stationary long-press release (or desktop secondary-click) opens a quiet
///   action sheet instead of force-downloading the file without confirmation.
class TimedMediaHoldGesture extends StatefulWidget {
  final String media;
  final Widget child;
  final bool Function()? canInteract;

  const TimedMediaHoldGesture({
    super.key,
    required this.media,
    required this.child,
    this.canInteract,
  });

  @override
  State<TimedMediaHoldGesture> createState() => _TimedMediaHoldGestureState();
}

class _TimedMediaHoldGestureState extends State<TimedMediaHoldGesture> {
  static const double _dragStartDistance = 12.0;

  bool _holdValid = false;
  bool _didStartDrag = false;

  bool get _canInteract => mounted && (widget.canInteract?.call() ?? true);

  void _handleLongPressStart(LongPressStartDetails _) {
    _holdValid = _canInteract;
    _didStartDrag = false;
  }

  void _handleLongPressMoveUpdate(LongPressMoveUpdateDetails details) {
    if (!_holdValid || _didStartDrag || !_canInteract) return;
    if (!supportsNativeMediaDrag) return;
    if (details.localOffsetFromOrigin.distance >= _dragStartDistance) {
      _didStartDrag = true;
      unawaited(
        startDrag(context, widget.media, canInteract: widget.canInteract),
      );
    }
  }

  void _handleLongPressEnd(LongPressEndDetails _) {
    final shouldShowMenu = _holdValid && !_didStartDrag && _canInteract;
    _holdValid = false;
    _didStartDrag = false;
    if (shouldShowMenu) {
      _showMediaActionSheet();
    }
  }

  void _handleLongPressCancel() {
    _holdValid = false;
    _didStartDrag = false;
  }

  void _showMediaActionSheet() {
    if (!_canInteract) return;
    final parentContext = context;
    final mediaUrl = widget.media;
    final guard = widget.canInteract;

    showModalBottomSheet<void>(
      context: parentContext,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.download_outlined),
                title: const Text('保存原图或视频'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  if (!parentContext.mounted || guard?.call() == false) return;
                  saveMediaToGallery(parentContext, mediaUrl);
                },
              ),
              ListTile(
                leading: const Icon(Icons.open_in_new),
                title: const Text('外部应用打开'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  if (!parentContext.mounted || guard?.call() == false) return;
                  unawaited(
                    openMediaExternally(
                      parentContext,
                      mediaUrl,
                      canInteract: guard,
                    ),
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.link),
                title: const Text('复制媒体直链'),
                onTap: () async {
                  Navigator.pop(sheetContext);
                  if (!parentContext.mounted || guard?.call() == false) return;
                  await Clipboard.setData(ClipboardData(text: mediaUrl));
                  if (!parentContext.mounted) return;
                  ScaffoldMessenger.of(
                    parentContext,
                  ).showSnackBar(const SnackBar(content: Text('已复制媒体直链')));
                },
              ),
              if (supportsNativeMediaDrag)
                ListTile(
                  leading: const Icon(Icons.drag_indicator),
                  title: const Text('拖拽分享到其他应用'),
                  subtitle: const Text('也可按住媒体后直接拖动手指触发'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    if (!parentContext.mounted || guard?.call() == false) {
                      return;
                    }
                    unawaited(
                      startDrag(parentContext, mediaUrl, canInteract: guard),
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTap: _canInteract ? _showMediaActionSheet : null,
      onLongPressStart: _handleLongPressStart,
      onLongPressMoveUpdate: _handleLongPressMoveUpdate,
      onLongPressEnd: _handleLongPressEnd,
      onLongPressCancel: _handleLongPressCancel,
      child: widget.child,
    );
  }
}

/// 获取缓存文件（支持重试）
Future<File> getCachedFile(String url, {int retries = 2}) async {
  return AppCacheManager.instance.getSingleFile(url);
}

/// 触发原生拖拽
/// [context] 用于 SnackBar 提示错误
/// [media] 图片或视频 URL
Future<void> startDrag(
  BuildContext context,
  String media, {
  bool Function()? canInteract,
}) async {
  if (media.isEmpty ||
      !supportsNativeMediaDrag ||
      !context.mounted ||
      canInteract?.call() == false) {
    return;
  }

  final type = isVideoUrl(media) ? 'video' : 'image';
  String filePath;

  try {
    if (media.startsWith('http://') || media.startsWith('https://')) {
      filePath = isUgoiraUrl(media)
          ? (await getUgoiraGifFile(media)).path
          : (await getCachedFile(media)).path;
    } else {
      filePath = media;
    }

    if (!context.mounted || canInteract?.call() == false) return;
    final started = await DragHelper.startDrag(filePath, type: type);
    if (!started) throw const MediaSaveException('系统未能开始拖拽，请使用保存按钮。');
  } catch (e) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(formatMediaSaveError(e))));
  }
}

Future<void> saveMediaToGallery(BuildContext context, String mediaUrl) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (context) => _MediaSaveDialog(source: mediaUrl),
  );
}

class _MediaSaveDialog extends StatefulWidget {
  const _MediaSaveDialog({required this.source});
  final String source;
  @override
  State<_MediaSaveDialog> createState() => _MediaSaveDialogState();
}

class _MediaSaveDialogState extends State<_MediaSaveDialog> {
  final _cancel = NetworkCancelToken();
  bool _running = true;
  double? _progress;
  String _message = '正在下载并保存媒体…';

  @override
  void initState() {
    super.initState();
    unawaited(_save());
  }

  Future<void> _save() async {
    try {
      final result = await saveMediaResource(
        widget.source,
        cancelToken: _cancel,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(
            () => _progress = total != null && total > 0
                ? (received / total).clamp(0.0, 1.0)
                : null,
          );
        },
      );
      if (mounted) setState(() => _message = result.destination);
    } catch (error) {
      if (mounted) setState(() => _message = formatMediaSaveError(error));
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  void dispose() {
    _cancel.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: !_running,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && _running) _cancel.cancel();
    },
    child: AlertDialog(
      title: Text(_running ? '保存媒体' : '保存结果'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_running) ...[
            LinearProgressIndicator(value: _progress),
            const SizedBox(height: 16),
          ],
          Text(_message),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _running ? _cancel.cancel : () => Navigator.pop(context),
          child: Text(_running ? '取消下载' : '完成'),
        ),
      ],
    ),
  );
}
