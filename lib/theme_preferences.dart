import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persistent store for the user-selected light/dark appearance.
class ThemePreferences extends ChangeNotifier {
  static const String storageKey = 'theme_mode_v1';
  static final ThemePreferences instance = ThemePreferences();

  ThemePreferences({
    Future<SharedPreferences> Function()? loadPreferences,
    ThemeMode initialMode = ThemeMode.system,
  }) : _loadPreferences = loadPreferences ?? SharedPreferences.getInstance,
       _mode = initialMode;

  final Future<SharedPreferences> Function() _loadPreferences;
  ThemeMode _mode;
  bool _loaded = false;
  Future<void>? _initializing;

  ThemeMode get mode => _mode;

  Future<void> initialize() => _initializing ??= _load();

  Future<void> _load() async {
    try {
      final prefs = await _loadPreferences();
      final saved = prefs.getString(storageKey);
      final resolved = ThemeMode.values.firstWhere(
        (mode) => mode.name == saved,
        orElse: () => ThemeMode.system,
      );
      _loaded = true;
      if (resolved != _mode) {
        _mode = resolved;
        notifyListeners();
      }
    } catch (_) {
      _loaded = true;
    }
  }

  Future<void> setMode(ThemeMode nextMode) async {
    if (_mode == nextMode && _loaded) return;
    _mode = nextMode;
    _loaded = true;
    notifyListeners();
    try {
      final prefs = await _loadPreferences();
      await prefs.setString(storageKey, nextMode.name);
    } catch (_) {
      // Keep the active session preference even if disk persistence is busy.
    }
  }
}

extension ThemeModeLabels on ThemeMode {
  String get title => switch (this) {
    ThemeMode.system => '跟随系统',
    ThemeMode.light => '浅色',
    ThemeMode.dark => '深色',
  };

  String get subtitle => switch (this) {
    ThemeMode.system => '随设备的深色模式设置自动切换',
    ThemeMode.light => '始终使用浅色界面',
    ThemeMode.dark => '始终使用深色界面，适合夜间浏览',
  };

  IconData get icon => switch (this) {
    ThemeMode.system => Icons.brightness_auto_outlined,
    ThemeMode.light => Icons.light_mode_outlined,
    ThemeMode.dark => Icons.dark_mode_outlined,
  };
}
