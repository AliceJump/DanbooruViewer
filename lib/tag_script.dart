import 'completion_normalization.dart';

/// Unicode script classification for Booru tag display aliases.
enum TagScript { english, chinese, japanese, korean, other }

/// User-selectable tag localization preference.
enum TagDisplayMode {
  zhThenJa(
    id: 'zh_then_ja',
    title: '中文优先（中文 → 日文 → 英文）',
    subtitle: '优先显示中文译名；暂无中文时保留日文原名，其次英文',
  ),
  bilingual(
    id: 'bilingual',
    title: '双语对照（译名 · 原标签）',
    subtitle: '同时展示中/日译名与原始英文标签，方便记忆真实标签',
  ),
  jaThenZh(
    id: 'ja_then_zh',
    title: '日文优先（日文 → 中文 → 英文）',
    subtitle: '优先显示 Pixiv / 日文标签名，无日文时显示中文或英文',
  ),
  zhOnly(id: 'zh_only', title: '仅限中文（无中文则英文）', subtitle: '只显示中文译名，不显示日文假名别名'),
  englishOnly(id: 'english_only', title: '原始英文', subtitle: '始终显示站点原始英文下划线标签');

  const TagDisplayMode({
    required this.id,
    required this.title,
    required this.subtitle,
  });

  final String id;
  final String title;
  final String subtitle;

  static TagDisplayMode fromId(String? id) {
    for (final mode in TagDisplayMode.values) {
      if (mode.id == id) return mode;
    }
    return TagDisplayMode.zhThenJa;
  }
}

/// Strictly Japanese-exclusive Shinjitai / Kokuji code points that do not
/// appear in Simplified or Traditional Chinese orthography.
const Set<int> _japaneseExclusiveKanji = {
  0x9AEA, // 髪
  0x9ED2, // 黒
  0x9854, // 顔
  0x7D75, // 絵
  0x5263, // 剣
  0x6D99, // 涙
  0x7363, // 獣
  0x60AA, // 悪
  0x685C, // 桜
  0x6C17, // 気
  0x697D, // 楽
  0x6226, // 戦
  0x9244, // 鉄
  0x99C5, // 駅
  0x8AAD, // 読
  0x8A33, // 訳
  0x6B6F, // 歯
  0x6B73, // 歳
  0x767A, // 発
  0x5909, // 変
  0x8FBC, // 込
  0x55B0, // 喰
  0x50CD, // 働
  0x5CE0, // 峠
  0x67A0, // 枠
  0x59EB, // 姫
  0x69D8, // 様
  0x59C9, // 姉
  0x6B69, // 歩
  0x6C37, // 氷
  0x623B, // 戻
  0x629C, // 抜
  0x63FA, // 揺
  0x6483, // 撃
  0x6CA2, // 沢
  0x6E80, // 満
  0x713C, // 焼
  0x7573, // 畳
  0x7815, // 砕
  0x7DD1, // 緑
  0x7E01, // 縁
  0x7E26, // 縦
  0x8276, // 艶
  0x85AC, // 薬
  0x8EE2, // 転
  0x8EFD, // 軽
  0x982C, // 頬
};

bool _isHiraganaOrKatakana(int rune) =>
    (rune >= 0x3040 && rune <= 0x309F) || // Hiragana
    (rune >= 0x30A0 && rune <= 0x30FF) || // Katakana + ー (0x30FC)
    (rune >= 0x31F0 && rune <= 0x31FF) || // Katakana phonetic extensions
    (rune >= 0xFF65 && rune <= 0xFF9F) || // Halfwidth Katakana
    rune == 0x3005; // 々 iteration mark

bool _isHangul(int rune) =>
    (rune >= 0xAC00 && rune <= 0xD7AF) ||
    (rune >= 0x1100 && rune <= 0x11FF) ||
    (rune >= 0x3130 && rune <= 0x318F);

bool _isCjkIdeograph(int rune) =>
    (rune >= 0x4E00 && rune <= 0x9FFF) ||
    (rune >= 0x3400 && rune <= 0x4DBF) ||
    (rune >= 0x20000 && rune <= 0x2CEAF) ||
    (rune >= 0xF900 && rune <= 0xFAFF);

/// Classifies a display candidate into English, Chinese, Japanese, Korean, or
/// other non-ASCII scripts without requiring dictionary tables.
TagScript classifyTagScript(String value) {
  final trimmed = value.trim();
  if (trimmed.isEmpty) return TagScript.english;

  var hasNonAscii = false;
  var hasCjkIdeograph = false;
  var hasJapaneseMarker = false;
  var hasHangul = false;

  for (final rune in trimmed.runes) {
    if (rune <= 0x7F) continue;
    hasNonAscii = true;
    if (_isHangul(rune)) {
      hasHangul = true;
    } else if (_isHiraganaOrKatakana(rune) ||
        _japaneseExclusiveKanji.contains(rune)) {
      hasJapaneseMarker = true;
    } else if (_isCjkIdeograph(rune)) {
      hasCjkIdeograph = true;
    }
  }

  if (!hasNonAscii) return TagScript.english;
  if (hasHangul) return TagScript.korean;
  if (hasJapaneseMarker) return TagScript.japanese;
  if (hasCjkIdeograph) return TagScript.chinese;
  return TagScript.other;
}

/// Formats a non-negative Booru tag post count into compact human-readable text.
String? formatCompletionPostCount(int score, {String? source}) {
  if (score <= 0) return null;
  if (score <= 100 && (source == 'wiki_other_name' || source == 'alias')) {
    return null;
  }
  if (score >= 10000) {
    final wan = score / 10000.0;
    final formatted = wan >= 100
        ? wan.round().toString()
        : wan.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
    return '$formatted万 作品';
  }
  return '$score 作品';
}

/// Builds a clean user-facing subtitle for a search completion suggestion.
String? formatCompletionSubtitle({
  required String displayValue,
  required String insertValue,
  required int score,
  String? source,
}) {
  final differentCanonical =
      normalizeCompletionKey(displayValue.trim()) !=
      normalizeCompletionKey(insertValue.trim());
  final countText = formatCompletionPostCount(score, source: source);
  if (differentCanonical && countText != null) {
    return '$insertValue · $countText';
  }
  if (differentCanonical) {
    return insertValue;
  }
  return countText;
}
