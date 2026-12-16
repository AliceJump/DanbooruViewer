import 'completion_normalization.dart';
import 'tag_script.dart';

class SearchCompletionSuggestion {
  final String value;
  final String insertValue;
  final String source;
  final int score;
  final int? category;

  const SearchCompletionSuggestion({
    required this.value,
    required this.insertValue,
    required this.source,
    required this.score,
    this.category,
  });

  factory SearchCompletionSuggestion.fromJson(Map<String, dynamic> json) {
    return SearchCompletionSuggestion(
      value: json['value'] as String? ?? json['v'] as String? ?? '',
      insertValue:
          json['insert_value'] as String? ??
          json['i'] as String? ??
          json['value'] as String? ??
          json['v'] as String? ??
          '',
      source: json['source'] as String? ?? json['s'] as String? ?? '',
      score: json['score'] as int? ?? json['r'] as int? ?? 0,
      category: json['category'] as int? ?? json['c'] as int?,
    );
  }
}

class CompletionTagInfo {
  final String label;
  final String? zhLabel;
  final String? jaLabel;
  final int? category;
  final int? postCount;

  const CompletionTagInfo({
    required this.label,
    this.zhLabel,
    this.jaLabel,
    this.category,
    this.postCount,
  });

  String? get _effectiveZhLabel {
    if (zhLabel != null && zhLabel!.trim().isNotEmpty) return zhLabel;
    if (classifyTagScript(label) == TagScript.chinese) return label;
    return null;
  }

  String? get _effectiveJaLabel {
    if (jaLabel != null && jaLabel!.trim().isNotEmpty) return jaLabel;
    if (classifyTagScript(label) == TagScript.japanese) return label;
    return null;
  }

  String? get _effectiveOtherNonAscii {
    final script = classifyTagScript(label);
    if (script != TagScript.english &&
        script != TagScript.chinese &&
        script != TagScript.japanese) {
      return label;
    }
    return null;
  }

  /// Resolves the display text for [rawTag] according to [mode].
  String resolveLabel(
    String rawTag, [
    TagDisplayMode mode = TagDisplayMode.zhThenJa,
  ]) {
    final zh = _effectiveZhLabel;
    final ja = _effectiveJaLabel;
    final other = _effectiveOtherNonAscii;
    switch (mode) {
      case TagDisplayMode.englishOnly:
        return rawTag;
      case TagDisplayMode.zhOnly:
        return zh ?? rawTag;
      case TagDisplayMode.zhThenJa:
        return zh ?? ja ?? other ?? (label.isNotEmpty ? label : rawTag);
      case TagDisplayMode.jaThenZh:
        return ja ?? zh ?? other ?? (label.isNotEmpty ? label : rawTag);
      case TagDisplayMode.bilingual:
        final localized = zh ?? ja ?? other;
        if (localized == null ||
            localized.trim().isEmpty ||
            normalizeCompletionKey(localized.trim()) ==
                normalizeCompletionKey(rawTag.trim())) {
          return rawTag;
        }
        return '$localized · $rawTag';
    }
  }
}
