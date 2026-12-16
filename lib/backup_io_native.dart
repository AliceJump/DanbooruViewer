import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

bool get supportsLocalBackupFilePath => true;

String _backupFileName() {
  final now = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final stamp =
      '${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}';
  return 'danbooru_viewer_backup_$stamp.json';
}

Future<String> exportBackupFile(String backupJson) async {
  final fileName = _backupFileName();
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    final downloads =
        await getDownloadsDirectory() ??
        await getApplicationDocumentsDirectory();
    final dir = Directory('${downloads.path}/DanbooruViewer');
    await dir.create(recursive: true);
    final file = File('${dir.path}/$fileName');
    await file.writeAsString(backupJson, flush: true);
    return file.path;
  }

  final tempDir = await getTemporaryDirectory();
  final file = File('${tempDir.path}/$fileName');
  await file.writeAsString(backupJson, flush: true);
  await Share.shareXFiles([
    XFile(file.path, mimeType: 'application/json', name: fileName),
  ], subject: 'Danbooru Viewer 收藏备份');
  return fileName;
}

Future<String> readBackupFileFromPath(String path) async {
  final trimmed = path.trim().replaceAll(RegExp(r'^"+|"+$'), '');
  if (trimmed.isEmpty) {
    throw const FormatException('请先填写备份文件路径或直接粘贴备份 JSON。');
  }
  final file = File(trimmed);
  if (!await file.exists()) {
    throw FormatException('找不到备份文件：$trimmed');
  }
  try {
    final bytes = await file.readAsBytes();
    return utf8.decode(bytes);
  } catch (_) {
    throw const FormatException('无法读取该备份文件，请确认它是 UTF-8 编码的 JSON 文件。');
  }
}
