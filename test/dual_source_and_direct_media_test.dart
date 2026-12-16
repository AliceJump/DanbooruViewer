import 'dart:convert';

import 'package:danbooru_viewer/completion_service.dart';
import 'package:danbooru_viewer/favorites_manager.dart';
import 'package:danbooru_viewer/main.dart';
import 'package:danbooru_viewer/media_utils.dart';
import 'package:danbooru_viewer/network/app_cache_manager.dart';
import 'package:danbooru_viewer/network/app_network_service.dart';
import 'package:danbooru_viewer/network/network_settings_page.dart';
import 'package:danbooru_viewer/post_detail_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';

import 'support/fake_completion_service.dart';

class _InstantVideoController extends VideoPlayerController {
  _InstantVideoController()
    : super.networkUrl(Uri.parse('https://example.test/video.mp4'));

  @override
  Future<void> initialize() async {
    value = value.copyWith(
      isInitialized: true,
      duration: const Duration(seconds: 10),
      size: const Size(640, 360),
    );
  }
}

void main() {
  tearDown(() => SharedPreferences.setMockInitialValues({}));

  group('direct media CDN split-tunnel', () {
    test(
      'omits false directMedia in JSON and persists/validates true directMedia',
      () {
        const defaultSettings = NetworkSettings(
          mode: NetworkMode.socks5,
          host: '127.0.0.1',
          port: 10808,
        );
        expect(defaultSettings.toJson(), {
          'mode': 'socks5',
          'host': '127.0.0.1',
          'port': 10808,
        });

        const splitSettings = NetworkSettings(
          mode: NetworkMode.http,
          host: '127.0.0.1',
          port: 10809,
          directMedia: true,
        );
        expect(splitSettings.toJson(), {
          'mode': 'http',
          'host': '127.0.0.1',
          'port': 10809,
          'directMedia': true,
        });
        expect(NetworkSettings.fromJson(splitSettings.toJson()), splitSettings);
        expect(
          splitSettings.effectiveFor(NetworkTrafficChannel.api),
          splitSettings,
        );
        expect(
          splitSettings.effectiveFor(NetworkTrafficChannel.media),
          const NetworkSettings(mode: NetworkMode.direct),
        );
        expect(
          () => NetworkSettings.fromJson({
            'mode': 'http',
            'host': '127.0.0.1',
            'port': 10809,
            'directMedia': 'yes',
          }),
          throwsFormatException,
        );
      },
    );

    test(
      'routes API via configured proxy while cache/video media force direct',
      () async {
        final routesByPath = <String, NetworkMode>{};
        final service = AppNetworkService.forTesting(
          settings: const NetworkSettings(
            mode: NetworkMode.socks5,
            host: '127.0.0.1',
            port: 10808,
            directMedia: true,
          ),
          clientFactory: (settings) => MockClient((request) async {
            routesByPath[request.url.path] = settings.mode;
            if (request.url.path.endsWith('.json')) {
              return http.Response('[]', 200);
            }
            return http.Response.bytes([1, 2, 3, 4], 200);
          }),
        );
        final cache = AppCacheManager.forTesting(service);
        addTearDown(() async {
          await cache.dispose();
          service.dispose();
        });

        await service.get(Uri.parse('https://danbooru.donmai.us/posts.json'));
        await cache.getSingleFile('https://cdn.donmai.us/original/a.jpg');
        await cacheVideoFile(
          'https://cdn.donmai.us/original/b.mp4',
          cancelToken: NetworkCancelToken(),
          cacheManager: cache,
          networkService: service,
        );

        expect(routesByPath['/posts.json'], NetworkMode.socks5);
        expect(routesByPath['/original/a.jpg'], NetworkMode.direct);
        expect(routesByPath['/original/b.mp4'], NetworkMode.direct);
      },
    );

    testWidgets(
      'NetworkSettingsPage toggles directMedia and tests API via proxy, CDN via direct',
      (tester) async {
        final observed = <(String, NetworkMode)>[];
        final service = AppNetworkService.forTesting(
          settings: const NetworkSettings(
            mode: NetworkMode.http,
            host: '127.0.0.1',
            port: 10809,
          ),
          clientFactory: (settings) => MockClient((request) async {
            observed.add((request.url.host, settings.mode));
            if (request.url.host == 'yande.re') {
              return http.Response(
                jsonEncode([
                  {'preview_url': 'https://assets.yande.re/data/preview/1.jpg'},
                ]),
                200,
              );
            }
            return http.Response('img', 206);
          }),
        );
        addTearDown(service.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: NetworkSettingsPage(
              service: service,
              site: BooruSite.yandere,
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.ensureVisible(find.byKey(const ValueKey('direct-media')));
        await tester.tap(find.byKey(const ValueKey('direct-media')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(const ValueKey('save-network')));
        await tester.tap(find.byKey(const ValueKey('save-network')));
        await tester.pumpAndSettle();

        expect(service.settings.directMedia, isTrue);

        await tester.ensureVisible(find.text('测试图片 CDN'));
        await tester.tap(find.text('测试图片 CDN'));
        await tester.pumpAndSettle();

        expect(find.textContaining('图片 CDN：连接成功'), findsOneWidget);
        expect(observed, [
          ('yande.re', NetworkMode.http),
          ('assets.yande.re', NetworkMode.direct),
        ]);
      },
    );
  });

  group('search draft isolation, 2-tag limit, and dual-source switching', () {
    test('Post.fromYandereJson maps Moebooru fields accurately', () {
      final post = Post.fromYandereJson({
        'id': 9001,
        'rating': 's',
        'tags': 'hatsune_miku vocaloid',
        'preview_url': 'https://assets.yande.re/preview/9001.jpg',
        'sample_url': 'https://files.yande.re/sample/9001.jpg',
        'file_url': 'https://files.yande.re/image/9001.png',
        'width': 2400,
        'height': 1600,
        'source': 'https://www.pixiv.net/artworks/123456',
      });
      expect(post.id, 9001);
      expect(post.rating, 's');
      expect(post.tagString, 'hatsune_miku vocaloid');
      expect(post.previewFileUrl, 'https://assets.yande.re/preview/9001.jpg');
      expect(post.largeFileUrl, 'https://files.yande.re/sample/9001.jpg');
      expect(post.fileUrl, 'https://files.yande.re/image/9001.png');
      expect(post.imageWidth, 2400);
      expect(post.imageHeight, 1600);
      expect(post.source, 'https://www.pixiv.net/artworks/123456');
    });

    testWidgets(
      'unsubmitted draft text never leaks when toggling ratings, and 2 tags + rating filters locally on Danbooru',
      (tester) async {
        final requests = <Uri>[];
        await tester.pumpWidget(
          MaterialApp(
            home: MyHomePage(
              title: 'Danbooru Viewer',
              completionService: FakeCompletionService(),
              fetchPosts: (uri) async {
                requests.add(uri);
                return http.Response(
                  jsonEncode([
                    {'id': 1, 'rating': 'e', 'tag_string': '1girl blue_hair'},
                    {'id': 2, 'rating': 'g', 'tag_string': '1girl blue_hair'},
                  ]),
                  200,
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Enter draft without pressing Enter/Search, then click a rating filter.
        await tester.enterText(find.byType(TextField), 'leaked_draft');
        await tester.tap(find.text('全年龄 (R-0)'));
        await tester.pumpAndSettle();
        expect(requests.last.queryParameters['tags'], 'rating:g');

        // Submit two space-separated tags while rating:g is active.
        await tester.enterText(find.byType(TextField), '1girl blue_hair');
        await tester.tap(find.byTooltip('搜索作品'));
        await tester.pumpAndSettle();

        // Server query must omit rating:g (staying at 2 tags to avoid HTTP 422),
        // while visible tiles filter out post #1 ('e') and show only post #2 ('g').
        expect(requests.last.queryParameters['tags'], '1girl blue_hair');
        expect(find.byKey(const ValueKey('post_1')), findsNothing);
        expect(find.byKey(const ValueKey('post_2')), findsOneWidget);
      },
    );

    testWidgets(
      'switches to Yande.re mode, parses Moebooru JSON, and uses negative rating exclusion',
      (tester) async {
        final requests = <Uri>[];
        await tester.pumpWidget(
          MaterialApp(
            home: MyHomePage(
              title: 'Danbooru Viewer',
              completionService: FakeCompletionService(),
              fetchPosts: (uri) async {
                requests.add(uri);
                if (uri.host == 'yande.re') {
                  return http.Response(
                    jsonEncode([
                      {
                        'id': 9001,
                        'rating': 's',
                        'tags': 'hatsune_miku vocaloid',
                        'width': 2400,
                        'height': 1600,
                      },
                    ]),
                    200,
                  );
                }
                return http.Response('[]', 200);
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('site_yandere')));
        await tester.pumpAndSettle();
        expect(find.text('Yande.re Viewer'), findsOneWidget);
        expect(requests.last.host, 'yande.re');
        expect(requests.last.path, '/post.json');
        expect(find.byKey(const ValueKey('post_9001')), findsOneWidget);

        // Select 2 of 3 Yande.re ratings -> Moebooru native -rating:e
        await tester.tap(find.text('全年龄 (Safe)'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('擦边 (Questionable)'));
        await tester.pumpAndSettle();
        expect(requests.last.queryParameters['tags'], '-rating:e');
      },
    );

    test(
      'FavoritesManager isolates Danbooru and Yande.re collections and bounds commentary in memory',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final danbooru = FavoritesManager.forTesting(
          prefs,
          site: BooruSite.danbooru,
        );
        final yandere = FavoritesManager.forTesting(
          prefs,
          site: BooruSite.yandere,
        );

        await danbooru.addFavorite({'id': 10, 'tag_string': 'cat'});
        await yandere.addFavorite({'id': 20, 'tag_string': 'dog'});

        expect(await danbooru.getFavoritePostIds(), [10]);
        expect(await yandere.getFavoritePostIds(), [20]);

        for (var i = 0; i < 130; i++) {
          await danbooru.setCachedCommentary(i, 'intro $i');
        }
        expect(
          prefs.getKeys().where((k) => k.contains('post_commentary')),
          isEmpty,
        );
        expect(await danbooru.getCachedCommentary(0), isNull);
        expect(await danbooru.getCachedCommentary(129), 'intro 129');

        final backup = jsonDecode(await danbooru.exportBackupJson()) as Map;
        final values = backup['values'] as Map;
        expect(values.containsKey('favorite_posts_full'), isTrue);
        expect(values.containsKey('yandere_favorite_posts_full'), isTrue);
      },
    );
  });

  group('detail page UX fixes', () {
    testWidgets(
      'renders meta tags, shows unfavorite option for favorited tag, and absorbs hold-gesture on video control bar',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final manager = FavoritesManager.forTesting(prefs);
        await manager.addFavoriteTag('highres', category: 5);

        await tester.pumpWidget(
          MaterialApp(
            home: PostDetailPage(
              posts: [
                Post(
                  id: 77,
                  rating: 's',
                  tagString: 'hatsune_miku highres',
                  fileUrl: 'https://example.test/video.mp4',
                ),
              ],
              initialIndex: 0,
              completionDisplayByValue: const {},
              completionService: FakeCompletionService(
                onLookup: (_) async => {
                  'hatsune_miku': const CompletionTagInfo(
                    label: '初音未来',
                    category: 4,
                  ),
                  'highres': const CompletionTagInfo(
                    label: '高分辨率',
                    category: 5,
                  ),
                },
              ),
              favoritesManager: manager,
              site: BooruSite.yandere,
              videoControllerFactory: (_) => _InstantVideoController(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Long-pressing the video control bar must NOT pop up the save dialog.
        final controlHold = await tester.startGesture(
          tester.getCenter(find.byKey(const ValueKey('video-controls-bar'))),
        );
        await tester.pump(const Duration(milliseconds: 650));
        await controlHold.up();
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);

        // Dynamic categorization renders both 角色 and 元数据 sections.
        expect(find.text('角色'), findsOneWidget);
        expect(find.text('元数据'), findsOneWidget);
        expect(find.text('高分辨率'), findsOneWidget);

        final highresChip = find.byKey(const ValueKey('post_tag_chip_highres'));
        await tester.ensureVisible(highresChip);
        await tester.longPress(highresChip);
        await tester.pumpAndSettle();
        expect(find.text('取消收藏标签'), findsOneWidget);
      },
    );
  });
}
