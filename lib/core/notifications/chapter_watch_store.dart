import 'dart:convert';
import 'dart:io';

import '../backend/reader_backend.dart';

/// What the new-chapter check keeps between runs: the last-known chapter
/// count per series (keyed `<serverId>|<seriesId>`) and a copy of the
/// server list. Plain JSON files rather than Hive, because the check also
/// runs in a background isolate (workmanager) and two isolates writing one
/// Hive box can corrupt it. Every call reads or writes the file afresh.
class ChapterWatchStore {
  /// The app's support folder. Files are only touched on use, so the web
  /// build (which never runs the check) can pass an empty path.
  final String dirPath;
  ChapterWatchStore(this.dirPath);

  File get _counts => File('$dirPath${Platform.pathSeparator}chapter_watch.json');
  File get _servers =>
      File('$dirPath${Platform.pathSeparator}chapter_watch_servers.json');

  File get _requests =>
      File('$dirPath${Platform.pathSeparator}request_watch.json');

  /// The last-seen status of each series request (request_check.dart).
  Future<Map<String, String>> loadRequests() async {
    final json = await _read(_requests);
    return json is Map ? json.cast<String, String>() : {};
  }

  Future<void> saveRequests(Map<String, String> seen) => _write(_requests, seen);

  File get _pending =>
      File('$dirPath${Platform.pathSeparator}chapters_to_download.json');

  /// New chapters found but not queued for download yet. The background
  /// check adds to it; only the open app can download.
  Future<Map<String, int>> loadPending() => _readInts(_pending);

  Future<void> savePending(Map<String, int> pending) => _write(_pending, pending);

  File get _quiet => File('$dirPath${Platform.pathSeparator}alerts_quiet.json');

  /// Whether this device leaves alerts to ntfy (alerts_screen.dart).
  Future<bool> loadQuiet() async => await _read(_quiet) == true;

  Future<void> saveQuiet(bool quiet) => _write(_quiet, quiet);

  Future<Map<String, int>> loadCounts() => _readInts(_counts);

  static Future<Map<String, int>> _readInts(File f) async {
    final json = await _read(f);
    if (json is! Map) return {};
    return {
      for (final e in json.entries)
        if (e.value is num) e.key as String: (e.value as num).toInt(),
    };
  }

  Future<void> saveCounts(Map<String, int> counts) => _write(_counts, counts);

  /// The servers the background check can reach (the app's server list
  /// lives in Hive, which the background isolate must not open).
  Future<List<ServerConfig>> loadServers() async {
    final json = await _read(_servers);
    if (json is! List) return [];
    final out = <ServerConfig>[];
    for (final s in json) {
      try {
        out.add(ServerConfig.fromJson((s as Map).cast<String, dynamic>()));
      } catch (_) {}
    }
    return out;
  }

  Future<void> saveServers(List<ServerConfig> servers) =>
      _write(_servers, [for (final s in servers) s.toJson()]);

  static Future<Object?> _read(File f) async {
    try {
      return jsonDecode(await f.readAsString());
    } catch (_) {
      return null; // Missing or half-written: start over.
    }
  }

  /// Through a temp file and a rename, so a reader never sees half a file.
  static Future<void> _write(File f, Object json) async {
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(json), flush: true);
    await tmp.rename(f.path);
  }
}
