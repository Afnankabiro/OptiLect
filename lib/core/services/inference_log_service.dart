import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'preferences_service.dart';

final inferenceLogServiceProvider = Provider<InferenceLogService>(
  (ref) => InferenceLogService(ref.read(preferencesServiceProvider)),
);

/// Metadata for one saved inference log file.
class InferenceLogEntry {
  const InferenceLogEntry({
    required this.file,
    required this.startedAt,
    required this.summary,
  });

  final File file;
  final DateTime startedAt;
  final String summary;

  String get name => file.uri.pathSegments.last;
}

/// Stores one plain-text inference log per OCR session under
/// `<appDocuments>/inference_logs/`. Written only when the user enables
/// logging in Settings (off by default).
class InferenceLogService {
  InferenceLogService(
    this._prefs, {
    Future<Directory> Function()? logsDirProvider,
  }) : _logsDirProvider = logsDirProvider;

  final PreferencesService _prefs;
  final Future<Directory> Function()? _logsDirProvider;

  bool get enabled => _prefs.inferenceLoggingEnabled;

  Future<Directory> getLogsDir() async {
    if (_logsDirProvider != null) {
      final dir = await _logsDirProvider();
      if (!await dir.exists()) await dir.create(recursive: true);
      return dir;
    }
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/inference_logs');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Writes [content] as a new timestamped log file and returns its entry,
  /// or null without writing anything when logging is disabled.
  Future<InferenceLogEntry?> writeEntry(
    String content, {
    required String summary,
    DateTime? startedAt,
  }) async {
    if (!enabled) return null;
    final at = startedAt ?? DateTime.now();
    final dir = await getLogsDir();
    final stamp = _fileStamp(at);
    var file = File('${dir.path}/inference_$stamp.txt');
    var suffix = 1;
    while (await file.exists()) {
      suffix++;
      file = File('${dir.path}/inference_${stamp}_$suffix.txt');
    }
    await file.writeAsString(content, flush: true);
    return InferenceLogEntry(file: file, startedAt: at, summary: summary);
  }

  /// All saved logs, newest first. The summary is read from the file's
  /// `summary=` header line when present.
  Future<List<InferenceLogEntry>> listEntries() async {
    final dir = await getLogsDir();
    final entries = <InferenceLogEntry>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File || !entity.uri.pathSegments.last.endsWith('.txt')) {
        continue;
      }
      final stat = await entity.stat();
      final startedAt = stat.modified;
      var summary = 'OCR session';
      try {
        await for (final line
            in entity.openRead().transform(utf8.decoder).transform(const LineSplitter())) {
          final match = RegExp(r'^summary=(.*)$').firstMatch(line);
          if (match != null) {
            summary = match.group(1) ?? summary;
            break;
          }
        }
      } catch (_) {
        // Keep the fallback summary for unreadable files.
      }
      entries.add(
        InferenceLogEntry(file: entity, startedAt: startedAt, summary: summary),
      );
    }
    entries.sort((a, b) => b.startedAt.compareTo(a.startedAt));
    return entries;
  }

  Future<void> deleteEntry(InferenceLogEntry entry) async {
    if (await entry.file.exists()) await entry.file.delete();
  }

  Future<void> deleteAll() async {
    final dir = await getLogsDir();
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
  }

  static String _fileStamp(DateTime at) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${at.year}${two(at.month)}${two(at.day)}_${two(at.hour)}${two(at.minute)}${two(at.second)}';
  }
}
