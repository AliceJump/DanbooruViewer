import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:danbooru_viewer/app_settings_page.dart';
import 'package:danbooru_viewer/app_theme.dart';
import 'package:danbooru_viewer/favorites_manager.dart';
import 'package:danbooru_viewer/favorites_page.dart';
import 'package:danbooru_viewer/full_screen_image_page.dart';
import 'package:danbooru_viewer/gallery_controls.dart';
import 'package:danbooru_viewer/gallery_grid.dart';
import 'package:danbooru_viewer/main.dart';
import 'package:danbooru_viewer/media_utils.dart';
import 'package:danbooru_viewer/network/app_network_service.dart';
import 'package:danbooru_viewer/post_detail_page.dart';
import 'package:danbooru_viewer/tag_blocklist.dart';
import 'package:danbooru_viewer/theme_preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_completion_service.dart';

class _GatedManager extends FavoritesManager {
  _GatedManager(super.preferences) : super.forTesting();

  Completer<void>? gate;

  @override
  Future<void> reload() async {
    await gate?.future;
    return super.reload();
  }
}

class _ReadyImageProvider extends ImageProvider<_ReadyImageProvider> {
  _ReadyImageProvider(this.image);

  final ui.Image image;

  @override
  Future<_ReadyImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _ReadyImageProvider key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(
    SynchronousFuture(ImageInfo(image: image.clone())),
  );
}

void main() {
  test('tag categories share one name for every surface', () {
    expect(AppTheme.categoryDisplayName(1), '作者');
    expect(AppTheme.categoryDisplayName(3), '版权');
    expect(AppTheme.categoryDisplayName(4), '角色');
    expect(AppTheme.categoryDisplayName(5), '元数据');
    expect(AppTheme.categoryDisplayName(0), '通用');
    expect(AppTheme.categoryDisplayName(null), '通用');
    expect(AppTheme.categoryDisplayName(2), '分类 2');
    expect(AppTheme.tagCategoryOrder, [4, 1, 3, 0, 5]);
  });

  testWidgets('category palette names come from the shared source', (
    tester,
  ) async {
    late BuildContext captured;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) {
            captured = context;
            return const SizedBox();
          },
        ),
      ),
    );
    for (final category in [0, 1, 3, 4, 5, 6]) {
      expect(
        AppTheme.categoryPalette(captured, category).displayName,
        AppTheme.categoryDisplayName(category),
      );
    }
  });

  test('media badge recognises video, ugoira and gif originals', () {
    expect(postMediaBadge('https://cdn.test/a.mp4?token=1')?.label, '视频');
    expect(postMediaBadge('https://cdn.test/a.webm')?.label, '视频');
    expect(postMediaBadge('https://cdn.test/ugoira.zip')?.label, '动图');
    expect(postMediaBadge('https://cdn.test/a.GIF')?.label, 'GIF');
    expect(postMediaBadge('https://cdn.test/a.png'), isNull);
    expect(postMediaBadge(null), isNull);
  });

  testWidgets('thumbnail labels non-still media visually and semantically', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: Row(
              children: [
                SizedBox.square(
                  dimension: 160,
                  child: PostThumbnailTile(
                    key: const ValueKey('video'),
                    previewUrl: null,
                    highResUrl: 'https://cdn.test/clip.mp4',
                    heroTag: 'video',
                    semanticLabel: '作品 1',
                    onTap: () {},
                  ),
                ),
                SizedBox.square(
                  dimension: 160,
                  child: PostThumbnailTile(
                    key: const ValueKey('still'),
                    previewUrl: null,
                    highResUrl: null,
                    heroTag: 'still',
                    semanticLabel: '作品 2',
                    onTap: () {},
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      final video = find.byKey(const ValueKey('video'));
      final still = find.byKey(const ValueKey('still'));
      expect(
        find.descendant(of: video, matching: find.text('视频')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: still, matching: find.text('视频')),
        findsNothing,
      );
      expect(tester.getSemantics(video).value, '视频');
      expect(tester.getSemantics(still).value, isEmpty);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('theme preference is chosen in settings and persisted', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final themePrefs = ThemePreferences();
    await themePrefs.initialize();
    final rules = TagBlocklist();
    await rules.initialize();
    addTearDown(themePrefs.dispose);
    addTearDown(rules.dispose);

    await tester.pumpWidget(
      ListenableBuilder(
        listenable: themePrefs,
        builder: (context, _) => MaterialApp(
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: themePrefs.mode,
          home: AppSettingsPage(blocklist: rules, themePreferences: themePrefs),
        ),
      ),
    );
    expect(find.text('外观与标签'), findsOneWidget);
    expect(find.text('网络'), findsOneWidget);
    expect(find.text('收藏备份'), findsOneWidget);
    expect(find.text('跟随系统'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('theme_mode_tile')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();

    expect(themePrefs.mode, ThemeMode.dark);
    expect(
      Theme.of(tester.element(find.byType(AppSettingsPage))).brightness,
      Brightness.dark,
    );
    final stored = await SharedPreferences.getInstance();
    expect(stored.getString(ThemePreferences.storageKey), 'dark');

    final restored = ThemePreferences();
    addTearDown(restored.dispose);
    await restored.initialize();
    expect(restored.mode, ThemeMode.dark);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings fit a short viewport at 200% text', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final rules = TagBlocklist();
    await rules.initialize();
    addTearDown(rules.dispose);
    tester.view.physicalSize = const Size(320, 300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final theme in [AppTheme.light(), AppTheme.dark()]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: AppSettingsPage(
            blocklist: rules,
            themePreferences: ThemePreferences(),
          ),
        ),
      );
      await tester.scrollUntilVisible(
        find.text('复制收藏备份到剪贴板'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('app follows the stored theme preference', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final themePrefs = ThemePreferences(initialMode: ThemeMode.dark);
    addTearDown(themePrefs.dispose);
    await tester.pumpWidget(
      MyApp(
        completionService: FakeCompletionService(),
        themePreferences: themePrefs,
      ),
    );
    expect(
      Theme.of(tester.element(find.byType(MyHomePage))).brightness,
      Brightness.dark,
    );
  });

  testWidgets('reloading favorites keeps the gallery mounted', (tester) async {
    SharedPreferences.setMockInitialValues({
      'favorite_posts_full': jsonEncode([
        {'id': 42, 'rating': 'g', 'tag_string': 'blue_hair'},
      ]),
    });
    final preferences = await SharedPreferences.getInstance();
    final manager = _GatedManager(preferences);
    final rules = TagBlocklist(loadPreferences: () async => preferences);
    await rules.initialize();
    final network = AppNetworkService.forTesting(
      clientFactory: (_) => MockClient((_) async => http.Response('[]', 200)),
    );
    addTearDown(rules.dispose);
    addTearDown(network.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: FavoritesPage(
          manager: manager,
          blocklist: rules,
          networkService: network,
          completionService: FakeCompletionService(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(PostThumbnailTile), findsOneWidget);
    final grid = tester.element(find.byType(GridView));

    manager.gate = Completer<void>();
    await tester.tap(find.byTooltip('刷新'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(tester.element(find.byType(GridView)), same(grid));

    manager.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byType(PostThumbnailTile), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 350));
  });

  testWidgets('hidden full-screen chrome leaves focus and semantics', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = TagBlocklist();
    await store.initialize();
    addTearDown(store.dispose);
    final image = (await tester.runAsync(
      () => createTestImage(width: 8, height: 8),
    ))!;
    addTearDown(image.dispose);
    const url = 'https://example.test/full.png';

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => Navigator.push<int>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => FullScreenImagePage(
                      previewUrl: '',
                      heroTag: 'chrome',
                      blocklist: store,
                      posts: [
                        Post(id: 1, rating: 'g', tagString: '', fileUrl: url),
                        Post(id: 2, rating: 'g', tagString: '', fileUrl: url),
                      ],
                      imageProviderLoader: (_) async =>
                          _ReadyImageProvider(image),
                    ),
                  ),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();

    final close = find.byTooltip('关闭全屏 (Esc)');
    bool chromeExcluded() => tester
        .widget<ExcludeSemantics>(
          find.ancestor(of: close, matching: find.byType(ExcludeSemantics)),
        )
        .excluding;
    bool chromeUnfocusable() => tester
        .widget<ExcludeFocus>(
          find.ancestor(of: close, matching: find.byType(ExcludeFocus)),
        )
        .excluding;
    expect(chromeExcluded(), isFalse);
    expect(chromeUnfocusable(), isFalse);

    await tester.tapAt(tester.getCenter(find.byType(FullScreenImagePage)));
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(chromeExcluded(), isTrue);
    expect(chromeUnfocusable(), isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('打开'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('greeting follows the time of day', () {
    String at(int hour) => galleryGreeting(DateTime(2026, 1, 1, hour));
    expect(at(2), '夜深了');
    expect(at(8), '早上好');
    expect(at(12), '中午好');
    expect(at(16), '下午好');
    expect(at(21), '晚上好');
  });

  test('sharper grid thumbnail is read but never persisted', () {
    final post = Post.fromJson({
      'id': 1,
      'rating': 'g',
      'tag_string': 'a',
      'preview_file_url': 'https://cdn.test/180.jpg',
      'media_asset': {
        'variants': [
          {'type': '180x180', 'url': 'https://cdn.test/180.jpg'},
          {'type': '360x360', 'url': 'https://cdn.test/360.jpg'},
        ],
      },
    });
    expect(post.thumbnailUrl, 'https://cdn.test/360.jpg');
    expect(post.toJson().values, isNot(contains('https://cdn.test/360.jpg')));
    expect(
      Post.fromJson({
        'id': 2,
        'rating': 'g',
        'media_asset': 'bad',
      }).thumbnailUrl,
      isNull,
    );
    expect(Post.fromJson({'id': 3}).thumbnailUrl, isNull);
  });

  testWidgets('back-to-top appears after scrolling and is inert before', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var presses = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(
          body: Stack(
            children: [
              ListView.builder(
                controller: controller,
                itemCount: 100,
                itemBuilder: (context, index) =>
                    SizedBox(height: 60, child: Text('row $index')),
              ),
              Positioned(
                right: 16,
                bottom: 16,
                child: GalleryBackToTop(
                  controller: controller,
                  onPressed: () => presses++,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final button = find.byTooltip('回到顶部');
    bool inert() => tester
        .widget<IgnorePointer>(
          find.ancestor(of: button, matching: find.byType(IgnorePointer)).first,
        )
        .ignoring;
    expect(inert(), isTrue);
    await tester.tap(button, warnIfMissed: false);
    expect(presses, 0);

    controller.jumpTo(1200);
    await tester.pumpAndSettle();
    expect(inert(), isFalse);
    await tester.tap(button);
    expect(presses, 1);

    controller.jumpTo(0);
    await tester.pumpAndSettle();
    expect(inert(), isTrue);
  });

  testWidgets('home gallery lays posts out by their proportions', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 812);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: MyHomePage(
          title: 'Danbooru Viewer',
          fetchPosts: (_) async => http.Response(
            jsonEncode([
              {
                'id': 1,
                'rating': 'g',
                'tag_string': 'a',
                'image_width': 1000,
                'image_height': 2000,
              },
              {
                'id': 2,
                'rating': 'g',
                'tag_string': 'a',
                'image_width': 1000,
                'image_height': 1000,
              },
            ]),
            200,
          ),
          completionService: FakeCompletionService(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    final tall = tester.getSize(find.byKey(const ValueKey('post_1')));
    final square = tester.getSize(find.byKey(const ValueKey('post_2')));
    expect(tall.width, square.width);
    expect(tall.height, closeTo(tall.width / 0.56, 0.01));
    expect(square.height, square.width);
    expect(tester.takeException(), isNull);
  });

  Future<void> pumpHome(
    WidgetTester tester,
    Size size,
    Future<http.Response> Function(Uri) fetch,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: MyHomePage(
          title: 'Danbooru Viewer',
          fetchPosts: fetch,
          completionService: FakeCompletionService(),
        ),
      ),
    );
    await tester.pump();
  }

  http.Response onePost() => http.Response(
    jsonEncode([
      {'id': 1, 'rating': 'g', 'tag_string': 'a'},
    ]),
    200,
  );

  testWidgets('wide home is one command bar above a full-width gallery', (
    tester,
  ) async {
    await pumpHome(tester, const Size(1440, 900), (_) async => onePost());
    await tester.pump();
    final field = tester.getRect(find.byType(TextField));
    final site = tester.getRect(find.byKey(const ValueKey('site_yandere')));
    expect(site.left, greaterThan(field.right));
    expect(site.center.dy, closeTo(field.center.dy, 12));
    expect(tester.getSize(find.byType(GridView)).width, 1440);
    expect(tester.takeException(), isNull);
  });

  testWidgets('first load shows a gallery-shaped skeleton', (tester) async {
    final pending = Completer<http.Response>();
    await pumpHome(tester, const Size(375, 812), (_) => pending.future);
    expect(find.byType(GallerySkeleton), findsOneWidget);
    expect(find.bySemanticsLabel('正在加载作品'), findsOneWidget);
    expect(find.byType(GridView), findsNothing);

    pending.complete(onePost());
    await tester.pump();
    await tester.pump();
    expect(find.byType(GallerySkeleton), findsNothing);
    expect(find.byType(GridView), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('revealing a tag stops below the floating detail bar', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: PostDetailPage(
          posts: [
            Post(
              id: 1,
              rating: 'g',
              tagString: 'a',
              // Long enough that revealing a tag is not clamped by the end of
              // the page.
              tagStringGeneral: List.generate(300, (i) => 'tag_$i').join(' '),
            ),
          ],
          initialIndex: 0,
          completionDisplayByValue: const {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final chip = find.byKey(const ValueKey('post_tag_chip_tag_30'));
    await tester.ensureVisible(chip);
    await tester.pumpAndSettle();
    // Without the reveal inset the chip lands at y = 0, under the bar.
    expect(tester.getTopLeft(chip).dy, closeTo(kToolbarHeight, 1));
    expect(chip.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
