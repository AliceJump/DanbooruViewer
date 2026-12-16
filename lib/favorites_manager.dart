import 'dart:collection';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

import 'booru_site.dart';
import 'storage/reliable_preferences.dart';
import 'tag_blocklist.dart';

class FavoritesDataException implements Exception {
  const FavoritesDataException(this.collection);
  final String collection;

  @override
  String toString() => '$collection数据无法读取，原始数据已保留。';
}

class LegacyFavoritesRecoveryException extends FavoritesDataException {
  const LegacyFavoritesRecoveryException() : super('旧版收藏');

  @override
  String toString() => '旧版收藏仅保存作品编号，缺少作品详情。原始编号已保留，可一键补全详情或先导出备份。';
}

class BackupImportSummary {
  final int importedPosts;
  final int importedTags;
  final int importedHistory;
  final int importedBlockedTags;

  const BackupImportSummary({
    required this.importedPosts,
    required this.importedTags,
    required this.importedHistory,
    required this.importedBlockedTags,
  });
}

class FavoritesManager {
  static const int _maxBrowsingHistory = 200;
  static const int _maxCachedCommentaries = 120;

  static const List<String> _postTextFields = [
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
  static const List<String> _postNumberFields = ['image_width', 'image_height'];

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

  FavoritesManager._internal(this.site) : _hasFixedPreferences = false;

  FavoritesManager.forTesting(
    SharedPreferences preferences, {
    this.site = BooruSite.danbooru,
  }) : _prefs = preferences,
       _hasFixedPreferences = true;

  final BooruSite site;
  final bool _hasFixedPreferences;
  SharedPreferences? _prefs;
  ReliablePreferences? _storage;
  Map<String, Object> _values = {};
  Future<void>? _mutationTail;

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
    final previous = _mutationTail ?? Future<void>.value();
    final result = previous.then((_) => action());
    // The caller receives the error through result; later writes must still run.
    // Clear the tail once idle so completed futures do not outlive a FakeAsync zone.
    late final Future<void> tail;
    tail = result.then<void>(
      (_) {
        if (identical(_mutationTail, tail)) _mutationTail = null;
      },
      onError: (Object error, StackTrace stackTrace) {
        if (identical(_mutationTail, tail)) _mutationTail = null;
      },
    );
    _mutationTail = tail;
    return result;
  }

  Future<void> _ensureInitialized() async {
    final prefs = _hasFixedPreferences
        ? _prefs!
        : await SharedPreferences.getInstance();
    if (!identical(prefs, _prefs)) {
      _prefs = prefs;
      _storage = ReliablePreferences.forInstance(prefs);
    } else {
      _storage ??= ReliablePreferences.forInstance(prefs);
    }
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

  static List<Map<String, dynamic>> _parseValidatedPosts(
    List<dynamic> values,
    String collection,
  ) {
    final posts = <Map<String, dynamic>>[];
    for (final item in values) {
      if (item is! Map ||
          item['id'] is! int ||
          _postTextFields.any(
            (key) => item[key] != null && item[key] is! String,
          ) ||
          _postNumberFields.any(
            (key) => item[key] != null && item[key] is! int,
          )) {
        throw FavoritesDataException(collection);
      }
      posts.add(Map<String, dynamic>.from(item));
    }
    return posts;
  }

  static List<Map<String, dynamic>> _parseValidatedTagEntriesV2(
    List<dynamic> decoded,
  ) {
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

  static List<Map<String, dynamic>> _parseValidatedLegacyTags(
    List<dynamic> decoded,
  ) {
    if (decoded.any((tag) => tag is! String || tag.trim().isEmpty)) {
      throw const FavoritesDataException('收藏标签');
    }
    return decoded
        .cast<String>()
        .map((tag) => <String, dynamic>{'tag': tag})
        .toList();
  }

  List<Map<String, dynamic>> _readPosts(String key, String collection) {
    final values = _readList(key, collection);
    return _parseValidatedPosts(values, collection);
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

  /// Imports a backup JSON exported by [exportBackupJson], either merging with
  /// existing collections ([merge] = true) or replacing them ([merge] = false).
  /// Validates every supplied collection before mutating persistent storage.
  Future<BackupImportSummary> importBackupJson(
    String rawJson, {
    bool merge = true,
    TagBlocklist? blocklist,
  }) => _mutate(() async {
    await _ensureInitialized();
    _values = await _storage!.readAll(refresh: true);

    final Object? root;
    try {
      root = jsonDecode(rawJson);
    } catch (_) {
      throw const FormatException('备份内容不是有效的 JSON，请检查后重试。');
    }
    if (root is! Map ||
        root['format'] != 'danbooru-viewer-raw-backup' ||
        root['values'] is! Map) {
      throw const FormatException('无法识别备份格式，请使用本应用导出的备份 JSON。');
    }

    final incomingValues = Map<String, dynamic>.from(root['values'] as Map);

    List<dynamic> decodeJsonArray(String key, String label) {
      final raw = incomingValues[key];
      if (raw == null) return const [];
      if (raw is! String) {
        throw FormatException('备份中的 $label 字段不是有效文本，无法自动导入。');
      }
      final Object? parsed;
      try {
        parsed = jsonDecode(raw);
      } catch (_) {
        throw FormatException('备份中的 $label JSON 已损坏，请先手工修复后再导入。');
      }
      if (parsed is! List) {
        throw FormatException('备份中的 $label 不是数组格式。');
      }
      return parsed;
    }

    // Parse and validate every site's data completely before writing anything.
    final parsedSites =
        <
          BooruSite,
          ({
            bool hasPostsFull,
            List<Map<String, dynamic>> postsFull,
            bool hasLegacyIds,
            List<int> legacyIds,
            bool hasTags,
            List<Map<String, dynamic>> tags,
            bool hasHistory,
            List<Map<String, dynamic>> history,
          })
        >{};

    for (final targetSite in BooruSite.values) {
      final prefix = targetSite == BooruSite.danbooru
          ? ''
          : '${targetSite.id}_';
      final fullKey = '${prefix}favorite_posts_full';
      final idsKey = '${prefix}favorite_posts';
      final tagsV2Key = '${prefix}favorite_tags_v2';
      final tagsV1Key = '${prefix}favorite_tags';
      final histKey = '${prefix}browsing_history_posts';

      final hasFull = incomingValues.containsKey(fullKey);
      final postsFull = hasFull
          ? _parseValidatedPosts(
              decodeJsonArray(fullKey, '${targetSite.displayName} 收藏图片'),
              '${targetSite.displayName} 收藏图片',
            )
          : <Map<String, dynamic>>[];

      final hasLegacyIds = !hasFull && incomingValues.containsKey(idsKey);
      final legacyIds = <int>[];
      if (hasLegacyIds) {
        final arr = decodeJsonArray(idsKey, '${targetSite.displayName} 收藏编号');
        if (arr.any((id) => id is! int)) {
          throw FormatException('备份中的 ${targetSite.displayName} 收藏编号格式无效。');
        }
        legacyIds.addAll(arr.cast<int>());
      }

      final hasTagsV2 = incomingValues.containsKey(tagsV2Key);
      final hasTagsV1 = !hasTagsV2 && incomingValues.containsKey(tagsV1Key);
      final tags = hasTagsV2
          ? _parseValidatedTagEntriesV2(
              decodeJsonArray(tagsV2Key, '${targetSite.displayName} 收藏标签'),
            )
          : hasTagsV1
          ? _parseValidatedLegacyTags(
              decodeJsonArray(tagsV1Key, '${targetSite.displayName} 收藏标签'),
            )
          : <Map<String, dynamic>>[];

      final hasHist = incomingValues.containsKey(histKey);
      final history = hasHist
          ? _parseValidatedPosts(
              decodeJsonArray(histKey, '${targetSite.displayName} 浏览历史'),
              '${targetSite.displayName} 浏览历史',
            )
          : <Map<String, dynamic>>[];

      parsedSites[targetSite] = (
        hasPostsFull: hasFull,
        postsFull: postsFull,
        hasLegacyIds: hasLegacyIds,
        legacyIds: legacyIds,
        hasTags: hasTagsV2 || hasTagsV1,
        tags: tags,
        hasHistory: hasHist,
        history: history,
      );
    }

    // Validate optional tag blocklist entry before writing.
    bool? blocklistEnabled;
    List<String>? blocklistTags;
    if (incomingValues.containsKey(TagBlocklist.storageKey)) {
      final rawBlock = incomingValues[TagBlocklist.storageKey];
      if (rawBlock is! String) {
        throw const FormatException('备份中的标签屏蔽数据格式无效。');
      }
      final Object? parsedBlock;
      try {
        parsedBlock = jsonDecode(rawBlock);
      } catch (_) {
        throw const FormatException('备份中的标签屏蔽 JSON 已损坏。');
      }
      if (parsedBlock is! Map ||
          parsedBlock['enabled'] is! bool ||
          parsedBlock['tags'] is! List ||
          (parsedBlock['tags'] as List).any((item) => item is! String)) {
        throw const FormatException('备份中的标签屏蔽结构无效。');
      }
      blocklistEnabled = parsedBlock['enabled'] as bool;
      blocklistTags = (parsedBlock['tags'] as List)
          .cast<String>()
          .map(TagBlocklist.canonicalTag)
          .where((tag) => tag.isNotEmpty)
          .toSet()
          .toList();
    }

    var totalPosts = 0;
    var totalTags = 0;
    var totalHistory = 0;

    for (final entry in parsedSites.entries) {
      final targetSite = entry.key;
      final incoming = entry.value;
      final prefix = targetSite == BooruSite.danbooru
          ? ''
          : '${targetSite.id}_';
      final fullKey = '${prefix}favorite_posts_full';
      final idsKey = '${prefix}favorite_posts';
      final tagsV2Key = '${prefix}favorite_tags_v2';
      final tagsV1Key = '${prefix}favorite_tags';
      final histKey = '${prefix}browsing_history_posts';

      if (merge) {
        if (incoming.hasPostsFull && incoming.postsFull.isNotEmpty) {
          final existing = _values.containsKey(fullKey)
              ? _readPosts(fullKey, '收藏图片')
              : <Map<String, dynamic>>[];
          final seen = existing.map((item) => item['id'] as int).toSet();
          final merged = [
            ...existing,
            for (final post in incoming.postsFull)
              if (seen.add(post['id'] as int)) post,
          ];
          await _saveString(fullKey, jsonEncode(merged));
          await _saveString(
            idsKey,
            jsonEncode(merged.map((e) => e['id'] as int).toList()),
          );
          totalPosts += incoming.postsFull.length;
        } else if (incoming.hasLegacyIds &&
            incoming.legacyIds.isNotEmpty &&
            !_values.containsKey(fullKey)) {
          final existingIds = _values.containsKey(idsKey)
              ? _readList(idsKey, '收藏编号').cast<int>()
              : <int>[];
          final mergedIds = <int>{
            ...existingIds,
            ...incoming.legacyIds,
          }.toList();
          await _saveString(idsKey, jsonEncode(mergedIds));
          totalPosts += incoming.legacyIds.length;
        }

        if (incoming.hasTags && incoming.tags.isNotEmpty) {
          final existingTags = _values.containsKey(tagsV2Key)
              ? _parseValidatedTagEntriesV2(_readList(tagsV2Key, '收藏标签'))
              : _values.containsKey(tagsV1Key)
              ? _parseValidatedLegacyTags(_readList(tagsV1Key, '收藏标签'))
              : <Map<String, dynamic>>[];
          final byTag = <String, Map<String, dynamic>>{
            for (final item in existingTags) item['tag'] as String: item,
          };
          for (final item in incoming.tags) {
            final tag = item['tag'] as String;
            final current = byTag[tag];
            if (current == null) {
              byTag[tag] = item;
            } else if (current['category'] == null &&
                item['category'] != null) {
              byTag[tag] = {...current, 'category': item['category']};
            }
          }
          await _saveString(tagsV2Key, jsonEncode(byTag.values.toList()));
          totalTags += incoming.tags.length;
        }

        if (incoming.hasHistory && incoming.history.isNotEmpty) {
          final existingHist = _values.containsKey(histKey)
              ? _readPosts(histKey, '浏览历史')
              : <Map<String, dynamic>>[];
          final seen = existingHist.map((item) => item['id'] as int).toSet();
          final mergedHist = [
            ...existingHist,
            for (final post in incoming.history)
              if (seen.add(post['id'] as int)) post,
          ].take(_maxBrowsingHistory).toList();
          await _saveString(histKey, jsonEncode(mergedHist));
          totalHistory += incoming.history.length;
        }
      } else {
        if (incoming.hasPostsFull) {
          await _saveString(fullKey, jsonEncode(incoming.postsFull));
          await _saveString(
            idsKey,
            jsonEncode(incoming.postsFull.map((e) => e['id'] as int).toList()),
          );
          totalPosts += incoming.postsFull.length;
        } else if (incoming.hasLegacyIds) {
          await _removePreference(fullKey);
          await _saveString(idsKey, jsonEncode(incoming.legacyIds));
          totalPosts += incoming.legacyIds.length;
        } else {
          await _removePreference(fullKey);
          await _removePreference(idsKey);
        }

        if (incoming.hasTags) {
          await _saveString(tagsV2Key, jsonEncode(incoming.tags));
          await _removePreference(tagsV1Key);
          totalTags += incoming.tags.length;
        } else {
          await _removePreference(tagsV2Key);
          await _removePreference(tagsV1Key);
        }

        if (incoming.hasHistory) {
          final bounded = incoming.history.take(_maxBrowsingHistory).toList();
          await _saveString(histKey, jsonEncode(bounded));
          totalHistory += bounded.length;
        } else {
          await _removePreference(histKey);
        }
      }
    }

    var importedBlocked = 0;
    if (blocklistTags != null) {
      final targetBlocklist = blocklist ?? TagBlocklist.instance;
      await targetBlocklist.initialize();
      if (merge) {
        final added = await targetBlocklist.addTags(
          blocklistTags,
          enableFiltering: blocklistEnabled == true || targetBlocklist.enabled,
        );
        importedBlocked = added.length;
      } else {
        final existing = targetBlocklist.tags.toList();
        if (existing.isNotEmpty) {
          await targetBlocklist.removeTags(existing);
        }
        if (blocklistTags.isNotEmpty) {
          await targetBlocklist.addTags(
            blocklistTags,
            enableFiltering: blocklistEnabled ?? true,
          );
        }
        await targetBlocklist.setEnabled(blocklistEnabled ?? false);
        importedBlocked = blocklistTags.length;
      }
    }

    _values = await _storage!.readAll(refresh: true);
    if (!identical(this, _danbooruInstance) &&
        _danbooruInstance._storage != null) {
      _danbooruInstance._values = _values;
    }
    if (!identical(this, _yandereInstance) &&
        _yandereInstance._storage != null) {
      _yandereInstance._values = _values;
    }

    return BackupImportSummary(
      importedPosts: totalPosts,
      importedTags: totalTags,
      importedHistory: totalHistory,
      importedBlockedTags: importedBlocked,
    );
  });

  /// Upgrades a legacy ID-only favorites list into full post records using
  /// [fetchByIds], preserving the original favorite order and keeping placeholder
  /// records for any post no longer returned by the server.
  Future<int> hydrateLegacyFavorites(
    Future<List<Map<String, dynamic>>> Function(List<int> ids) fetchByIds,
  ) => _mutate(() async {
    await _ensureInitialized();
    if (_values.containsKey(_favoritePostsFullKey)) {
      return _readPosts(_favoritePostsFullKey, '收藏图片').length;
    }
    final ids = await _readFavoritePostIds();
    if (ids.isEmpty) return 0;

    final fetchedById = <int, Map<String, dynamic>>{};
    for (var start = 0; start < ids.length; start += 40) {
      final end = start + 40 < ids.length ? start + 40 : ids.length;
      final chunk = ids.sublist(start, end);
      final fetched = await fetchByIds(chunk);
      for (final item in fetched) {
        final id = item['id'];
        if (id is int) {
          fetchedById[id] = Map<String, dynamic>.from(item);
        }
      }
    }

    final hydrated = <Map<String, dynamic>>[
      for (final id in ids)
        fetchedById[id] ??
            <String, dynamic>{'id': id, 'rating': '', 'tag_string': ''},
    ];
    await _saveFavorites(hydrated);
    return hydrated.length;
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

  /// 按指定索引恢复已移除的收藏（用于撤销操作）
  Future<void> restoreFavoritePost(
    Map<String, dynamic> postJson, {
    int index = 0,
  }) {
    final postId = postJson['id'];
    if (postId is! int) return Future<void>.value();

    return _mutate(() async {
      final fullFavorites = await _readFavoritePostsFull();
      fullFavorites.removeWhere((item) => item['id'] == postId);
      final target = index.clamp(0, fullFavorites.length);
      fullFavorites.insert(target, Map<String, dynamic>.from(postJson));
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
      return _parseValidatedTagEntriesV2(decoded);
    }

    // 旧格式：纯字符串列表，迁移为带分类条目（category 由调用方补全）
    if (!_values.containsKey(_favoriteTagsKey)) return [];
    final decoded = _readList(_favoriteTagsKey, '收藏标签');
    final entries = _parseValidatedLegacyTags(decoded);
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

  /// 按指定位置恢复收藏标签（用于撤销）
  Future<void> restoreFavoriteTag(String tag, {int? category, int index = 0}) {
    return _mutate(() async {
      final entries = await _readFavoriteTagEntries();
      entries.removeWhere((e) => e['tag'] == tag);
      final target = index.clamp(0, entries.length);
      entries.insert(target, {
        'tag': tag,
        if (category != null) 'category': category,
      });
      await _saveFavoriteTagEntries(entries);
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

  /// 恢复已清空的浏览历史快照（用于撤销）
  Future<void> restoreBrowsingHistory(List<Map<String, dynamic>> snapshot) {
    return _mutate(() async {
      final validated = _parseValidatedPosts(snapshot, '浏览历史');
      if (validated.isEmpty) return;
      final existing = await _readBrowsingHistory();
      final seen = existing.map((item) => item['id'] as int).toSet();
      final merged = [
        ...existing,
        for (final item in validated)
          if (seen.add(item['id'] as int)) item,
      ].take(_maxBrowsingHistory).toList();
      await _saveBrowsingHistory(merged);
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
  Future<String> setCachedCommentary(int postId, String intro) =>
      _mutate(() async {
        _putCommentaryInMemory(postId, intro);
        return intro;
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
