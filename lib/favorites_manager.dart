import 'dart:collection';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

import 'booru_site.dart';
import 'storage/reliable_preferences.dart';

class FavoritesDataException implements Exception {
  const FavoritesDataException(this.collection);
  final String collection;

  @override
  String toString() => '$collection数据无法读取，原始数据已保留。';
}

class LegacyFavoritesRecoveryException extends FavoritesDataException {
  const LegacyFavoritesRecoveryException() : super('旧版收藏');

  @override
  String toString() => '旧版收藏仅保存作品编号，缺少作品详情。原始编号已保留，请先复制收藏备份。';
}

class FavoritesManager {
  static const int _maxBrowsingHistory = 200;
  static const int _maxCachedCommentaries = 120;

  static final FavoritesManager _danbooruInstance = FavoritesManager._internal(
    BooruSite.danbooru,
  );
  static final FavoritesManager _yandereInstance = FavoritesManager._internal(
    BooruSite.yandere,
  );

  factory FavoritesManager({BooruSite site = BooruSite.danbooru}) =>
      site == BooruSite.yandere ? _yandereInstance : _danbooruInstance;

  factory FavoritesManager.forSite(BooruSite site) =>
      FavoritesManager(site: site);

  FavoritesManager._internal(this.site);

  FavoritesManager.forTesting(
    SharedPreferences preferences, {
    this.site = BooruSite.danbooru,
  }) : _prefs = preferences;

  final BooruSite site;
  SharedPreferences? _prefs;
  ReliablePreferences? _storage;
  Map<String, Object> _values = {};
  Future<void> _mutationTail = Future<void>.value();

  // Bounded in-memory LRU for share commentaries; avoids unbounded growth in
  // SharedPreferences while retaining session hits across page transitions.
  final LinkedHashMap<int, String> _commentaryCache =
      LinkedHashMap<int, String>();

  String get _prefix => site == BooruSite.danbooru ? '' : '${site.id}_';
  String get _favoritesKey => '${_prefix}favorite_posts';
  String get _favoritePostsFullKey => '${_prefix}favorite_posts_full';
  String get _favoriteTagsKey => '${_prefix}favorite_tags';
  String get _favoriteTagsV2Key => '${_prefix}favorite_tags_v2';
  String get _browsingHistoryKey => '${_prefix}browsing_history_posts';

  Future<T> _mutate<T>(Future<T> Function() action) {
    final result = _mutationTail.then((_) => action());
    // The caller receives the error through result; later writes must still run.
    _mutationTail = result.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {},
    );
    return result;
  }

  Future<void> _ensureInitialized() async {
    _prefs ??= await SharedPreferences.getInstance();
    _storage ??= ReliablePreferences.forInstance(_prefs!);
    _values = await _storage!.readAll();
  }

  /// Explicit recovery/refresh for a user's retry after a storage error.
  /// Ordinary reads keep using the shared confirmed snapshot.
  Future<void> reload() => _mutate(() async {
    await _ensureInitialized();
    await _storage!.recover();
    _values = await _storage!.readAll(refresh: true);
  });

  List<dynamic> _readList(String key, String collection) {
    try {
      final raw = _values[key] as String?;
      if (raw == null) return [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) throw const FormatException();
      return decoded;
    } catch (_) {
      throw FavoritesDataException(collection);
    }
  }

  List<Map<String, dynamic>> _readPosts(String key, String collection) {
    final values = _readList(key, collection);
    const textFields = [
      'rating',
      'tag_string',
      'file_url',
      'large_file_url',
      'preview_file_url',
      'tag_string_general',
      'tag_string_artist',
      'tag_string_character',
      'tag_string_copyright',
      'tag_string_meta',
      'source',
      'viewed_at',
    ];
    const numberFields = ['image_width', 'image_height'];
    final posts = <Map<String, dynamic>>[];
    for (final item in values) {
      if (item is! Map ||
          item['id'] is! int ||
          textFields.any((key) => item[key] != null && item[key] is! String) ||
          numberFields.any((key) => item[key] != null && item[key] is! int)) {
        throw FavoritesDataException(collection);
      }
      posts.add(Map<String, dynamic>.from(item));
    }
    return posts;
  }

  Future<void> _saveString(String key, String value) =>
      _storage!.setString(key, value);

  Future<void> _removePreference(String key) => _storage!.remove(key);

  /// Preserve exact raw values, including damaged JSON, for recovery.
  /// This deliberately excludes network settings and cached commentary.
  Future<String> exportBackupJson() => _mutate(() async {
    await _ensureInitialized();
    // An uncertain native write cannot be read back from disk through reload.
    // Preserve the last confirmed raw values and identify pending recovery.
    _values = await _storage!.readAll(refresh: true);
    const keys = [
      'favorite_posts',
      'favorite_posts_full',
      'favorite_tags',
      'favorite_tags_v2',
      'browsing_history_posts',
      'yandere_favorite_posts',
      'yandere_favorite_posts_full',
      'yandere_favorite_tags',
      'yandere_favorite_tags_v2',
      'yandere_browsing_history_posts',
      'tag_blocklist_v1',
    ];
    return const JsonEncoder.withIndent('  ').convert({
      'format': 'danbooru-viewer-raw-backup',
      'version': 1,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      if (_storage!.recoveryRequired)
        'recovery_keys': _storage!.recoveryKeys.toList()..sort(),
      'values': {
        for (final key in keys)
          if (_values.containsKey(key)) key: _values[key],
      },
    });
  });

  // ========== 图片收藏功能（完整数据） ==========

  /// 获取所有收藏图片的完整数据
  Future<List<Map<String, dynamic>>> getFavoritePostsFull() =>
      _mutate(_readFavoritePostsFull);

  Future<List<Map<String, dynamic>>> _readFavoritePostsFull() async {
    await _ensureInitialized();
    if (!_values.containsKey(_favoritePostsFullKey)) {
      // A nonempty legacy ID list is the only authoritative record here. It
      // cannot be replaced by an empty/full list without losing old favorites.
      final ids = await _readFavoritePostIds();
      if (ids.isNotEmpty) throw const LegacyFavoritesRecoveryException();
      return [];
    }
    return _readPosts(_favoritePostsFullKey, '收藏图片');
  }

  /// 获取所有收藏的图片ID（旧格式兼容）
  Future<List<int>> getFavoritePostIds() => _mutate(_readFavoritePostIds);

  Future<List<int>> _readFavoritePostIds() async {
    await _ensureInitialized();
    if (_values.containsKey(_favoritePostsFullKey)) {
      return _readPosts(
        _favoritePostsFullKey,
        '收藏图片',
      ).map((post) => post['id'] as int).toList();
    }
    final decoded = _readList(_favoritesKey, '收藏编号');
    if (decoded.any((id) => id is! int)) {
      throw const FavoritesDataException('收藏编号');
    }
    return decoded.cast<int>();
  }

  /// 检查图片是否已收藏
  Future<bool> isFavorite(int postId) async {
    final favorites = await getFavoritePostIds();
    return favorites.contains(postId);
  }

  /// 添加收藏（存储完整数据）
  Future<void> addFavorite(Map<String, dynamic> postJson) {
    final postId = postJson['id'];
    if (postId == null) return Future<void>.value();

    return _mutate(() async {
      final fullFavorites = await _readFavoritePostsFull();
      fullFavorites.removeWhere((item) => item['id'] == postId);
      fullFavorites.insert(0, postJson);
      await _saveFavorites(fullFavorites);
    });
  }

  /// 移除收藏
  Future<void> removeFavorite(int postId) {
    return _mutate(() async {
      final fullFavorites = await _readFavoritePostsFull();
      fullFavorites.removeWhere((item) => item['id'] == postId);
      await _saveFavorites(fullFavorites);
    });
  }

  /// 切换收藏状态
  Future<bool> toggleFavorite(Map<String, dynamic> postJson) {
    final postId = postJson['id'];
    if (postId == null) return Future<bool>.value(false);
    return _mutate(() async {
      final favorites = await _readFavoritePostsFull();
      final wasFavorite = favorites.any((item) => item['id'] == postId);
      favorites.removeWhere((item) => item['id'] == postId);
      if (!wasFavorite) favorites.insert(0, postJson);
      await _saveFavorites(favorites);
      return !wasFavorite;
    });
  }

  Future<void> _saveFavorites(List<Map<String, dynamic>> favorites) async {
    final idList = favorites.map((e) => e['id'] as int).toList();
    await _saveFavoritePostsFull(favorites);
    try {
      // Full records are authoritative. A legacy mirror failure must not
      // report a committed toggle as failed and invite a reversing retry.
      await _saveFavoriteIds(idList);
    } catch (_) {
      // IDs are derived from full records on the next read.
    }
  }

  Future<void> _saveFavoritePostsFull(
    List<Map<String, dynamic>> favorites,
  ) async {
    await _ensureInitialized();
    await _saveString(_favoritePostsFullKey, jsonEncode(favorites));
  }

  Future<void> _saveFavoriteIds(List<int> ids) async {
    await _ensureInitialized();
    await _saveString(_favoritesKey, jsonEncode(ids));
  }

  // ========== 标签收藏功能 ==========

  /// 获取所有收藏的标签（纯标签名列表）。
  Future<List<String>> getFavoriteTags() async {
    final entries = await getFavoriteTagEntries();
    return entries.map((e) => e['tag'] as String).toList();
  }

  /// 获取所有收藏的标签条目（含分类），兼容旧格式。
  Future<List<Map<String, dynamic>>> getFavoriteTagEntries() =>
      _mutate(_readFavoriteTagEntries);

  Future<List<Map<String, dynamic>>> _readFavoriteTagEntries() async {
    await _ensureInitialized();

    // 优先读新格式
    if (_values.containsKey(_favoriteTagsV2Key)) {
      final decoded = _readList(_favoriteTagsV2Key, '收藏标签');
      final entries = <Map<String, dynamic>>[];
      for (final item in decoded) {
        if (item is! Map ||
            item['tag'] is! String ||
            (item['tag'] as String).trim().isEmpty ||
            (item['category'] != null && item['category'] is! int)) {
          throw const FavoritesDataException('收藏标签');
        }
        entries.add(Map<String, dynamic>.from(item));
      }
      return entries;
    }

    // 旧格式：纯字符串列表，迁移为带分类条目（category 由调用方补全）
    if (!_values.containsKey(_favoriteTagsKey)) return [];
    final decoded = _readList(_favoriteTagsKey, '收藏标签');
    if (decoded.any((tag) => tag is! String || tag.trim().isEmpty)) {
      throw const FavoritesDataException('收藏标签');
    }
    final entries = decoded
        .cast<String>()
        .map((tag) => <String, dynamic>{'tag': tag})
        .toList();
    // 迁移到新格式存储
    await _saveFavoriteTagEntries(entries);
    return entries;
  }

  /// 检查标签是否已收藏
  Future<bool> isTagFavorite(String tag) async {
    final favorites = await getFavoriteTags();
    return favorites.contains(tag);
  }

  /// 添加标签收藏（可带分类）。
  Future<void> addFavoriteTag(String tag, {int? category}) {
    return _mutate(() async {
      final entries = await _readFavoriteTagEntries();
      final exists = entries.any((e) => e['tag'] == tag);
      if (!exists) {
        entries.add({'tag': tag, if (category != null) 'category': category});
        await _saveFavoriteTagEntries(entries);
      }
    });
  }

  /// 只补全尚无分类的收藏标签；保留请求等待期间新保存的分类。
  Future<void> updateFavoriteTagCategory(String tag, int category) {
    return _mutate(() async {
      final entries = await _readFavoriteTagEntries();
      var changed = false;
      for (final entry in entries) {
        if (entry['tag'] == tag && entry['category'] == null) {
          entry['category'] = category;
          changed = true;
        }
      }
      if (changed) {
        await _saveFavoriteTagEntries(entries);
      }
    });
  }

  /// 移除标签收藏
  Future<void> removeFavoriteTag(String tag) {
    return _mutate(() async {
      final entries = await _readFavoriteTagEntries();
      entries.removeWhere((e) => e['tag'] == tag);
      await _saveFavoriteTagEntries(entries);
    });
  }

  /// 切换标签收藏状态
  Future<bool> toggleFavoriteTag(String tag, {int? category}) {
    return _mutate(() async {
      final entries = await _readFavoriteTagEntries();
      final wasFavorite = entries.any((e) => e['tag'] == tag);
      if (wasFavorite) {
        entries.removeWhere((e) => e['tag'] == tag);
      } else {
        entries.add({'tag': tag, if (category != null) 'category': category});
      }
      await _saveFavoriteTagEntries(entries);
      return !wasFavorite;
    });
  }

  Future<void> _saveFavoriteTagEntries(
    List<Map<String, dynamic>> entries,
  ) async {
    await _ensureInitialized();
    await _saveString(_favoriteTagsV2Key, jsonEncode(entries));
  }

  Future<List<Map<String, dynamic>>> getBrowsingHistory() =>
      _mutate(_readBrowsingHistory);

  Future<List<Map<String, dynamic>>> _readBrowsingHistory() async {
    await _ensureInitialized();
    return _readPosts(_browsingHistoryKey, '浏览历史');
  }

  Future<void> addBrowsingHistory(Map<String, dynamic> postJson) {
    final postId = postJson['id'];
    if (postId == null) return Future<void>.value();

    return _mutate(() async {
      final history = await _readBrowsingHistory();
      history.removeWhere((item) => item['id'] == postId);
      history.insert(0, {
        ...postJson,
        'viewed_at': DateTime.now().toIso8601String(),
      });

      await _saveBrowsingHistory(history.take(_maxBrowsingHistory).toList());
    });
  }

  Future<void> clearBrowsingHistory() {
    return _mutate(() async {
      await _ensureInitialized();
      await _removePreference(_browsingHistoryKey);
    });
  }

  Future<void> _saveBrowsingHistory(List<Map<String, dynamic>> history) async {
    await _ensureInitialized();
    await _saveString(_browsingHistoryKey, jsonEncode(history));
  }

  // ========== 分享简介缓存（有界内存 LRU，避免无限撑大 SharedPreferences） ==========

  String _legacyCommentaryKey(int postId) =>
      '${_prefix}post_commentary_$postId';

  /// 读取缓存的简介；优先命中会话内存 LRU，兼容读取旧版已持久化的条目。
  Future<String?> getCachedCommentary(int postId) => _mutate(() async {
    final memoryHit = _commentaryCache.remove(postId);
    if (memoryHit != null) {
      _commentaryCache[postId] = memoryHit;
      return memoryHit;
    }
    await _ensureInitialized();
    final legacy = _values[_legacyCommentaryKey(postId)];
    if (legacy is String) {
      _putCommentaryInMemory(postId, legacy);
      return legacy;
    }
    return null;
  });

  /// 保存简介到有界内存缓存，不再向 SharedPreferences 写入无淘汰的简介键。
  Future<void> setCachedCommentary(int postId, String intro) =>
      _mutate(() async {
        _putCommentaryInMemory(postId, intro);
      });

  void _putCommentaryInMemory(int postId, String intro) {
    _commentaryCache.remove(postId);
    _commentaryCache[postId] = intro;
    while (_commentaryCache.length > _maxCachedCommentaries) {
      _commentaryCache.remove(_commentaryCache.keys.first);
    }
  }

  /// 清空当前图源下的所有收藏（用于测试或重置）
  Future<void> clearAllFavorites() {
    return _mutate(() async {
      _commentaryCache.clear();
      await _ensureInitialized();
      await _removePreference(_favoritesKey);
      await _removePreference(_favoritePostsFullKey);
      await _removePreference(_favoriteTagsKey);
      await _removePreference(_favoriteTagsV2Key);
      await _removePreference(_browsingHistoryKey);
    });
  }
}
