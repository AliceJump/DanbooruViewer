import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

bool get supportsLocalBackupFilePath => false;

Future<String> exportBackupFile(String backupJson) async {
  final now = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final fileName =
      'danbooru_viewer_backup_${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}.json';
  final bytes = Uint8List.fromList(utf8.encode(backupJson));
  final blob = web.Blob(
    [bytes.toJS].toJS,
    web.BlobPropertyBag(type: 'application/json;charset=utf-8'),
  );
  final url = web.URL.createObjectURL(blob);
  try {
    final anchor = web.HTMLAnchorElement()
      ..href = url
      ..download = fileName
      ..style.display = 'none';
    web.document.body?.append(anchor);
    anchor.click();
    anchor.remove();
  } finally {
    web.URL.revokeObjectURL(url);
  }
  return fileName;
}

Future<String> readBackupFileFromPath(String path) async {
  throw const FormatException('网页版不支持直接按本地路径读取，请将备份 JSON 粘贴到下方文本框。');
}
