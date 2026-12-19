import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'app_theme.dart';

const double _gallerySpacing = 8;
const double _galleryPadding = 12;
const double _targetTileExtent = 152;

int galleryColumnCount(double width) {
  final contentWidth = width - _galleryPadding * 2;
  final count =
      ((contentWidth + _gallerySpacing) / (_targetTileExtent + _gallerySpacing))
          .floor();
  return count.clamp(2, 8).toInt();
}

/// Width over height for a gallery tile. Unknown sizes are square; extreme
/// panoramas and scrolls are bounded so one post cannot dominate a column.
double galleryTileAspectRatio(num? width, num? height) {
  if (width == null || height == null || width <= 0 || height <= 0) return 1;
  return (width / height).clamp(0.56, 1.6).toDouble();
}

/// Waterfall layout: every tile keeps its own aspect ratio and drops into the
/// currently shortest column. Square tiles reproduce a regular grid.
class GalleryMasonryDelegate extends SliverGridDelegate {
  const GalleryMasonryDelegate({
    required this.crossAxisCount,
    required this.itemCount,
    this.aspectRatioOf,
    this.spacing = _gallerySpacing,
  });

  final int crossAxisCount;
  final int itemCount;
  final double Function(int index)? aspectRatioOf;
  final double spacing;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    final columns = math.max(1, crossAxisCount);
    final tileWidth =
        math.max(0.0, constraints.crossAxisExtent - spacing * (columns - 1)) /
        columns;
    final columnHeights = List<double>.filled(columns, 0);
    final tops = Float64List(itemCount);
    final heights = Float64List(itemCount);
    final reaches = Float64List(itemCount);
    final columnOf = Uint8List(itemCount);
    var reach = 0.0;
    for (var index = 0; index < itemCount; index++) {
      var column = 0;
      for (var candidate = 1; candidate < columns; candidate++) {
        if (columnHeights[candidate] < columnHeights[column]) {
          column = candidate;
        }
      }
      final ratio = aspectRatioOf?.call(index) ?? 1;
      final height = tileWidth / (ratio > 0 ? ratio : 1);
      tops[index] = columnHeights[column];
      heights[index] = height;
      columnOf[index] = column;
      columnHeights[column] += height + spacing;
      reach = math.max(reach, tops[index] + height);
      reaches[index] = reach;
    }
    return _MasonryLayout(
      tileWidth: tileWidth,
      spacing: spacing,
      tops: tops,
      heights: heights,
      reaches: reaches,
      columnOf: columnOf,
    );
  }

  @override
  bool shouldRelayout(GalleryMasonryDelegate oldDelegate) => true;
}

class _MasonryLayout extends SliverGridLayout {
  const _MasonryLayout({
    required this.tileWidth,
    required this.spacing,
    required this.tops,
    required this.heights,
    required this.reaches,
    required this.columnOf,
  });

  final double tileWidth;
  final double spacing;

  /// Tile tops in index order. The shortest column never gets shorter, so
  /// this list is non-decreasing and can be binary searched.
  final Float64List tops;
  final Float64List heights;

  /// Running maximum of tile bottoms, also non-decreasing.
  final Float64List reaches;
  final Uint8List columnOf;

  int get _count => tops.length;

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset) {
    if (_count == 0) return 0;
    var low = 0;
    var high = _count;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (reaches[middle] > scrollOffset) {
        high = middle;
      } else {
        low = middle + 1;
      }
    }
    return math.min(low, _count - 1);
  }

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset) {
    if (_count == 0) return 0;
    var low = 0;
    var high = _count;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (tops[middle] < scrollOffset) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return math.max(0, low - 1);
  }

  @override
  SliverGridGeometry getGeometryForChildIndex(int index) {
    if (index >= _count) {
      return SliverGridGeometry(
        scrollOffset: computeMaxScrollOffset(_count) + spacing,
        crossAxisOffset: 0,
        mainAxisExtent: tileWidth,
        crossAxisExtent: tileWidth,
      );
    }
    return SliverGridGeometry(
      scrollOffset: tops[index],
      crossAxisOffset: columnOf[index] * (tileWidth + spacing),
      mainAxisExtent: heights[index],
      crossAxisExtent: tileWidth,
    );
  }

  @override
  double computeMaxScrollOffset(int childCount) =>
      _count == 0 ? 0 : reaches[_count - 1];
}

class GalleryGrid extends StatelessWidget {
  const GalleryGrid({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.aspectRatioOf,
    this.controller,
    this.onRefresh,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  /// Width over height per item; omitted items are square.
  final double Function(int index)? aspectRatioOf;
  final ScrollController? controller;
  final Future<void> Function()? onRefresh;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final grid = GridView.builder(
          controller: controller,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(_galleryPadding),
          gridDelegate: GalleryMasonryDelegate(
            crossAxisCount: galleryColumnCount(constraints.maxWidth),
            itemCount: itemCount,
            aspectRatioOf: aspectRatioOf,
          ),
          itemCount: itemCount,
          itemBuilder: itemBuilder,
        );
        return onRefresh == null
            ? grid
            : RefreshIndicator(onRefresh: onRefresh!, child: grid);
      },
    );
  }
}

class GalleryEmptyState extends StatelessWidget {
  const GalleryEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.action,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final emblem = DecoratedBox(
      decoration: const BoxDecoration(
        gradient: AppTheme.brandGradient,
        shape: BoxShape.circle,
      ),
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            shape: BoxShape.circle,
          ),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: BrandGradientMask(child: Icon(icon, size: 34)),
          ),
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      MediaQuery.disableAnimationsOf(context)
                          ? emblem
                          : TweenAnimationBuilder<double>(
                              tween: Tween(begin: 0.6, end: 1),
                              duration: AppMotion.expressive,
                              curve: AppMotion.spring,
                              builder: (context, scale, child) =>
                                  Transform.scale(scale: scale, child: child),
                              child: emblem,
                            ),
                      const SizedBox(height: 20),
                      Text(
                        title,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.titleLarge,
                      ),
                      const SizedBox(height: 8),
                      Text(
                        subtitle,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (action != null) ...[
                        const SizedBox(height: 24),
                        action!,
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The loading state, shaped like the gallery it is about to become.
class GallerySkeleton extends StatefulWidget {
  const GallerySkeleton({super.key});

  @override
  State<GallerySkeleton> createState() => _GallerySkeletonState();
}

class _GallerySkeletonState extends State<GallerySkeleton>
    with SingleTickerProviderStateMixin {
  static const _ratios = [0.7, 1.0, 1.4, 0.62, 0.9, 0.75, 1.2];

  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );
  late final Animation<double> _opacity = Tween<double>(
    begin: 0.45,
    end: 1,
  ).animate(CurvedAnimation(parent: _pulse, curve: Curves.easeInOut));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _pulse
        ..stop()
        ..value = 1;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '正在加载作品',
      child: ExcludeSemantics(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final columns = galleryColumnCount(constraints.maxWidth);
            final tileWidth =
                math.max(
                  0.0,
                  constraints.maxWidth -
                      _galleryPadding * 2 -
                      _gallerySpacing * (columns - 1),
                ) /
                columns;
            return FadeTransition(
              opacity: _opacity,
              child: SingleChildScrollView(
                physics: const NeverScrollableScrollPhysics(),
                padding: const EdgeInsets.all(_galleryPadding),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (var column = 0; column < columns; column++)
                      Padding(
                        padding: EdgeInsets.only(
                          left: column == 0 ? 0 : _gallerySpacing,
                        ),
                        child: Column(
                          children: [
                            for (var row = 0; row < 6; row++)
                              Container(
                                width: tileWidth,
                                height:
                                    tileWidth /
                                    _ratios[(column * 3 + row) %
                                        _ratios.length],
                                margin: const EdgeInsets.only(
                                  bottom: _gallerySpacing,
                                ),
                                decoration: BoxDecoration(
                                  color: AppTheme.placeholderTint(
                                    context,
                                    column * 7 + row,
                                  ),
                                  borderRadius: BorderRadius.circular(
                                    AppRadius.tile,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
