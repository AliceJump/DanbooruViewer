import 'dart:convert';
import 'dart:math' as math;

import 'package:danbooru_viewer/app_theme.dart';
import 'package:danbooru_viewer/completion_models.dart';
import 'package:danbooru_viewer/favorites_manager.dart';
import 'package:danbooru_viewer/favorites_page.dart';
import 'package:danbooru_viewer/full_screen_image_page.dart';
import 'package:danbooru_viewer/main.dart';
import 'package:danbooru_viewer/media_utils.dart';
import 'package:danbooru_viewer/tag_blocklist.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_completion_service.dart';

double _relativeLuminance(Color color) {
  double channel(double component) {
    return component <= 0.03928
        ? component / 12.92
        : math.pow((component + 0.055) / 1.055, 2.4).toDouble();
  }

  return 0.2126 * channel(color.r) +
      0.7152 * channel(color.g) +
      0.0722 * channel(color.b);
}

double _contrastRatio(Color a, Color b) {
  final la = _relativeLuminance(a);
  final lb = _relativeLuminance(b);
  final lighter = math.max(la, lb);
  final darker = math.min(la, lb);
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  tearDown(() {
    SharedPreferences.setMockInitialValues({});
    TagDisplayPreferences.instance.setMode(TagDisplayMode.zhThenJa);
  });

  group('Tag script classification &zh->ja->en display priority', () {
    test(
      'classifies English, Chinese, Japanese kana/shinjitai, and Korean',
      () {
        expect(classifyTagScript('black_horns'), TagScript.english);
        expect(classifyTagScript('乳沟'), TagScript.chinese);
        expect(classifyTagScript('山羊角'), TagScript.chinese);
        expect(classifyTagScript('おっぱい'), TagScript.japanese);
        expect(classifyTagScript('蝶結び'), TagScript.japanese);
        expect(classifyTagScript('インテーク'), TagScript.japanese);
        expect(classifyTagScript('青髪'), TagScript.japanese);
        expect(classifyTagScript('黒髪'), TagScript.japanese);
        expect(classifyTagScript('블루아카이브'), TagScript.korean);
      },
    );

    test(
      'zhThenJa prefers Chinese over Japanese, but preserves Japanese when Chinese is absent',
      () {
        const both = CompletionTagInfo(
          label: '巨乳',
          zhLabel: '巨乳',
          jaLabel: 'おっぱい',
          category: 0,
          postCount: 1500000,
        );
        const jaOnly = CompletionTagInfo(
          label: 'インテーク',
          zhLabel: null,
          jaLabel: 'インテーク',
          category: 0,
          postCount: 192000,
        );

        expect(
          both.resolveLabel('large_breasts', TagDisplayMode.zhThenJa),
          '巨乳',
        );
        expect(
          jaOnly.resolveLabel('hair_intakes', TagDisplayMode.zhThenJa),
          'インテーク',
        );
        expect(
          jaOnly.resolveLabel('hair_intakes', TagDisplayMode.zhOnly),
          'hair_intakes',
        );
        expect(
          both.resolveLabel('large_breasts', TagDisplayMode.jaThenZh),
          'おっぱい',
        );
        expect(
          jaOnly.resolveLabel('hair_intakes', TagDisplayMode.bilingual),
          'インテーク · hair_intakes',
        );
        expect(
          both.resolveLabel('large_breasts', TagDisplayMode.englishOnly),
          'large_breasts',
        );
      },
    );

    test('formats completion subtitles cleanly without raw internal source', () {
      expect(
        formatCompletionSubtitle(
          displayValue: '初音未来',
          insertValue: 'hatsune_miku',
          score: 125400,
          source: 'wiki_other_name',
        ),
        'hatsune_miku · 12.5万 作品',
      );
      expect(
        formatCompletionSubtitle(
          displayValue: '1girl',
          insertValue: '1girl',
          score: 6500000,
          source: 'tag',
        ),
        '650万 作品',
      );
      // Legacy unmigrated synthetic weight 90 is suppressed instead of faking 90 posts.
      expect(
        formatCompletionSubtitle(
          displayValue: '初音未来',
          insertValue: 'hatsune_miku',
          score: 90,
          source: 'wiki_other_name',
        ),
        'hatsune_miku',
      );
    });
  });

  group('WCAG AA+ (>= 4.5:1) Booru 5-category tag contrast', () {
    for (final dark in [false, true]) {
      testWidgets(
        'all 5 category palettes exceed 4.5:1 contrast in ${dark ? "dark" : "light"} theme',
        (tester) async {
          late BuildContext captured;
          await tester.pumpWidget(
            MaterialApp(
              theme: dark ? AppTheme.dark() : AppTheme.light(),
              home: Builder(
                builder: (context) {
                  captured = context;
                  return const SizedBox();
                },
              ),
            ),
          );
          for (final category in [0, 1, 3, 4, 5]) {
            final palette = AppTheme.categoryPalette(captured, category);
            final ratio = _contrastRatio(
              palette.foreground,
              palette.background,
            );
            expect(
              ratio,
              greaterThanOrEqualTo(4.5),
              reason:
                  'Category $category (${palette.displayName}) contrast $ratio < 4.5 in dark=$dark',
            );
          }
        },
      );
    }
  });

  group('PostDetailPage & 2-tag HTTP 422 prevention', () {
    testWidgets(
      'removes per-tag more_horiz clutter, scrolls media with tags in portrait, and prevents 3-tag 422 on tap',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final requests = <Uri>[];
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: MyHomePage(
              title: 'Danbooru Viewer',
              completionService: FakeCompletionService(
                onLookup: (_) async => {
                  'hair_intakes': const CompletionTagInfo(
                    label: 'インテーク',
                    jaLabel: 'インテーク',
                    category: 0,
                  ),
                  'cleavage': const CompletionTagInfo(
                    label: '乳沟',
                    zhLabel: '乳沟',
                    jaLabel: '谷間',
                    category: 0,
                  ),
                },
              ),
              fetchPosts: (uri) async {
                requests.add(uri);
                return http.Response(
                  jsonEncode([
                    {
                      'id': 12777056,
                      'rating': 'q',
                      'tag_string': '1girl solo hair_intakes cleavage',
                      'tag_string_general':
                          '1girl solo hair_intakes cleavage '
                          '${List.generate(24, (i) => "extra_tag_$i").join(" ")}',
                      'image_width': 800,
                      'image_height': 1200,
                    },
                  ]),
                  200,
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Submit 2 tags on Danbooru (reaching anonymous 2-tag limit).
        await tester.enterText(find.byType(TextField), '1girl solo');
        await tester.tap(find.byTooltip('搜索作品'));
        await tester.pumpAndSettle();
        expect(requests.last.queryParameters['tags'], '1girl solo');

        // Open detail page.
        await tester.tap(find.byKey(const ValueKey('post_12777056')));
        await tester.pumpAndSettle();

        // No more_horiz clutter buttons!
        expect(find.byIcon(Icons.more_horiz), findsNothing);
        // zhThenJa keeps Japanese when no Chinese exists, and picks Chinese over Japanese!
        expect(find.text('インテーク'), findsOneWidget);
        expect(find.text('乳沟'), findsOneWidget);

        // Portrait CustomScrollView scrolls media up when scrolling through tags.
        final initialPagerTop = tester.getTopLeft(find.byType(PageView)).dy;
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -260));
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(find.byType(PageView)).dy,
          lessThan(initialPagerTop),
        );

        // Long-press tag menu disables '加入当前搜索' when 2 tags are already active on Danbooru.
        final chip = find.byKey(const ValueKey('post_tag_chip_cleavage'));
        await tester.ensureVisible(chip);
        await tester.longPress(chip);
        await tester.pumpAndSettle();
        expect(find.text('Danbooru 匿名搜索最多同时组合 2 个标签'), findsOneWidget);
        final appendTile = tester.widget<ListTile>(
          find.widgetWithText(ListTile, '加入当前搜索'),
        );
        expect(appendTile.enabled, isFalse);
        Navigator.pop(tester.element(find.text('加入当前搜索')));
        await tester.pumpAndSettle();

        // Single-tapping a tag chip replaces the 2-tag search instead of appending a 3rd tag!
        await tester.tap(chip);
        await tester.pumpAndSettle();
        expect(requests.last.queryParameters['tags'], 'cleavage');
      },
    );
  });

  group('FullScreenImagePage horizontal swipe', () {
    testWidgets('swipes horizontally between posts in full screen', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(
        MaterialApp(
          home: FullScreenImagePage(
            previewUrl: '',
            heroTag: 'post_1',
            posts: [
              Post(id: 1, rating: 'g', tagString: 'cat'),
              Post(id: 2, rating: 'g', tagString: 'dog'),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('#1'), findsOneWidget);
      expect(find.text('1 / 2'), findsOneWidget);

      await tester.fling(find.byType(PageView), const Offset(-480, 0), 1200);
      await tester.pumpAndSettle();
      expect(find.text('#2'), findsOneWidget);
      expect(find.text('2 / 2'), findsOneWidget);
    });
  });

  group('Favorites undo, history confirmation & backup import/hydration', () {
    testWidgets(
      'long-press opens favorite post menu, unfavorite supports undo, and clear history asks confirmation',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'favorite_posts_full': jsonEncode([
            {'id': 101, 'rating': 'g', 'tag_string': 'cat'},
          ]),
          'browsing_history_posts': jsonEncode([
            {'id': 202, 'rating': 'g', 'tag_string': 'dog'},
          ]),
        });
        await FavoritesManager().reload();
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(),
            home: FavoritesPage(completionService: FakeCompletionService()),
          ),
        );
        await tester.pumpAndSettle();

        // Long-pressing thumbnail opens options sheet instead of silently deleting!
        await tester.longPress(find.byType(PostThumbnailTile));
        await tester.pumpAndSettle();
        expect(find.text('查看作品详情'), findsOneWidget);
        await tester.tap(find.text('取消收藏'));
        await tester.pumpAndSettle();
        expect(find.text('还没有收藏的图片'), findsOneWidget);

        // Undo restores the favorite post!
        await tester.tap(find.text('撤销'));
        await tester.pumpAndSettle();
        expect(find.byType(PostThumbnailTile), findsOneWidget);

        // Switch to History tab: clearing requires confirmation and supports undo!
        await tester.tap(find.text('历史 (1)'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('清空浏览历史'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(find.byType(PostThumbnailTile), findsOneWidget);

        await tester.tap(find.text('清空浏览历史'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, '清空'));
        await tester.pumpAndSettle();
        expect(find.text('还没有浏览历史'), findsOneWidget);

        await tester.tap(find.text('撤销'));
        await tester.pumpAndSettle();
        expect(find.byType(PostThumbnailTile), findsOneWidget);
      },
    );

    test(
      'FavoritesManager imports backup in merge/overwrite modes and hydrates legacy IDs',
      () async {
        SharedPreferences.setMockInitialValues({'favorite_posts': '[10, 20]'});
        final prefs = await SharedPreferences.getInstance();
        final manager = FavoritesManager.forTesting(prefs);
        final blocklist = TagBlocklist(loadPreferences: () async => prefs);
        await blocklist.initialize();
        addTearDown(blocklist.dispose);

        // Hydrate legacy ID-only favorites into full post records.
        final hydrated = await manager.hydrateLegacyFavorites((ids) async {
          expect(ids, [10, 20]);
          return [
            {'id': 10, 'rating': 'g', 'tag_string': 'cat'},
          ];
        });
        expect(hydrated, 2);
        final full = await manager.getFavoritePostsFull();
        expect(full.map((e) => e['id']), [10, 20]);
        expect(full.first['tag_string'], 'cat');

        // Build a backup payload and merge-import a new post, tag, and blocklist rule.
        final incomingBackup = jsonEncode({
          'format': 'danbooru-viewer-raw-backup',
          'version': 1,
          'values': {
            'favorite_posts_full': jsonEncode([
              {'id': 30, 'rating': 's', 'tag_string': 'bird'},
            ]),
            'favorite_tags_v2': jsonEncode([
              {'tag': 'bird', 'category': 0},
            ]),
            'tag_blocklist_v1': jsonEncode({
              'version': 1,
              'enabled': true,
              'tags': ['spider'],
            }),
          },
        });
        final merged = await manager.importBackupJson(
          incomingBackup,
          merge: true,
          blocklist: blocklist,
        );
        expect(merged.importedPosts, 1);
        expect(await manager.getFavoritePostIds(), [10, 20, 30]);
        expect(await manager.getFavoriteTags(), ['bird']);
        expect(blocklist.tags, contains('spider'));

        // Corrupt backup is rejected without overwriting existing data.
        await expectLater(
          manager.importBackupJson('{"bad": true}', merge: false),
          throwsFormatException,
        );
        expect(await manager.getFavoritePostIds(), [10, 20, 30]);

        // Overwrite restore replaces with backup state.
        await manager.importBackupJson(
          incomingBackup,
          merge: false,
          blocklist: blocklist,
        );
        expect(await manager.getFavoritePostIds(), [30]);
      },
    );
  });
}
