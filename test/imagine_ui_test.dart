import 'package:danbooru_viewer/app_theme.dart';
import 'package:danbooru_viewer/gallery_grid.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('gallery column count adapts to screen width', () {
    expect(galleryColumnCount(320), 2);
    expect(galleryColumnCount(800), 4);
    expect(galleryColumnCount(1400), 8);
  });

  test('theme uses flat cards and supports light and dark palettes', () {
    final light = AppTheme.light();
    final dark = AppTheme.dark();

    expect(light.colorScheme.brightness, Brightness.light);
    expect(dark.colorScheme.brightness, Brightness.dark);
    expect(light.cardTheme.elevation, 0);
    expect(dark.cardTheme.elevation, 0);
    expect(light.textTheme.bodyLarge?.fontSize, 16);
    expect(dark.textTheme.bodyLarge?.fontSize, 16);
  });

  testWidgets('empty gallery state fits short viewports', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: 240,
              height: 80,
              child: GalleryEmptyState(
                icon: Icons.image_outlined,
                title: 'No results',
                subtitle: 'Try other filters',
              ),
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
  });

  testWidgets('gallery grid uses its available width', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 360,
              height: 400,
              child: GalleryGrid(itemCount: 0, itemBuilder: _emptyTile),
            ),
          ),
        ),
      ),
    );

    final grid = tester.widget<GridView>(find.byType(GridView));
    final delegate = grid.gridDelegate as GalleryMasonryDelegate;
    expect(delegate.crossAxisCount, 2);
  });

  test('tile aspect ratio keeps proportions within bounds', () {
    expect(galleryTileAspectRatio(null, 100), 1);
    expect(galleryTileAspectRatio(0, 100), 1);
    expect(galleryTileAspectRatio(1000, 1500), closeTo(2 / 3, 1e-9));
    expect(galleryTileAspectRatio(100, 1000), 0.56);
    expect(galleryTileAspectRatio(4000, 1000), 1.6);
  });

  testWidgets('waterfall packs mixed proportions into the shortest column', (
    tester,
  ) async {
    // Width 360: two columns of 164 with 12 padding and 8 spacing.
    const ratios = [1.0, 0.5, 1.0, 1.0];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 360,
              height: 800,
              child: GalleryGrid(
                itemCount: ratios.length,
                aspectRatioOf: (index) => ratios[index],
                itemBuilder: (context, index) =>
                    ColoredBox(key: ValueKey(index), color: Colors.teal),
              ),
            ),
          ),
        ),
      ),
    );
    Rect tile(int index) => tester
        .getRect(find.byKey(ValueKey(index)))
        .shift(-tester.getTopLeft(find.byType(GridView)));

    expect(tile(0), const Rect.fromLTWH(12, 12, 164, 164));
    expect(tile(1), const Rect.fromLTWH(184, 12, 164, 328));
    // The left column is shorter twice in a row, so it takes both.
    expect(tile(2), const Rect.fromLTWH(12, 184, 164, 164));
    expect(tile(3), const Rect.fromLTWH(184, 348, 164, 164));
  });

  testWidgets('square tiles lay out as a regular grid', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 360,
              height: 400,
              child: GalleryGrid(
                itemCount: 40,
                itemBuilder: (context, index) =>
                    ColoredBox(key: ValueKey(index), color: Colors.teal),
              ),
            ),
          ),
        ),
      ),
    );
    final origin = tester.getTopLeft(find.byType(GridView));
    expect(
      tester.getRect(find.byKey(const ValueKey(3))).shift(-origin),
      const Rect.fromLTWH(184, 184, 164, 164),
    );
    final position = tester.state<ScrollableState>(find.byType(Scrollable));
    // 20 rows of 164 with 8 spacing and 12 padding, minus the 400 viewport.
    expect(position.position.maxScrollExtent, 20 * 164 + 19 * 8 + 24 - 400);
    position.position.jumpTo(position.position.maxScrollExtent);
    await tester.pump();
    expect(find.byKey(const ValueKey(39)), findsOneWidget);
    expect(find.byKey(const ValueKey(0)), findsNothing);
  });
}

Widget _emptyTile(BuildContext context, int index) {
  return const SizedBox.shrink();
}
