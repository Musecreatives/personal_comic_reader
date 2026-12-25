import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:hive_ce/hive.dart';

import '../backend/models.dart';
import '../backend/reader_backend.dart';
import '../downloads/download_models.dart';
import '../downloads/download_store.dart';

/// The last good copy of a series and its chapter list, so a title with
/// downloaded chapters still opens (and its chapters still read) with no
/// connection. Pages themselves live in DownloadStore; this is only the
/// metadata the series screen and reader ask the server for first.
class OfflineSnapshot {
  static const _boxName = 'offline_snapshot';

  /// How long to wait on the server when a saved copy is ready to show
  /// instead. Without a copy the backend's own timeouts apply.
  final Duration fallbackAfter;

  /// Whether the device has no network at all (set by ConnectivityBanner).
  /// Then the saved copy is used straight away instead of waiting for
  /// requests to time out.
  bool offline = false;

  /// Downloads describe themselves well enough to be listed and read, so a
  /// title that was never saved here (downloaded without opening it, or gone
  /// from its server) still opens.
  final DownloadStore? downloads;

  /// Servers that just failed to answer, and until when not to ask again:
  /// otherwise opening a chapter waits out one timeout after another.
  final Map<String, DateTime> _down = {};

  void markDown(String serverId, {Duration wait = const Duration(seconds: 15)}) =>
      _down[serverId] = DateTime.now().add(wait);

  /// Null until [init]: then every call goes straight to the server.
  Box<String>? _box;

  OfflineSnapshot({this.fallbackAfter = const Duration(seconds: 8), this.downloads});

  Future<void> init() async {
    _box = await Hive.openBox<String>(_boxName);
  }

  String _key(ReaderBackend b, String kind, String id) =>
      '${b.config.id}|$kind|$id';

  List<DownloadTask> _onDevice(String seriesId) => [
    for (final t in downloads?.listTasks() ?? const <DownloadTask>[])
      if (t.seriesId == seriesId && t.state == DownloadState.done) t,
  ];

  Series? _deviceSeries(String id) {
    final tasks = _onDevice(id);
    if (tasks.isEmpty) return null;
    return Series(
      id: id,
      libraryId: '',
      title: tasks.first.seriesTitle.isEmpty ? 'Downloaded title' : tasks.first.seriesTitle,
      booksCount: tasks.length,
      booksReadCount: 0,
      booksUnreadCount: tasks.length,
    );
  }

  static Book _deviceBook(DownloadTask t, {String? id}) => Book(
    id: id ?? t.bookId,
    seriesId: t.seriesId,
    title: t.title,
    // Tasks keep no chapter number; titles end in it ("Vol. 2 Chapter 14.5").
    number: RegExp(r'\d+(\.\d+)?').allMatches(t.title).lastOrNull?[0] ?? '0',
    pageCount: t.totalPages,
    completed: false,
  );

  /// The saved chapter list plus downloaded chapters it doesn't know.
  List<Book>? _deviceBooks(String seriesId, List<Book>? saved) {
    final known = {for (final b in saved ?? const <Book>[]) b.id};
    final extra = [
      for (final t in _onDevice(seriesId))
        if (!known.contains(t.bookId)) _deviceBook(t),
    ];
    if (extra.isEmpty) return saved;
    double n(Book b) => double.tryParse(b.number) ?? 0;
    return [...?saved, ...extra]..sort((a, b) => n(a).compareTo(n(b)));
  }

  Book? _deviceChapter(String id) {
    final t = downloads?.downloaded(id);
    return t == null ? null : _deviceBook(t, id: id);
  }

  Future<Series> getSeries(ReaderBackend b, String id) => _fetch(
    b,
    (saved) => saved ?? _deviceSeries(id),
    _onDevice(id).isNotEmpty,
    _key(b, 'series', id),
    () => b.getSeries(id),
    (s) => seriesToJson(s),
    (j) => seriesFromJson(j as Map<String, dynamic>),
  );

  Future<List<Book>> listBooks(ReaderBackend b, String seriesId) async {
    final books = await _fetch(
      b,
      (saved) => _deviceBooks(seriesId, saved),
      _onDevice(seriesId).isNotEmpty,
      _key(b, 'books', seriesId),
      () => b.listBooks(seriesId),
      (list) => [for (final x in list) bookToJson(x)],
      (j) => [
        for (final x in j as List) bookFromJson(x as Map<String, dynamic>),
      ],
    );
    // Each chapter on its own too, so the reader can open one by id.
    unawaited(
      _box?.putAll({
        for (final x in books) _key(b, 'book', x.id): jsonEncode(bookToJson(x)),
      }),
    );
    return books;
  }

  Future<Book> getBook(ReaderBackend b, String id) => _fetch(
    b,
    (saved) => saved ?? _deviceChapter(id),
    downloads?.downloaded(id) != null,
    _key(b, 'book', id),
    () => b.getBook(id),
    (x) => bookToJson(x),
    (j) => bookFromJson(j as Map<String, dynamic>),
  );

  /// [onDevice] turns the saved copy (or none) into what can be shown without
  /// the server; [downloaded] says there are pages to read, so a slow server
  /// gets less time before the device's copy is used.
  Future<T> _fetch<T>(
    ReaderBackend b,
    T? Function(T? saved) onDevice,
    bool downloaded,
    String key,
    Future<T> Function() load,
    Object? Function(T) encode,
    T Function(Object?) decode,
  ) async {
    final box = _box;
    if (box == null) return load();
    final server = b.config.id;
    T? copy;
    try {
      final raw = box.get(key);
      copy = raw == null ? null : decode(jsonDecode(raw));
    } catch (_) {
      // An unreadable copy is no copy.
    }
    final saved = onDevice(copy);
    final down = _down[server]?.isAfter(DateTime.now()) ?? false;
    if (saved != null && (offline || down)) return saved;
    try {
      var request = load();
      if (saved != null) {
        const quick = Duration(seconds: 3);
        request = request
            .timeout(downloaded && quick < fallbackAfter ? quick : fallbackAfter);
      }
      final fresh = await request;
      _down.remove(server);
      await box.put(key, jsonEncode(encode(fresh)));
      return fresh;
    } catch (e) {
      if (e is TimeoutException || e is DioException && e.response == null) {
        markDown(server);
      }
      if (saved != null) return saved;
      rethrow;
    }
  }
}

Map<String, dynamic> seriesToJson(Series s) => {
  'id': s.id,
  'libraryId': s.libraryId,
  'title': s.title,
  'summary': s.summary,
  'booksCount': s.booksCount,
  'booksReadCount': s.booksReadCount,
  'booksUnreadCount': s.booksUnreadCount,
  'thumbnailUrl': s.thumbnailUrl,
  'sourceName': s.sourceName,
  'bannerUrl': s.bannerUrl,
  'credits': s.credits,
  'tags': s.tags,
  'status': s.status?.name,
};

Series seriesFromJson(Map<String, dynamic> j) => Series(
  id: j['id'] as String,
  libraryId: j['libraryId'] as String,
  title: j['title'] as String,
  summary: j['summary'] as String?,
  booksCount: j['booksCount'] as int,
  booksReadCount: j['booksReadCount'] as int,
  booksUnreadCount: j['booksUnreadCount'] as int,
  thumbnailUrl: j['thumbnailUrl'] as String?,
  sourceName: j['sourceName'] as String?,
  bannerUrl: j['bannerUrl'] as String?,
  credits: j['credits'] as String?,
  tags: [for (final t in j['tags'] as List? ?? const []) t as String],
  status: SeriesStatus.values.asNameMap()[j['status']],
);

Map<String, dynamic> bookToJson(Book b) => {
  'id': b.id,
  'seriesId': b.seriesId,
  'title': b.title,
  'number': b.number,
  'pageCount': b.pageCount,
  'readProgressPage': b.readProgressPage,
  'completed': b.completed,
  'thumbnailUrl': b.thumbnailUrl,
  'addedAt': b.addedAt?.toIso8601String(),
};

Book bookFromJson(Map<String, dynamic> j) => Book(
  id: j['id'] as String,
  seriesId: j['seriesId'] as String,
  title: j['title'] as String,
  number: j['number'] as String,
  pageCount: j['pageCount'] as int,
  readProgressPage: j['readProgressPage'] as int?,
  completed: j['completed'] as bool,
  thumbnailUrl: j['thumbnailUrl'] as String?,
  addedAt: DateTime.tryParse(j['addedAt'] as String? ?? ''),
);
