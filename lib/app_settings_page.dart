import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_theme.dart';
import 'backup_io.dart';
import 'booru_site.dart';
import 'favorites_manager.dart';
import 'network/app_network_service.dart';
import 'network/network_settings_page.dart';
import 'tag_blocklist.dart';
import 'tag_blocklist_page.dart';
import 'tag_display_preferences.dart';
import 'theme_preferences.dart';

Future<void> copyCollectionBackup(
  BuildContext context, {
  FavoritesManager? manager,
}) async {
  try {
    final backup = await (manager ?? FavoritesManager()).exportBackupJson();
    await Clipboard.setData(ClipboardData(text: backup));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制收藏、历史和屏蔽设置的原始备份，可粘贴到文本文件保存。')),
    );
  } catch (_) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('备份未能复制，请重试。原始数据未更改。')));
  }
}

Future<void> exportCollectionBackupFile(
  BuildContext context, {
  FavoritesManager? manager,
}) async {
  try {
    final backup = await (manager ?? FavoritesManager()).exportBackupJson();
    final destination = await exportBackupFile(backup);
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('备份文件已导出：$destination')));
  } catch (_) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('备份文件未能导出，可尝试复制备份到剪贴板。')));
  }
}

Future<bool> hydrateLegacyFavoritesWithFeedback(
  BuildContext context, {
  required FavoritesManager manager,
  required BooruSite site,
  AppNetworkService? networkService,
}) async {
  final net = networkService ?? AppNetworkService.instance;
  try {
    final count = await manager.hydrateLegacyFavorites((ids) async {
      if (site == BooruSite.danbooru) {
        final uri = site.buildPostsUri(
          tags: 'id:${ids.join(",")}',
          page: 1,
          limit: ids.length.clamp(1, 100),
        );
        final response = await net.get(uri);
        if (response.statusCode != 200) {
          throw NetworkException(
            NetworkErrorKind.http,
            '服务器返回 HTTP ${response.statusCode}',
            statusCode: response.statusCode,
          );
        }
        return site.parsePosts(response.body).map((p) => p.toJson()).toList();
      }
      final results = <Map<String, dynamic>>[];
      for (final id in ids) {
        final uri = site.buildPostsUri(tags: 'id:$id', page: 1, limit: 1);
        final response = await net.get(uri);
        if (response.statusCode == 200) {
          results.addAll(site.parsePosts(response.body).map((p) => p.toJson()));
        }
      }
      return results;
    });
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('已补全 $count 项旧版收藏的作品详情')));
    }
    return true;
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '补全旧版收藏详情失败：${error is NetworkException ? error.message : "请检查网络后重试"}',
          ),
        ),
      );
    }
    return false;
  }
}

Future<bool> showImportCollectionBackupDialog(
  BuildContext context, {
  FavoritesManager? manager,
  TagBlocklist? blocklist,
}) async {
  final result = await showDialog<BackupImportSummary>(
    context: context,
    builder: (dialogContext) => _BackupImportDialog(
      manager: manager ?? FavoritesManager(),
      blocklist: blocklist ?? TagBlocklistScope.of(context),
    ),
  );
  if (result != null && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '备份已导入：作品 ${result.importedPosts} 项 · 标签 ${result.importedTags} 个 · 历史 ${result.importedHistory} 条',
        ),
      ),
    );
    return true;
  }
  return false;
}

class _BackupImportDialog extends StatefulWidget {
  const _BackupImportDialog({required this.manager, required this.blocklist});

  final FavoritesManager manager;
  final TagBlocklist blocklist;

  @override
  State<_BackupImportDialog> createState() => _BackupImportDialogState();
}

class _BackupImportDialogState extends State<_BackupImportDialog> {
  final TextEditingController _jsonController = TextEditingController();
  final TextEditingController _pathController = TextEditingController();
  bool _merge = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _jsonController.dispose();
    _pathController.dispose();
    super.dispose();
  }

  Future<void> _pasteFromClipboard() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text?.trim() ?? '';
      if (!mounted) return;
      if (text.isEmpty) {
        setState(() => _error = '剪贴板中没有可用的文本内容。');
        return;
      }
      setState(() {
        _jsonController.text = text;
        _error = null;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _error = '无法读取剪贴板，请直接粘贴到下方输入框。');
      }
    }
  }

  Future<void> _loadFromPath() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final content = await readBackupFileFromPath(_pathController.text);
      if (!mounted) return;
      setState(() {
        _jsonController.text = content;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is FormatException ? error.message : '读取备份文件失败。';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit() async {
    var payload = _jsonController.text.trim();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (payload.isEmpty &&
          supportsLocalBackupFilePath &&
          _pathController.text.trim().isNotEmpty) {
        payload = await readBackupFileFromPath(_pathController.text);
      }
      if (payload.isEmpty) {
        throw const FormatException('请先粘贴备份 JSON 或读取本地备份文件。');
      }
      final summary = await widget.manager.importBackupJson(
        payload,
        merge: _merge,
        blocklist: widget.blocklist,
      );
      if (!mounted) return;
      Navigator.pop(context, summary);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is FormatException
            ? error.message
            : error is FavoritesDataException
            ? error.toString()
            : '备份未能导入，原有收藏与设置保持不变。';
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AlertDialog(
      scrollable: true,
      title: const Text('导入 / 恢复收藏备份'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment<bool>(
                  value: true,
                  icon: Icon(Icons.merge_type),
                  label: Text('合并导入'),
                ),
                ButtonSegment<bool>(
                  value: false,
                  icon: Icon(Icons.restore),
                  label: Text('覆盖恢复'),
                ),
              ],
              selected: {_merge},
              onSelectionChanged: _busy
                  ? null
                  : (selection) => setState(() => _merge = selection.first),
            ),
            const SizedBox(height: 8),
            Text(
              _merge
                  ? '保留现有双图源收藏、历史与屏蔽词，并合并备份中的新增条目。'
                  : '用备份内容完全替换当前的双图源收藏、历史与屏蔽设置。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (supportsLocalBackupFilePath) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _pathController,
                      enabled: !_busy,
                      decoration: const InputDecoration(
                        labelText: '本地备份文件路径（可选）',
                        hintText: '例如：D:/Downloads/danbooru_viewer_backup.json',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: _busy ? null : _loadFromPath,
                    child: const Text('读取'),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _busy ? null : _pasteFromClipboard,
                icon: const Icon(Icons.content_paste, size: 18),
                label: const Text('从剪贴板粘贴备份'),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _jsonController,
              enabled: !_busy,
              minLines: 4,
              maxLines: 8,
              decoration: const InputDecoration(
                labelText: '备份 JSON 内容',
                hintText: '{"format": "danbooru-viewer-raw-backup", ...}',
                alignLabelWithHint: true,
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  _error!,
                  style: TextStyle(color: scheme.onErrorContainer),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Text(_busy ? '正在导入…' : (_merge ? '合并导入' : '覆盖恢复')),
        ),
      ],
    );
  }
}

class AppSettingsPage extends StatelessWidget {
  const AppSettingsPage({
    super.key,
    this.blocklist,
    this.tagDisplayPreferences,
    this.themePreferences,
    this.site = BooruSite.danbooru,
  });

  final TagBlocklist? blocklist;
  final TagDisplayPreferences? tagDisplayPreferences;
  final ThemePreferences? themePreferences;
  final BooruSite site;

  void _showChoiceSheet<T>(
    BuildContext context, {
    required String title,
    required List<T> values,
    required T selected,
    required String Function(T) titleOf,
    required String Function(T) subtitleOf,
    required ValueChanged<T> onSelected,
  }) {
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Text(
                  title,
                  style: Theme.of(sheetContext).textTheme.titleMedium,
                ),
              ),
              RadioGroup<T>(
                groupValue: selected,
                onChanged: (value) {
                  if (value != null) onSelected(value);
                  Navigator.pop(sheetContext);
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final value in values)
                      RadioListTile<T>(
                        value: value,
                        title: Text(titleOf(value)),
                        subtitle: Text(subtitleOf(value)),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = blocklist ?? TagBlocklistScope.of(context);
    final displayPrefs = tagDisplayPreferences ?? TagDisplayScope.of(context);
    final themePrefs = themePreferences ?? ThemePreferences.instance;
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.xs,
                AppSpacing.md,
                AppSpacing.xl,
              ),
              children: [
                _SettingsSection(
                  title: '外观与标签',
                  children: [
                    ListenableBuilder(
                      listenable: themePrefs,
                      builder: (context, _) => ListTile(
                        key: const ValueKey('theme_mode_tile'),
                        leading: Icon(themePrefs.mode.icon),
                        title: const Text('外观主题'),
                        subtitle: Text(themePrefs.mode.title),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _showChoiceSheet<ThemeMode>(
                          context,
                          title: '外观主题',
                          values: ThemeMode.values,
                          selected: themePrefs.mode,
                          titleOf: (mode) => mode.title,
                          subtitleOf: (mode) => mode.subtitle,
                          onSelected: themePrefs.setMode,
                        ),
                      ),
                    ),
                    AnimatedBuilder(
                      animation: displayPrefs,
                      builder: (context, _) => ListTile(
                        key: const ValueKey('tag_display_mode_tile'),
                        leading: const Icon(Icons.translate),
                        title: const Text('标签显示语言'),
                        subtitle: Text(displayPrefs.mode.title),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _showChoiceSheet<TagDisplayMode>(
                          context,
                          title: '标签显示语言',
                          values: TagDisplayMode.values,
                          selected: displayPrefs.mode,
                          titleOf: (mode) => mode.title,
                          subtitleOf: (mode) => mode.subtitle,
                          onSelected: displayPrefs.setMode,
                        ),
                      ),
                    ),
                    AnimatedBuilder(
                      animation: store,
                      builder: (context, _) => ListTile(
                        leading: const Icon(Icons.block),
                        title: const Text('标签屏蔽'),
                        subtitle: Text(
                          store.loadError != null
                              ? '读取失败，原始数据已保留'
                              : '${store.tags.length} 个标签 · ${store.enabled ? '已启用' : '已关闭'}',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.push<void>(
                          context,
                          MaterialPageRoute(
                            builder: (_) => TagBlocklistPage(blocklist: store),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                _SettingsSection(
                  title: '网络',
                  children: [
                    ListTile(
                      leading: const Icon(Icons.wifi),
                      title: const Text('网络与代理'),
                      subtitle: const Text('连接方式、强制直连拉图分流与 API / CDN 检查'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.push<void>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => NetworkSettingsPage(site: site),
                        ),
                      ),
                    ),
                  ],
                ),
                _SettingsSection(
                  title: '收藏备份',
                  children: [
                    ListTile(
                      key: const ValueKey('export_backup_file_tile'),
                      leading: const Icon(Icons.file_download_outlined),
                      title: const Text('导出收藏备份文件 (.json)'),
                      subtitle: const Text(
                        '保存完整双图源收藏、历史与屏蔽设置到 JSON 文件，避免剪贴板截断',
                      ),
                      onTap: () => exportCollectionBackupFile(
                        context,
                        manager: FavoritesManager.forSite(site),
                      ),
                    ),
                    ListTile(
                      key: const ValueKey('import_backup_tile'),
                      leading: const Icon(Icons.file_upload_outlined),
                      title: const Text('导入 / 恢复收藏备份'),
                      subtitle: const Text('从备份文件或剪贴板合并导入，或完整覆盖恢复'),
                      onTap: () => showImportCollectionBackupDialog(
                        context,
                        manager: FavoritesManager.forSite(site),
                        blocklist: store,
                      ),
                    ),
                    ListTile(
                      leading: const Icon(Icons.copy_all_outlined),
                      title: const Text('复制收藏备份到剪贴板'),
                      subtitle: const Text('包含双图源收藏、历史和屏蔽设置；损坏记录也会保留原文'),
                      onTap: () => copyCollectionBackup(
                        context,
                        manager: FavoritesManager.forSite(site),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.sm,
            AppSpacing.lg,
            AppSpacing.sm,
            AppSpacing.sm,
          ),
          child: Semantics(
            header: true,
            child: Text(
              title,
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
          ),
        ),
        Card(
          margin: EdgeInsets.zero,
          child: Column(
            children: [
              for (var index = 0; index < children.length; index++) ...[
                if (index > 0) const Divider(indent: 56),
                children[index],
              ],
            ],
          ),
        ),
      ],
    );
  }
}
