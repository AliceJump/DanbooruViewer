import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'app_theme.dart';

/// Anchors a floating suggestion panel in the nearest [Overlay] right below
/// [field], sharing [tapRegionGroupId] so pointer interaction with suggestions
/// never unfocuses the text editor or nests inside header scrollables.
class FloatingSuggestionsField extends StatefulWidget {
  const FloatingSuggestionsField({
    super.key,
    required this.field,
    required this.suggestions,
    required this.tapRegionGroupId,
    this.maxPanelHeight = 220,
  });

  final Widget field;
  final Widget? suggestions;
  final Object tapRegionGroupId;
  final double maxPanelHeight;

  @override
  State<FloatingSuggestionsField> createState() =>
      _FloatingSuggestionsFieldState();
}

class _FloatingSuggestionsFieldState extends State<FloatingSuggestionsField> {
  final LayerLink _layerLink = LayerLink();
  final OverlayPortalController _portalController = OverlayPortalController();
  final GlobalKey _targetKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _ensurePortalShown();
  }

  void _ensurePortalShown() {
    if (_portalController.isShowing) return;
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      _portalController.show();
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_portalController.isShowing) {
        _portalController.show();
      }
    });
  }

  ({double width, double maxHeight}) _measureOverlayBounds(
    BuildContext overlayContext,
  ) {
    final media = MediaQuery.of(overlayContext);
    final screenSize = media.size;
    final bottomInset = media.viewInsets.bottom + media.padding.bottom;
    final box = _targetKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) {
      return (
        width: (screenSize.width - 32).clamp(120.0, 560.0),
        maxHeight: widget.maxPanelHeight,
      );
    }
    final width = box.size.width.clamp(120.0, screenSize.width);
    final bottomLeft = box.localToGlobal(Offset(0, box.size.height));
    final availableBelow = screenSize.height - bottomInset - bottomLeft.dy - 12;
    final maxHeight = math
        .min(widget.maxPanelHeight, math.max(96.0, availableBelow))
        .toDouble();
    return (width: width, maxHeight: maxHeight);
  }

  @override
  Widget build(BuildContext context) {
    return OverlayPortal(
      controller: _portalController,
      overlayChildBuilder: (overlayContext) {
        final content = widget.suggestions;
        if (content == null) return const SizedBox.shrink();
        final bounds = _measureOverlayBounds(overlayContext);
        return Positioned(
          left: 0,
          top: 0,
          child: CompositedTransformFollower(
            link: _layerLink,
            showWhenUnlinked: false,
            targetAnchor: Alignment.bottomLeft,
            followerAnchor: Alignment.topLeft,
            offset: const Offset(0, 4),
            child: TextFieldTapRegion(
              groupId: widget.tapRegionGroupId,
              child: Material(
                elevation: 12,
                shadowColor: Colors.black38,
                borderRadius: BorderRadius.circular(AppRadius.surface),
                clipBehavior: Clip.antiAlias,
                color: Theme.of(overlayContext).colorScheme.surface,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: bounds.width,
                    maxWidth: bounds.width,
                    maxHeight: bounds.maxHeight,
                  ),
                  child: content,
                ),
              ),
            ),
          ),
        );
      },
      child: CompositedTransformTarget(
        key: _targetKey,
        link: _layerLink,
        child: widget.field,
      ),
    );
  }
}

/// Keeps search state mounted while returning its space to the gallery.
class GalleryChromeRegion extends StatelessWidget {
  const GalleryChromeRegion({
    super.key,
    required this.collapsed,
    required this.child,
  });

  final bool collapsed;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 1, end: collapsed ? 0 : 1),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : Duration(milliseconds: collapsed ? 160 : 200),
      curve: Curves.easeOutCubic,
      child: ExcludeFocus(
        excluding: collapsed,
        child: ExcludeSemantics(
          excluding: collapsed,
          child: IgnorePointer(ignoring: collapsed, child: child),
        ),
      ),
      builder: (context, factor, child) => ClipRect(
        child: Align(
          alignment: Alignment.topCenter,
          heightFactor: factor,
          child: child,
        ),
      ),
    );
  }
}

/// Search stays independent from the completion engine and gallery requests.
class GallerySearchPanel extends StatefulWidget {
  const GallerySearchPanel({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.selectedTags,
    required this.filters,
    required this.onSearch,
    required this.onSubmitted,
    required this.onClear,
    required this.hasQuery,
    this.siteSelector,
    this.suggestions,
    this.expanded = false,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final List<Widget> selectedTags;
  final List<Widget> filters;
  final VoidCallback onSearch;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onClear;
  final bool hasQuery;
  final Widget? siteSelector;
  final Widget? suggestions;
  final bool expanded;

  @override
  State<GallerySearchPanel> createState() => _GallerySearchPanelState();
}

class _GallerySearchPanelState extends State<GallerySearchPanel> {
  final Object _tapRegionGroup = Object();

  static OutlineInputBorder _searchBorder(Color color, double width) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.sheet),
        borderSide: BorderSide(color: color, width: width),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TextFieldTapRegion(
      groupId: _tapRegionGroup,
      child: Padding(
        padding: widget.expanded
            ? const EdgeInsets.all(16)
            : const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.expanded) ...[
              Align(
                alignment: Alignment.centerLeft,
                child: BrandGradientMask(
                  child: Text(
                    galleryGreeting(DateTime.now()),
                    style: theme.textTheme.headlineSmall,
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '切换图源或从一个标签开始，找到喜欢的作品。',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.xl),
              if (widget.siteSelector != null) ...[
                Text('图源站点', style: theme.textTheme.labelMedium),
                const SizedBox(height: AppSpacing.sm),
                widget.siteSelector!,
                const SizedBox(height: AppSpacing.lg),
              ],
            ],
            FloatingSuggestionsField(
              tapRegionGroupId: _tapRegionGroup,
              suggestions: widget.suggestions,
              field: TextField(
                controller: widget.controller,
                focusNode: widget.focusNode,
                groupId: _tapRegionGroup,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  labelText: '搜索...',
                  hintText: '标签、角色或作品名',
                  contentPadding: const EdgeInsets.fromLTRB(20, 14, 8, 14),
                  border: _searchBorder(theme.colorScheme.outlineVariant, 1),
                  enabledBorder: _searchBorder(
                    theme.colorScheme.outlineVariant,
                    1,
                  ),
                  focusedBorder: _searchBorder(theme.colorScheme.primary, 2),
                  suffixIcon: ListenableBuilder(
                    listenable: widget.controller,
                    builder: (context, _) => Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.controller.text.isNotEmpty)
                          IconButton(
                            tooltip: '清除输入',
                            icon: const Icon(Icons.close),
                            onPressed: widget.controller.clear,
                          ),
                        IconButton(
                          tooltip: '搜索作品',
                          onPressed: widget.onSearch,
                          icon: const DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: AppTheme.brandGradient,
                              shape: BoxShape.circle,
                            ),
                            child: Padding(
                              padding: EdgeInsets.all(7),
                              child: Icon(
                                Icons.search,
                                size: 20,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                onTapOutside: (_) => widget.focusNode.unfocus(),
                onSubmitted: widget.onSubmitted,
              ),
            ),
            if (widget.selectedTags.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.sm),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 96),
                child: SingleChildScrollView(
                  child: Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.xs,
                    children: widget.selectedTags,
                  ),
                ),
              ),
            ],
            if (widget.expanded) ...[
              const SizedBox(height: AppSpacing.lg),
              Text('内容分级', style: theme.textTheme.labelMedium),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.xs,
                children: widget.filters,
              ),
            ] else ...[
              const SizedBox(height: AppSpacing.sm),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    if (widget.siteSelector != null) ...[
                      widget.siteSelector!,
                      const SizedBox(
                        height: 24,
                        child: VerticalDivider(width: AppSpacing.lg + 1),
                      ),
                    ],
                    for (final filter in widget.filters)
                      Padding(
                        padding: const EdgeInsets.only(right: AppSpacing.sm),
                        child: filter,
                      ),
                  ],
                ),
              ),
            ],
            if (widget.hasQuery)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: widget.onClear,
                  icon: const Icon(Icons.clear_all),
                  label: const Text('清空搜索'),
                ),
              ),
            if (widget.expanded) ...[
              const SizedBox(height: AppSpacing.xl),
              const Divider(),
              const SizedBox(height: AppSpacing.lg),
              const _ShortcutHint(keys: 'Ctrl / ⌘ + F', action: '聚焦搜索'),
              const SizedBox(height: AppSpacing.sm),
              const _ShortcutHint(keys: 'Esc', action: '关闭建议或退出多选'),
            ],
          ],
        ),
      ),
    );
  }
}

class _ShortcutHint extends StatelessWidget {
  const _ShortcutHint({required this.keys, required this.action});

  final String keys;
  final String action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: theme.colorScheme.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
            child: Text(keys, style: theme.textTheme.labelSmall),
          ),
        ),
        Text(action, style: theme.textTheme.bodySmall),
      ],
    );
  }
}

class GallerySectionHeader extends StatelessWidget {
  const GallerySectionHeader({
    super.key,
    required this.count,
    required this.isLoading,
    required this.onRefresh,
    required this.onSelect,
    this.onLoadMore,
    this.compact = false,
  });

  final int count;
  final bool isLoading;
  final VoidCallback onRefresh;
  final VoidCallback? onSelect;
  final VoidCallback? onLoadMore;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!compact) ...[
                  Text('浏览作品', style: theme.textTheme.titleLarge),
                  const SizedBox(height: 2),
                ],
                Text(
                  '$count 张作品',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      (compact
                              ? theme.textTheme.titleSmall
                              : theme.textTheme.bodySmall)
                          ?.copyWith(
                            color: compact ? null : theme.colorScheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: '选择作品',
            onPressed: onSelect,
            icon: const Icon(Icons.checklist_outlined),
          ),
          IconButton(
            tooltip: '刷新作品',
            onPressed: isLoading ? null : onRefresh,
            icon: const Icon(Icons.refresh),
          ),
          if (!compact && onLoadMore != null)
            IconButton(
              tooltip: '加载更多',
              onPressed: onLoadMore,
              icon: const Icon(Icons.expand_more),
            ),
        ],
      ),
    );
  }
}

class GalleryRequestFeedback extends StatelessWidget {
  const GalleryRequestFeedback({
    super.key,
    required this.message,
    required this.onRetry,
    this.compact = false,
  });

  final String message;
  final VoidCallback onRetry;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Wrap(
          spacing: AppSpacing.md,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ExcludeSemantics(
              child: Icon(
                Icons.error_outline,
                size: 18,
                color: scheme.onErrorContainer,
              ),
            ),
            Tooltip(
              message: message,
              child: Text(
                compact ? '加载失败' : message,
                semanticsLabel: message,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
            TextButton(onPressed: onRetry, child: const Text('重试加载')),
          ],
        ),
      ),
    );
  }
}

/// A short greeting for the time of day shown above the search controls.
String galleryGreeting(DateTime now) => switch (now.hour) {
  < 5 => '夜深了',
  < 11 => '早上好',
  < 14 => '中午好',
  < 18 => '下午好',
  _ => '晚上好',
};

/// Tints a selected tile and pops a brand-colored check into its center.
class GallerySelectionMark extends StatelessWidget {
  const GallerySelectionMark({super.key});

  @override
  Widget build(BuildContext context) {
    const check = DecoratedBox(
      decoration: BoxDecoration(
        gradient: AppTheme.brandGradient,
        shape: BoxShape.circle,
      ),
      child: Padding(
        padding: EdgeInsets.all(6),
        child: Icon(Icons.check_rounded, size: 22, color: Colors.white),
      ),
    );
    return ColoredBox(
      color: Theme.of(context).colorScheme.scrim.withValues(alpha: 0.42),
      child: Center(
        child: MediaQuery.disableAnimationsOf(context)
            ? check
            : TweenAnimationBuilder<double>(
                tween: Tween(begin: 0.3, end: 1),
                duration: AppMotion.standard,
                curve: AppMotion.spring,
                builder: (context, scale, child) =>
                    Transform.scale(scale: scale, child: child),
                child: check,
              ),
      ),
    );
  }
}

/// Appears once the gallery is scrolled well past its first screen.
class GalleryBackToTop extends StatelessWidget {
  const GalleryBackToTop({
    super.key,
    required this.controller,
    required this.onPressed,
    this.threshold = 900,
  });

  final ScrollController controller;
  final VoidCallback onPressed;
  final double threshold;

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : AppMotion.standard;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, child) {
        final visible =
            controller.positions.length == 1 && controller.offset > threshold;
        return ExcludeFocus(
          excluding: !visible,
          child: ExcludeSemantics(
            excluding: !visible,
            child: IgnorePointer(
              ignoring: !visible,
              child: AnimatedSlide(
                offset: visible ? Offset.zero : const Offset(0, 0.5),
                duration: duration,
                curve: AppMotion.enter,
                child: AnimatedOpacity(
                  opacity: visible ? 1 : 0,
                  duration: duration,
                  child: child,
                ),
              ),
            ),
          ),
        );
      },
      child: FloatingActionButton.small(
        heroTag: null,
        tooltip: '回到顶部',
        onPressed: onPressed,
        child: const Icon(Icons.vertical_align_top_rounded),
      ),
    );
  }
}
