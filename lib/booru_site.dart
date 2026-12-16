import 'dart:convert';

import 'post.dart';

enum BooruSite {
  danbooru(
    id: 'danbooru',
    displayName: 'Danbooru',
    appTitle: 'Danbooru Viewer',
    host: 'danbooru.donmai.us',
    postsPath: '/posts.json',
    supportsArtistCommentary: true,
  ),
  yandere(
    id: 'yandere',
    displayName: 'Yande.re',
    appTitle: 'Yande.re Viewer',
    host: 'yande.re',
    postsPath: '/post.json',
    supportsArtistCommentary: false,
  );

  const BooruSite({
    required this.id,
    required this.displayName,
    required this.appTitle,
    required this.host,
    required this.postsPath,
    required this.supportsArtistCommentary,
  });

  final String id;
  final String displayName;
  final String appTitle;
  final String host;
  final String postsPath;
  final bool supportsArtistCommentary;

  static BooruSite fromId(String? value) {
    for (final site in BooruSite.values) {
      if (site.id == value) return site;
    }
    return BooruSite.danbooru;
  }

  List<({String label, String code})> get ratingDefinitions => switch (this) {
    BooruSite.danbooru => const [
      (label: '全年龄 (R-0)', code: 'g'),
      (label: '轻度提示 (R-12)', code: 's'),
      (label: '青少年警告 (R-15)', code: 'q'),
      (label: '成人限制 (R-18)', code: 'e'),
    ],
    BooruSite.yandere => const [
      (label: '全年龄 (Safe)', code: 's'),
      (label: '擦边 (Questionable)', code: 'q'),
      (label: '成人限制 (Explicit)', code: 'e'),
    ],
  };

  Map<String, bool> createDefaultRatingOptions() => {
    for (final item in ratingDefinitions) item.label: false,
  };

  List<String> selectedRatingCodes(Map<String, bool> options) {
    final codes = <String>[];
    for (final item in ratingDefinitions) {
      if (options[item.label] == true) {
        codes.add(item.code);
      }
    }
    return codes;
  }

  Uri get sampleApiUri => switch (this) {
    BooruSite.danbooru => Uri.https(host, postsPath, {
      'limit': '1',
      'tags': 'rating:g',
    }),
    BooruSite.yandere => Uri.https(host, postsPath, {
      'limit': '1',
      'tags': 'rating:s',
    }),
  };

  String postWebUrl(int postId) => switch (this) {
    BooruSite.danbooru => 'https://danbooru.donmai.us/posts/$postId',
    BooruSite.yandere => 'https://yande.re/post/show/$postId',
  };

  Uri buildTagPreviewUri(String tag, {int limit = 8}) =>
      Uri.https(host, postsPath, {'tags': tag, 'limit': '$limit', 'page': '1'});

  /// Builds the server query and optional client-side rating set.
  ///
  /// Danbooru anonymous requests allow at most 2 tag terms (`rating:...` counts
  /// as 1 term). When 2 tag chips are active alongside rating filters, omit
  /// `rating:...` from the server query to avoid HTTP 422 and filter ratings on
  /// the client with bounded page lookahead.
  ({String serverTags, Set<String>? clientRatings}) buildQueryPlan({
    required List<String> tags,
    required List<String> ratings,
  }) {
    final cleanTags = tags
        .map((tag) => tag.trim())
        .where((tag) => tag.isNotEmpty)
        .toList(growable: false);
    switch (this) {
      case BooruSite.danbooru:
        if (ratings.isEmpty) {
          return (serverTags: cleanTags.join(' '), clientRatings: null);
        }
        if (cleanTags.length == 2) {
          return (
            serverTags: cleanTags.join(' '),
            clientRatings: Set<String>.unmodifiable(ratings),
          );
        }
        return (
          serverTags: [...cleanTags, 'rating:${ratings.join(',')}'].join(' '),
          clientRatings: null,
        );
      case BooruSite.yandere:
        final uniqueRatings = ratings.toSet();
        String? ratingToken;
        if (uniqueRatings.length == 1) {
          ratingToken = 'rating:${uniqueRatings.first}';
        } else if (uniqueRatings.length == 2) {
          final excluded = const {'s', 'q', 'e'}.difference(uniqueRatings);
          if (excluded.length == 1) {
            ratingToken = '-rating:${excluded.first}';
          }
        }
        return (
          serverTags: [
            ...cleanTags,
            if (ratingToken != null) ratingToken,
          ].join(' '),
          clientRatings: null,
        );
    }
  }

  Uri buildPostsUri({
    required String tags,
    required int page,
    int limit = 100,
  }) => Uri.https(host, postsPath, {
    'tags': tags,
    'limit': '$limit',
    'page': '$page',
  });

  List<Post> parsePosts(String responseBody) {
    final decoded = json.decode(responseBody);
    if (decoded is! List) {
      throw const FormatException('服务器返回的作品列表格式无效。');
    }
    return switch (this) {
      BooruSite.danbooru =>
        decoded
            .map(
              (item) => Post.fromJson(Map<String, dynamic>.from(item as Map)),
            )
            .toList(),
      BooruSite.yandere =>
        decoded
            .map(
              (item) =>
                  Post.fromYandereJson(Map<String, dynamic>.from(item as Map)),
            )
            .toList(),
    };
  }
}
