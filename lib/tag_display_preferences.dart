import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'tag_script.dart';

export 'tag_script.dart';

/// Persistent store for user-selected Booru tag display language mode.
class TagDisplayPreferences extends ChangeNotifier {
  static const String storageKey = 'tag_display_mode_v1';
  static final TagDisplayPreferences instance = TagDisplayPreferences();

  TagDisplayPreferences({
    Future<SharedPreferences> Function()? loadPreferences,
    TagDisplayMode initialMode = TagDisplayMode.zhThenJa,
  }) : _loadPreferences = loadPreferences ?? SharedPreferences.getInstance,
       _mode = initialMode;

  final Future<SharedPreferences> Function() _loadPreferences;
  TagDisplayMode _mode;
  bool _loaded = false;
  Future<void>? _initializing;

  TagDisplayMode get mode => _mode;
  bool get loaded => _loaded;

  Future<void> initialize() => _initializing ??= _load();

  Future<void> _load() async {
    try {
      final prefs = await _loadPreferences();
      final saved = prefs.getString(storageKey);
      final resolved = TagDisplayMode.fromId(saved);
      _loaded = true;
      if (resolved != _mode) {
        _mode = resolved;
        notifyListeners();
      }
    } catch (_) {
      _loaded = true;
    }
  }

  Future<void> setMode(TagDisplayMode nextMode) async {
    if (_mode == nextMode && _loaded) return;
    _mode = nextMode;
    _loaded = true;
    notifyListeners();
    try {
      final prefs = await _loadPreferences();
      await prefs.setString(storageKey, nextMode.id);
    } catch (_) {
      // Keep the active session preference even if disk persistence is busy.
    }
  }
}

class TagDisplayScope extends InheritedNotifier<TagDisplayPreferences> {
  const TagDisplayScope({
    super.key,
    required TagDisplayPreferences preferences,
    required super.child,
  }) : super(notifier: preferences);

  static TagDisplayPreferences of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<TagDisplayScope>();
    return scope?.notifier ?? TagDisplayPreferences.instance;
  }

  static TagDisplayPreferences readOf(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<TagDisplayScope>();
    return scope?.notifier ?? TagDisplayPreferences.instance;
  }
}
