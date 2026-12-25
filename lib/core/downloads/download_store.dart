import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:hive_ce/hive.dart';

import '../debug/debug_log.dart';
import 'download_models.dart';

/// Whether [bytes] can't be a page: empty, or text such as a login page or
/// a JSON error that a proxy sent with status 200. Saved as a page, that
/// chapter would say "downloaded" and never open.
bool notAnImage(Uint8List bytes) {
  final i = bytes.indexWhere((b) => b != 0x20 && b != 0x0a && b != 0x0d && b != 0x09);
  return bytes.isEmpty ||
      i >= 0 && (bytes[i] == 0x3c /* < */ || bytes[i] == 0x7b /* { */);
}

/// Persists the download queue (task metadata) and the downloaded page
/// bytes themselves, both in Hive so they survive a reload/reinstall of
/// the PWA the way IndexedDB-backed storage does on web.
///
/// Deliberately separate from [PageCache]: that's an opportunistic,
/// LRU-evictable cache for whatever was recently read. This is a durable,
/// user-requested download that the reader should prefer over network
/// even after the app restarts.
class DownloadStore {
  static const _tasksBoxName = 'download_tasks';
  static const _pagesBoxName = 'download_pages';
  static const _sizesBoxName = 'download_page_sizes';
  static const _settingsBoxName = 'download_settings';
  static const _wifiOnlyKey = 'wifiOnly';
  static const _autoKey = 'autoDownload';
  static const _deleteReadKey = 'deleteAfterReading';

  late final Box<String> _tasksBox;

  /// Lazy: a plain Hive box reads every value into memory when it opens, and
  /// a few hundred downloaded chapters ran iPhones out of memory at launch.
  /// Only the keys stay in memory; each page is read from disk when asked.
  ///
  /// Opened in the background: Hive reads the whole file through to find its
  /// keys, seconds for a few GB, and the app shouldn't wait for that to
  /// start. [_sizesBox] says meanwhile which pages exist.
  late final Future<LazyBox<Uint8List>> _pages;
  bool _measured = false;

  /// Byte size of each page, by the same key, so storage totals don't have
  /// to read every page back from disk.
  late final Box<int> _sizesBox;
  late final Box<String> _settingsBox;

  Future<void> init() async {
    final (tasks, sizes, settings) = await (
      Hive.openBox<String>(_tasksBoxName),
      Hive.openBox<int>(_sizesBoxName),
      Hive.openBox<String>(_settingsBoxName),
    ).wait;
    _tasksBox = tasks;
    _sizesBox = sizes;
    _settingsBox = settings;
    _pages = Hive.openLazyBox<Uint8List>(_pagesBoxName);
    ready = _backfillSizes().catchError((Object e) {
      DebugLog.instance.log('Opening the downloads failed: $e', level: LogLevel.error);
    });
  }

  /// Completes once every saved page is known to [hasPage].
  late final Future<void> ready;

  /// Pages saved before sizes were tracked: measure them once, one at a time.
  Future<void> _backfillSizes() async {
    final pages = await _pages;
    if (!pages.isOpen || !_sizesBox.isOpen) return;
    // A size without its page: the file was cut short by a crash.
    await _sizesBox.deleteAll(
        _sizesBox.keys.where((k) => !pages.containsKey(k)).toList());
    final missing = pages.keys.where((k) => !_sizesBox.containsKey(k)).toList();
    for (final key in missing) {
      if (!pages.isOpen) return;
      final bytes = await pages.get(key);
      if (bytes != null) await _sizesBox.put(key, bytes.lengthInBytes);
    }
    _measured = true;
  }

  /// In queue order (see [DownloadTask.order]), ties broken by book id so the
  /// result is stable.
  List<DownloadTask> listTasks() {
    final tasks = _tasksBox.values
        .map((raw) => DownloadTask.fromJson(jsonDecode(raw) as Map<String, dynamic>))
        .toList();
    tasks.sort((a, b) {
      final byOrder = a.order.compareTo(b.order);
      return byOrder != 0 ? byOrder : a.bookId.compareTo(b.bookId);
    });
    return tasks;
  }

  DownloadTask? getTask(String bookId) {
    final raw = _tasksBox.get(bookId);
    if (raw == null) return null;
    return DownloadTask.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  }

  /// The finished download of [bookId], or of the backup copy with that id.
  DownloadTask? downloaded(String bookId) {
    final own = getTask(bookId);
    if (own?.state == DownloadState.done) return own;
    return listTasks()
        .where((t) => t.state == DownloadState.done && t.sourceBookId == bookId)
        .firstOrNull;
  }

  /// Whether every page of [task] is really on the device.
  bool isComplete(DownloadTask task) {
    final id = task.sourceBookId ?? task.bookId;
    if (task.totalPages == 0) return false;
    for (var p = 0; p < task.totalPages; p++) {
      if (!hasPage(id, p)) return false;
    }
    return true;
  }

  Future<void> saveTask(DownloadTask task) {
    return _tasksBox.put(task.bookId, jsonEncode(task.toJson()));
  }

  Future<void> deleteTask(String bookId) => _tasksBox.delete(bookId);

  String _pageKey(String bookId, int pageIndex) => '${bookId}_$pageIndex';

  Future<void> putPage(String bookId, int pageIndex, Uint8List bytes) async {
    if (notAnImage(bytes)) {
      throw const FormatException('The server sent something that is not a page');
    }
    final key = _pageKey(bookId, pageIndex);
    await (await _pages).put(key, bytes);
    await _sizesBox.put(key, bytes.lengthInBytes);
  }

  Future<Uint8List?> getPage(String bookId, int pageIndex) async {
    // Known to be missing: don't wait for the file to open.
    if (_measured && !hasPage(bookId, pageIndex)) return null;
    final bytes = await (await _pages).get(_pageKey(bookId, pageIndex));
    return bytes == null || notAnImage(bytes) ? null : bytes;
  }

  bool hasPage(String bookId, int pageIndex) =>
      _sizesBox.containsKey(_pageKey(bookId, pageIndex));

  Future<void> deletePagesForBook(String bookId) async {
    final prefix = '${bookId}_';
    final pages = await _pages;
    final keys = pages.keys.where((k) => (k as String).startsWith(prefix)).toList();
    await pages.deleteAll(keys);
    await _sizesBox.deleteAll(keys);
  }

  /// Total bytes downloaded for every book belonging to [seriesId].
  int sizeForSeries(String seriesId) {
    final bookIds = {
      for (final t in listTasks().where((t) => t.seriesId == seriesId)) ...[
        t.bookId,
        ?t.sourceBookId,
      ],
    };
    var total = 0;
    for (final key in _sizesBox.keys) {
      final bookId = (key as String).split('_').first;
      if (bookIds.contains(bookId)) total += _sizesBox.get(key) ?? 0;
    }
    return total;
  }

  int get totalSize => _sizesBox.values.fold<int>(0, (a, b) => a + b);

  Future<void> clearSeries(String seriesId) async {
    for (final t in listTasks().where((t) => t.seriesId == seriesId)) {
      await deletePagesForBook(t.bookId);
      if (t.sourceBookId != null) await deletePagesForBook(t.sourceBookId!);
      await deleteTask(t.bookId);
    }
  }

  Future<void> clearAll() async {
    await (await _pages).clear();
    await _sizesBox.clear();
    await _tasksBox.clear();
  }

  bool get wifiOnly => _settingsBox.get(_wifiOnlyKey) == 'true';

  Future<void> setWifiOnly(bool value) =>
      _settingsBox.put(_wifiOnlyKey, value.toString());

  /// Download new chapters of the series being read.
  bool get autoDownload => _settingsBox.get(_autoKey) == 'true';

  Future<void> setAutoDownload(bool value) =>
      _settingsBox.put(_autoKey, value.toString());

  /// Remove a downloaded chapter once it has been read to the end.
  bool get deleteAfterReading => _settingsBox.get(_deleteReadKey) == 'true';

  Future<void> setDeleteAfterReading(bool value) =>
      _settingsBox.put(_deleteReadKey, value.toString());
}
