import 'backup_io_web.dart'
    if (dart.library.io) 'backup_io_native.dart'
    as platform;

/// Exports [backupJson] as a downloadable or shareable `.json` file and returns
/// a user-facing destination summary.
Future<String> exportBackupFile(String backupJson) =>
    platform.exportBackupFile(backupJson);

/// Reads UTF-8 text from a local file path on platforms with direct filesystem
/// access (Desktop / Mobile), throwing [FormatException] when unavailable.
Future<String> readBackupFileFromPath(String path) =>
    platform.readBackupFileFromPath(path);

bool get supportsLocalBackupFilePath => platform.supportsLocalBackupFilePath;
